// Decides one Claude Code action on this machine, from the cached copy of the organization's rules (the "bundle").
// tredy-pretool.sh runs it. Anything that goes wrong ends in a non-zero exit with nothing on stdout, and the hook
// then asks Tredy as if this file weren't here.
//
//   node tredy-decide.cjs <bundle> < hook-input   Prints four lines: allow, hold or block; the bundle's hash;
//                                                 the call's tool_use_id (may be empty); the JSON for Claude Code.
//   node tredy-decide.cjs --check <file> <headers>  Prints "usable" when the file is a bundle this hook can use, and
//                                                 the one the answer's headers name; "unusable" when it isn't.
//                                                 Nothing means the check itself didn't finish.
"use strict";

const fs = require("node:fs");
const { evaluate } = require("./tredy-evaluate.cjs");

/** Throws for anything that isn't a bundle with a hash. The evaluator checks the version and the rules. */
function readBundle(path) {
	const bundle = JSON.parse(fs.readFileSync(path, "utf8"));
	if (!/^[0-9a-f]{64}$/.test(bundle.hash)) throw new Error("not a bundle");
	return bundle;
}

/**
 * Whether this computer can't evaluate a rule the way it is meant, because the rule needs something eventFor() doesn't
 * know. Such a rule is left out here, and only Tredy decides it. All of them:
 * - an exception for a kind of data, or for a department: it would never apply here, so the rule would stop what the
 *   exception lets through;
 * - a rule for a kind of data: it would never match here.
 */
function onlyTredyCanEvaluate(rule) {
	return (
		rule.exceptions.some(each => each.dataCategory !== undefined || each.departmentId) ||
		(rule.dataCategories.length > 0 && !rule.dataCategories.some(each => each.trim().toLowerCase() === "any"))
	);
}

function evaluateHere(toolName, bundle) {
	const rules = bundle.rules.filter(rule => !onlyTredyCanEvaluate(rule));
	return evaluate(eventFor(toolName), { ...bundle, rules }, {}, Date.now());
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
	const parts = [what, `Rule: ${rule?.name || result.decidingRuleId}`, rule?.reason, result.explain];
	return parts
		.filter(part => typeof part === "string" && part.trim())
		.map(part => part.trim().replace(/([^.!?])$/, "$1."))
		.join(" ");
}

function isUsable(path, headersPath) {
	try {
		const bundle = readBundle(path);
		evaluateHere("Bash", bundle);
		const named = /^etag:.*?([0-9a-f]{64})/im.exec(fs.readFileSync(headersPath, "utf8"))?.[1];
		return !named || named === bundle.hash;
	} catch {
		return false;
	}
}

function main() {
	const [file, ...checked] = process.argv.slice(2);
	if (file === "--check") {
		process.stdout.write(isUsable(...checked) ? "usable\n" : "unusable\n");
		return;
	}
	const bundle = readBundle(file);
	const input = JSON.parse(fs.readFileSync(0, "utf8"));
	const hookEventName = input.hook_event_name ?? "PreToolUse";
	const toolName = typeof input.tool_name === "string" ? input.tool_name.trim() : "";
	if (hookEventName !== "PreToolUse" || !toolName) throw new Error("not a tool call to decide");

	const result = evaluateHere(toolName, bundle);
	const decision = { allow: "allow", monitor: "allow", approve: "hold", block: "block" }[result.decision];
	if (!decision) throw new Error("unknown decision");
	const reason = decision === "allow" ? "" : messageFor(decision, result, bundle);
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

main();
