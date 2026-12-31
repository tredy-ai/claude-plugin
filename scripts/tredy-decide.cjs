// Decides one Claude Code action on this machine, from the cached copy of the organization's rules (the "bundle").
// tredy-pretool.sh runs it. Anything that goes wrong ends in a non-zero exit with nothing on stdout, and the hook
// then asks Tredy as if this file weren't here.
//
//   node tredy-decide.cjs <bundle> < hook-input   Prints four lines: allow, hold or block; the bundle's hash;
//                                                 the call's tool_use_id (may be empty); the JSON for Claude Code.
//   node tredy-decide.cjs --check <file>          Exits 0 when the file is a bundle this hook can use.
"use strict";

const fs = require("node:fs");
const { evaluate } = require("./tredy-evaluate.cjs");

// ponytail: fixed at one day. How long a refused key may keep using its last bundle.
const REFUSED_KEY_GRACE_MS = 24 * 60 * 60 * 1000;

/** Throws for anything that isn't a bundle with a hash. The evaluator checks the version and the rules. */
function readBundle(path) {
	const bundle = JSON.parse(fs.readFileSync(path, "utf8"));
	if (!/^[0-9a-f]{64}$/.test(bundle.hash)) throw new Error("not a bundle");
	return bundle;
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
	const why = typeof result.explain === "string" && result.explain ? ` ${result.explain}` : "";
	return `${what} Rule: ${rule?.name || result.decidingRuleId}.${why}`;
}

function main() {
	const [mode, file] = process.argv.slice(2);
	if (mode === "--check") {
		evaluate(eventFor("Bash"), readBundle(file), {}, Date.now());
		return;
	}
	// The bundle's file time is when Tredy last confirmed it; <bundle>.refused is there while Tredy refuses the key.
	if (fs.existsSync(`${mode}.refused`) && Date.now() - fs.statSync(mode).mtimeMs > REFUSED_KEY_GRACE_MS)
		throw new Error("the key was refused and the bundle is old");
	const bundle = readBundle(mode);
	const input = JSON.parse(fs.readFileSync(0, "utf8"));
	const hookEventName = input.hook_event_name ?? "PreToolUse";
	const toolName = typeof input.tool_name === "string" ? input.tool_name.trim() : "";
	if (hookEventName !== "PreToolUse" || !toolName) throw new Error("not a tool call to decide");

	const result = evaluate(eventFor(toolName), bundle, {}, Date.now());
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
	const toolUseId = /^[A-Za-z0-9_-]{1,128}$/.test(input.tool_use_id) ? input.tool_use_id : "";
	process.stdout.write(`${decision}\n${bundle.hash}\n${toolUseId}\n${JSON.stringify(output)}\n`);
}

main();
