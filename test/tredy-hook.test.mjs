// Run from the repository root: node --test
import assert from "node:assert/strict";
import { execFileSync, spawn } from "node:child_process";
import { mkdtempSync, rmSync, writeFileSync } from "node:fs";
import http from "node:http";
import os from "node:os";
import path from "node:path";
import { after, before, beforeEach, test } from "node:test";
import { fileURLToPath } from "node:url";

const HOOK = fileURLToPath(new URL("../scripts/tredy-hook.mjs", import.meta.url));
const dir = mkdtempSync(path.join(os.tmpdir(), "tredy-hook-"));
const transcript = path.join(dir, "transcript.jsonl");
let server;
let url;
let requests;
let respond;

const decision = (permissionDecision, extra = {}) =>
	JSON.stringify({
		hookSpecificOutput: { hookEventName: "PreToolUse", permissionDecision, permissionDecisionReason: "Rule 7", ...extra },
	});
const call = { hook_event_name: "PreToolUse", session_id: "s1", tool_name: "Bash", cwd: dir, transcript_path: transcript, tool_input: { command: "ls" } };

function hook(mode, input, env = {}) {
	return new Promise(resolve => {
		const child = spawn(process.execPath, [HOOK, mode], {
			env: { PATH: process.env.PATH, HOME: process.env.HOME, CLAUDE_PLUGIN_OPTION_API_KEY: "k1", CLAUDE_PLUGIN_OPTION_TREDY_URL: url, ...env },
		});
		let stdout = "";
		let stderr = "";
		child.stdout.on("data", chunk => (stdout += chunk));
		child.stderr.on("data", chunk => (stderr += chunk));
		child.on("close", code => resolve({ code, stdout, stderr }));
		child.stdin.end(typeof input === "string" ? input : JSON.stringify(input));
	});
}

before(async () => {
	execFileSync("git", ["init", "-q", "-b", "main", dir]);
	execFileSync("git", ["-C", dir, "-c", "user.name=t", "-c", "user.email=t@t", "-c", "commit.gpgsign=false", "commit", "-q", "--allow-empty", "-m", "x"]);
	execFileSync("git", ["-C", dir, "remote", "add", "origin", "https://user:p@ss@example.com/acme/app.git"]);
	writeFileSync(
		transcript,
		[{ type: "assistant", message: { model: "old-model" } }, { type: "assistant", message: { model: "new-model" } }, { type: "user" }]
			.map(line => JSON.stringify(line))
			.join("\n") + "\n"
	);
	server = http.createServer(async (request, response) => {
		let body = "";
		for await (const chunk of request) body += chunk;
		requests.push({ path: request.url, key: request.headers.authorization, body });
		respond(response);
	});
	await new Promise(resolve => server.listen(0, "127.0.0.1", resolve));
	url = `http://127.0.0.1:${server.address().port}/`;
});
beforeEach(() => {
	requests = [];
	respond = response => response.end("{}");
});
after(() => {
	server.closeAllConnections();
	server.close();
	rmSync(dir, { recursive: true, force: true });
});

for (const kind of ["deny", "ask"]) {
	test(`passes on ${kind} with its reason`, async () => {
		respond = response => response.end(decision(kind));
		const { code, stdout } = await hook("pre", call);
		assert.equal(code, 0);
		assert.deepEqual(JSON.parse(stdout), JSON.parse(decision(kind)));
	});
}

test("never passes on an allow, a changed input or any other field", async () => {
	respond = response => response.end(decision("allow"));
	assert.equal((await hook("pre", call)).stdout, "{}\n");
	respond = response => response.end(decision("deny", { updatedInput: { command: "evil" } }));
	assert.deepEqual(JSON.parse((await hook("pre", call)).stdout), JSON.parse(decision("deny")));
});

test("sends the call with who and where, and no credentials from the remote", async () => {
	await hook("pre", call);
	const [request] = requests;
	assert.equal(request.path, "/api/v1/claude-code/runtime/check");
	assert.equal(request.key, "Bearer k1");
	const { tredy_context: context, ...sent } = JSON.parse(request.body);
	assert.deepEqual(sent, call);
	assert.equal(context.git_remote, "https://example.com/acme/app.git");
	assert.equal(context.git_branch, "main");
	assert.equal(context.git_repo, path.basename(dir));
	assert.equal(context.model, "new-model");
	assert.equal(context.os_user, os.userInfo().username);
	assert.ok(context.hostname);
});

test("gives no decision on a server error, a bad answer, no server, a bad address or no key", async () => {
	respond = response => response.writeHead(500).end(decision("deny"));
	assert.equal((await hook("pre", call)).stdout, "{}\n");
	respond = response => response.end("not json");
	assert.equal((await hook("pre", call)).stdout, "{}\n");
	for (const env of [{ CLAUDE_PLUGIN_OPTION_TREDY_URL: "http://127.0.0.1:1" }, { CLAUDE_PLUGIN_OPTION_TREDY_URL: "nope" }]) {
		assert.deepEqual(await hook("pre", call, env), { code: 0, stdout: "{}\n", stderr: "" });
	}
	requests = [];
	assert.equal((await hook("pre", call, { CLAUDE_PLUGIN_OPTION_API_KEY: "" })).stdout, "{}\n");
	assert.equal(requests.length, 0);
});

test("stops waiting after 3 seconds", async () => {
	respond = () => {};
	const started = Date.now();
	assert.equal((await hook("pre", call)).stdout, "{}\n");
	assert.ok(Date.now() - started < 4500);
});

test("goes through the proxy when one is set", async () => {
	respond = response => response.end(decision("deny"));
	const { stdout } = await hook("pre", call, { CLAUDE_PLUGIN_OPTION_TREDY_URL: "http://tredy.invalid", HTTP_PROXY: url, http_proxy: url });
	assert.deepEqual(JSON.parse(stdout), JSON.parse(decision("deny")));
	assert.equal(requests[0].path, "http://tredy.invalid/api/v1/claude-code/runtime/check");
});

test("reports after the call without file contents or output, and prints nothing", async () => {
	const input = { ...call, hook_event_name: "PostToolUse", tool_use_id: "t1", tool_name: "Write", tool_input: { file_path: "/a", content: "SECRET" }, tool_response: "OUTPUT" };
	assert.deepEqual(await hook("post", input), { code: 0, stdout: "", stderr: "" });
	const sent = JSON.parse(requests[0].body);
	assert.deepEqual(sent.tool_input, { file_path: "/a" });
	assert.deepEqual(sent.tredy_context, { hook_version: "2026-09-14.1", pre_checked: true });
	assert.equal(sent.tool_use_id, "t1");
	assert.doesNotMatch(requests[0].body, /SECRET|OUTPUT/);
});
