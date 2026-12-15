// Tredy plugin hook for Claude Code. Runs as `node tredy-hook.mjs pre` before a tool call and as
// `node tredy-hook.mjs post` after it.
//
// pre:  sends the tool call to Tredy and prints only a block ("deny") or a request to confirm
//       ("ask"). Any other answer, an error, a timeout or a missing key prints {}, which is no
//       decision, so Claude Code's own permission rules stay in charge.
// post: tells Tredy that the call ran, without file contents or the tool's output. Prints nothing.
//
// The key and address come only from the plugin's install settings. No dependencies.
import { execFileSync } from "node:child_process";
import { closeSync, fstatSync, openSync, readSync } from "node:fs";
import http from "node:http";
import https from "node:https";
import os from "node:os";
import path from "node:path";
import tls from "node:tls";

// Keep equal to CURRENT_CLAUDE_CODE_HOOK_VERSION (server/src/services/claude_code_runtime/hook_version.ts).
const HOOK_VERSION = "2026-09-14.1";
const DEFAULT_URL = "https://api.tredy.ai";
const CHECK_PATH = "/api/v1/claude-code/runtime/check";
const TIMEOUT_MS = 3000;
const TRANSCRIPT_TAIL_BYTES = 1024 * 1024;
const FILE_CONTENT_FIELDS = ["content", "old_string", "new_string", "edits", "new_source"];
const UNTRUSTED_CERT_CODES = [
	"DEPTH_ZERO_SELF_SIGNED_CERT",
	"SELF_SIGNED_CERT_IN_CHAIN",
	"UNABLE_TO_GET_ISSUER_CERT",
	"UNABLE_TO_GET_ISSUER_CERT_LOCALLY",
	"UNABLE_TO_VERIFY_LEAF_SIGNATURE",
];

const isObject = value => typeof value === "object" && value !== null && !Array.isArray(value);

function parseJson(text) {
	try {
		return JSON.parse(text);
	} catch {
		return undefined;
	}
}

/** Output of a program, or "" when it is missing, fails or takes over a second. No shell. */
function run(program, args) {
	try {
		return execFileSync(program, args, {
			encoding: "utf8",
			env: { ...process.env, GIT_OPTIONAL_LOCKS: "0" },
			stdio: ["ignore", "pipe", "ignore"],
			timeout: 1000,
		}).trim();
	} catch {
		return "";
	}
}

function osUser() {
	try {
		return os.userInfo().username;
	} catch {
		return process.env.USER ?? "";
	}
}

/** macOS renames its hostname with the network; LocalHostName stays put. */
function hostname() {
	const local = process.platform === "darwin" ? run("scutil", ["--get", "LocalHostName"]) : "";
	return local || os.hostname().split(".")[0];
}

/** Drops any `user:token@` from a URL remote, so credentials are never sent. */
function withoutCredentials(remote) {
	const url = /^([^:/]+:\/\/)([^/]*)(.*)$/s.exec(remote);
	if (!url) return remote;
	const [, scheme, authority, rest] = url;
	return scheme + authority.slice(authority.lastIndexOf("@") + 1) + rest;
}

function gitContext(cwd) {
	const git = (...args) => run("git", ["-C", cwd, ...args]);
	const toplevel = typeof cwd === "string" && cwd ? git("rev-parse", "--show-toplevel") : "";
	if (!toplevel) return { git_repo: "", git_remote: "", git_branch: "" };
	const branch = git("rev-parse", "--abbrev-ref", "HEAD");
	return {
		git_repo: path.basename(toplevel),
		git_remote: withoutCredentials(git("config", "--get", "remote.origin.url")),
		git_branch: branch === "HEAD" ? "" : branch,
	};
}

/** The model running the session, from the end of the local transcript. */
function sessionModel(transcriptPath) {
	if (typeof transcriptPath !== "string" || !transcriptPath) return "";
	let file;
	try {
		file = openSync(transcriptPath, "r");
		const { size } = fstatSync(file);
		const tail = Buffer.alloc(Math.min(size, TRANSCRIPT_TAIL_BYTES));
		readSync(file, tail, 0, tail.length, size - tail.length);
		for (const line of tail.toString("utf8").trimEnd().split("\n").reverse()) {
			const entry = parseJson(line);
			if (entry?.type === "assistant" && typeof entry.message?.model === "string") return entry.message.model;
		}
	} catch {
		// No transcript: the model is left out.
	} finally {
		if (file !== undefined) closeSync(file);
	}
	return "";
}

/** The tool call as Claude Code sent it, plus who ran it and where, for the risk owner. */
function checkBody(input, raw) {
	if (!isObject(input)) return raw || "{}";
	return JSON.stringify({
		tredy_context: {
			os_user: osUser(),
			hostname: hostname(),
			...gitContext(input.cwd),
			hook_version: HOOK_VERSION,
			model: sessionModel(input.transcript_path),
		},
		...input,
	});
}

function reportBody(input) {
	const toolInput = isObject(input.tool_input) ? { ...input.tool_input } : {};
	for (const field of FILE_CONTENT_FIELDS) delete toolInput[field];
	return JSON.stringify({
		hook_event_name: input.hook_event_name ?? "PostToolUse",
		session_id: input.session_id,
		tool_use_id: input.tool_use_id,
		tool_name: input.tool_name,
		cwd: input.cwd,
		tool_input: toolInput,
		tredy_context: { hook_version: HOOK_VERSION, pre_checked: true },
	});
}

const proxyIsSet = () =>
	["HTTPS_PROXY", "https_proxy", "HTTP_PROXY", "http_proxy"].some(name => process.env[name]);

/** Node reads the proxy settings itself from 22.21 and 24.5. */
function nodeSupportsProxy() {
	const [major, minor] = process.versions.node.split(".").map(Number);
	return major > 24 || (major === 24 && minor >= 5) || (major === 22 && minor >= 21);
}

function post(url, key, body, signal, ca) {
	const client = url.protocol === "http:" ? http : https;
	const agent = new client.Agent({ ...(proxyIsSet() ? { proxyEnv: process.env } : {}), ...(ca ? { ca } : {}) });
	return new Promise((resolve, reject) => {
		const request = client.request(
			url,
			{
				method: "POST",
				agent,
				signal,
				headers: {
					Authorization: `Bearer ${key}`,
					"Content-Type": "application/json",
					"Content-Length": Buffer.byteLength(body),
				},
			},
			response => {
				const chunks = [];
				response.on("data", chunk => chunks.push(chunk));
				response.on("error", reject);
				response.on("end", () => {
					if (response.statusCode >= 200 && response.statusCode < 300) resolve(Buffer.concat(chunks).toString("utf8"));
					else reject(new Error(`Tredy answered ${response.statusCode}`));
				});
			}
		);
		request.on("error", reject);
		request.end(body);
	});
}

/** Tredy's answer. Trusts the computer's own certificates too, for networks that inspect TLS. */
async function askTredy(key, body) {
	const base = (process.env.CLAUDE_PLUGIN_OPTION_TREDY_URL || DEFAULT_URL).replace(/\/$/, "");
	const url = new URL(base + CHECK_PATH);
	const signal = AbortSignal.timeout(TIMEOUT_MS);
	try {
		return await post(url, key, body, signal);
	} catch (error) {
		if (!UNTRUSTED_CERT_CODES.includes(error?.code) || !tls.getCACertificates) throw error;
		const ca = [...tls.getCACertificates("default"), ...tls.getCACertificates("system")];
		return post(url, key, body, signal, ca);
	}
}

/** Only a block or a request to confirm, rebuilt field by field so nothing else can pass. */
function decisionFrom(answer) {
	const output = parseJson(answer)?.hookSpecificOutput;
	const decision = output?.permissionDecision;
	if (decision !== "deny" && decision !== "ask") return {};
	return {
		hookSpecificOutput: {
			hookEventName: "PreToolUse",
			permissionDecision: decision,
			...(typeof output.permissionDecisionReason === "string"
				? { permissionDecisionReason: output.permissionDecisionReason }
				: {}),
		},
	};
}

async function readStdin() {
	const chunks = [];
	for await (const chunk of process.stdin) chunks.push(chunk);
	return Buffer.concat(chunks).toString("utf8").trim();
}

async function checkBefore(key, raw) {
	try {
		return decisionFrom(await askTredy(key, checkBody(parseJson(raw), raw)));
	} catch {
		if (!proxyIsSet() || nodeSupportsProxy()) return {};
		return {
			systemMessage: `Tredy didn't check this action: Node.js ${process.versions.node} can't use your network's proxy. Install Node.js 24.5 or later.`,
		};
	}
}

async function reportAfter(key, raw) {
	const input = parseJson(raw);
	if (isObject(input)) await askTredy(key, reportBody(input)).catch(() => undefined);
}

const key = process.env.CLAUDE_PLUGIN_OPTION_API_KEY ?? "";
const raw = await readStdin().catch(() => "");
if (process.argv[2] === "post") {
	if (key) await reportAfter(key, raw);
} else {
	process.stdout.write(`${JSON.stringify(key ? await checkBefore(key, raw) : {})}\n`);
}
