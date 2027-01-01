// Decides one Claude Code action on this machine, from the cached copy of the organization's rules (the "bundle").
// tredy-pretool.sh runs it. Anything that goes wrong ends in a non-zero exit with nothing on stdout, and the hook
// then asks Tredy as if this file weren't here.
//
//   node tredy-decide.cjs <bundle> < hook-input   Prints four lines: allow, hold, block or partial; the
//                                                 bundle's hash; the call's tool_use_id (may be empty); the JSON for
//                                                 Claude Code. Partial: no rule stops the call here, but a rule
//                                                 or a built-in protection that only Tredy can evaluate might.
//   node tredy-decide.cjs --check <file> <headers>  Prints "usable" when the file is a bundle this hook can use, and
//                                                 the one the answer's headers name; "unusable" when it is another
//                                                 bundle; "no bundle" when it is something else, such as a proxy's
//                                                 page or a damaged bundle. Nothing means the check itself didn't finish.
"use strict";

const { createHash } = require("node:crypto");
const fs = require("node:fs");
const { evaluate } = require("./tredy-evaluate.cjs");

/** JSON with sorted keys, so that the same content is always the same text. */
function sortedJson(value) {
	if (value === null || typeof value !== "object") return JSON.stringify(value) ?? "null";
	if (Array.isArray(value)) return `[${value.map(sortedJson).join(",")}]`;
	const members = Object.keys(value).sort();
	return `{${members.map(key => `${JSON.stringify(key)}:${sortedJson(value[key])}`).join(",")}}`;
}

/**
 * The hash a bundle must have, made the way Tredy makes it: of what decides an action, so without the times and the
 * stored version. When the two ways differ, no bundle is ever used here.
 */
function bundleHash({ schemaVersion, organizationId, catalogVersion, rules, sanctionedInstances, index }) {
	const content = {
		schemaVersion,
		organizationId,
		catalogVersion,
		rules: rules.map(({ updatedAt, ...rule }) => rule),
		sanctionedInstances,
		index,
	};
	return createHash("sha256").update(sortedJson(content)).digest("hex");
}

/** Throws when the cached file was changed or damaged. The evaluator checks the version and the rules. */
function readBundle(path) {
	const bundle = JSON.parse(fs.readFileSync(path, "utf8"));
	if (bundle.hash !== bundleHash(bundle)) throw new Error("not the rules its hash names");
	return bundle;
}

/**
 * Whether an exception might let this call through, depending on the data or the department, which aren't known here.
 * The evaluator says so: with the data and the department the exception names, does the rule no longer match?
 */
function mightApply(exception, rule, event, bundle, now) {
	if (exception.dataCategory === undefined && !exception.departmentId) return false;
	const named = {
		...event,
		dataCategories: exception.dataCategory === undefined ? [] : [exception.dataCategory],
		actor: { ...event.actor, departmentId: exception.departmentId ?? null },
	};
	const rules = [{ ...rule, dataCategories: [], scope: { type: "org" }, exceptions: [exception] }];
	return evaluate(named, { ...bundle, rules }, {}, now).matches.length === 0;
}

/**
 * Whether this computer can't evaluate a rule the way it is meant, because the rule needs something eventFor() doesn't
 * know. Such a rule is left out here, and only Tredy decides it. Tredy's built-in protections aren't rules in the
 * bundle, so they aren't asked about here: evaluateHere() leaves them to Tredy by the tool. All of the rules:
 * - an exception that might apply, for a kind of data or for a department: it would never apply here, so the rule
 *   would stop what the exception lets through;
 * - a rule for a kind of data: it would never match here.
 */
function onlyTredyCanEvaluate(rule, event, bundle, now) {
	return (
		rule.exceptions.some(each => mightApply(each, rule, event, bundle, now)) ||
		(rule.dataCategories.length > 0 && !rule.dataCategories.some(each => each.trim().toLowerCase() === "any"))
	);
}

const stops = result => result.decision === "approve" || result.decision === "block";

/**
 * The evaluator's result, and whether it is partial: nothing stops the call here, but Tredy might. Either a rule would
 * stop it if the data, the actor and their department were the ones it is about, which is asked by evaluating the rules
 * without those limits. Or the tool is one that Tredy's built-in protections cover (destructive commands, force pushes,
 * writes to secrets files or to the hook itself): every tool the hook checks except Read.
 */
function evaluateHere(toolName, bundle) {
	const now = Date.now();
	const event = eventFor(toolName);
	const decide = rules => evaluate(event, { ...bundle, rules }, {}, now);
	const result = decide(bundle.rules.filter(rule => !onlyTredyCanEvaluate(rule, event, bundle, now)));
	const widest = decide(
		bundle.rules.map(rule => ({
			...rule,
			dataCategories: [],
			scope: { type: "org" },
			exceptions: rule.exceptions.filter(each => !mightApply(each, rule, event, bundle, now)),
		}))
	);
	// Tredy's built-in protections read the command or the path, so only Tredy can allow these tools completely.
	// They aren't looked up in the bundle: Tredy applies them also when it has no rule for them.
	return { ...result, partial: !stops(result) && (toolName !== "Read" || stops(widest)) };
}

/**
 * What this machine knows about the action: the tool. Nothing here reads the command, a path or the data, so the
 * effect is "unknown", there are no data categories, and the person and their department are not known.
 * The tool's name keeps its case: rules match it exactly, and "Bash" and "bash" are different words in a rule.
 */
function eventFor(toolName) {
	const destination = "claude-code";
	return {
		channel: "claude_code",
		action: toolName,
		destination,
		dataCategories: [],
		effects: [{ effect: "unknown", source: null, destination }],
		actor: { type: "person", id: null, departmentId: null, ownerUserId: null },
	};
}

/** Placeholder wording, until the message templates for developers are ready. */
function messageFor(decision, result, bundle) {
	const rule = bundle.rules.find(each => each.id === result.decidingRuleId);
	const what = decision === "block" ? "Tredy blocked this action." : "Tredy asks you to confirm this action.";
	const parts = [what, `Rule: ${rule?.name || result.decidingRuleId}`, rule?.reason];
	return parts
		.filter(part => typeof part === "string" && part.trim())
		.map(part => part.trim().replace(/([^.!?])$/, "$1."))
		.join(" ");
}

/** What a downloaded file is: "usable", "unusable" or "no bundle". */
function check(path, headersPath) {
	let bundle;
	try {
		bundle = JSON.parse(fs.readFileSync(path, "utf8"));
	} catch {}
	if (bundle?.schemaVersion === undefined) return "no bundle";
	try {
		evaluateHere("Bash", bundle);
	} catch {
		return "unusable";
	}
	const named = /^etag:.*?([0-9a-f]{64})/im.exec(fs.readFileSync(headersPath, "utf8"))?.[1];
	if (named && named !== bundle.hash) return "unusable";
	return bundle.hash === bundleHash(bundle) ? "usable" : "no bundle";
}

function main() {
	const [file, ...checked] = process.argv.slice(2);
	if (file === "--check") {
		process.stdout.write(`${check(...checked)}\n`);
		return;
	}
	const bundle = readBundle(file);
	const input = JSON.parse(fs.readFileSync(0, "utf8"));
	const hookEventName = input.hook_event_name ?? "PreToolUse";
	const toolName = typeof input.tool_name === "string" ? input.tool_name.trim() : "";
	if (hookEventName !== "PreToolUse" || !toolName) throw new Error("not a tool call to decide");

	const result = evaluateHere(toolName, bundle);
	const allow = result.partial ? "partial" : "allow";
	const decision = { allow, monitor: allow, approve: "hold", block: "block" }[result.decision];
	if (!decision) throw new Error("unknown decision");
	const reason = stops(result) ? messageFor(decision, result, bundle) : "";
	const output = reason
		? {
				hookSpecificOutput: {
					hookEventName,
					permissionDecision: decision === "block" ? "deny" : "ask",
					permissionDecisionReason: reason,
				},
				systemMessage: reason,
			}
		: {};
	const id = input.tool_use_id;
	const toolUseId = typeof id === "string" && /^[A-Za-z0-9_-]{1,128}$/.test(id) ? id : "";
	process.stdout.write(`${decision}\n${bundle.hash}\n${toolUseId}\n${JSON.stringify(output)}\n`);
}

if (require.main === module) main();
else module.exports = { bundleHash }; // For the tests.
