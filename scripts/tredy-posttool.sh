#!/usr/bin/env bash
# Tredy Claude Code PostToolUse hook. Tells Tredy a tool call actually ran, so a held ("ask")
# command shows whether the developer approved it. Never blocks and never prints a decision:
# the report is sent in the background and every failure exits 0 silently.
# Sends only {hook_event_name, session_id, tool_use_id, tool_name, tool_input, cwd} — never
# tool_response (it can contain secrets or personal data). File bodies in tool_input are dropped.
# TREDY_URL must be the API origin (local: http://localhost:3001), not the Vite app.
set -u

TREDY_HOOK_VERSION="2026-12-27.1"

# tredy.env fills in only what isn't set already: a managed rollout passes TREDY_URL and
# TREDY_API_KEY on the hook's command line, and an old personal tredy.env must not override them.
if [ -f "${HOME}/.claude/tredy.env" ]; then
	tredy_preset_url="${TREDY_URL:-}"
	tredy_preset_key="${TREDY_API_KEY:-}"
	set -a
	# shellcheck disable=SC1090
	. "${HOME}/.claude/tredy.env" >/dev/null 2>&1
	set +a
	if [ -n "${tredy_preset_url}" ]; then
		TREDY_URL="${tredy_preset_url}"
	fi
	if [ -n "${tredy_preset_key}" ]; then
		TREDY_API_KEY="${tredy_preset_key}"
	fi
fi

# Installed as the Tredy plugin for Claude: Claude Code passes the install settings as
# CLAUDE_PLUGIN_OPTION_*. They win over the manual install's TREDY_* values when set.
if [ -n "${CLAUDE_PLUGIN_OPTION_API_KEY:-}" ]; then
	TREDY_API_KEY="${CLAUDE_PLUGIN_OPTION_API_KEY}"
fi
if [ -n "${CLAUDE_PLUGIN_OPTION_TREDY_URL:-}" ]; then
	TREDY_URL="${CLAUDE_PLUGIN_OPTION_TREDY_URL}"
fi

if [ -z "${TREDY_API_KEY:-}" ] || [ -z "${TREDY_URL:-}" ]; then
	exit 0
fi

payload=$(cat 2>/dev/null) || exit 0
[ -n "${payload}" ] || exit 0
base="${TREDY_URL%/}"

# Keep only the whitelisted fields. Without jq or python3 the tool_response cannot be removed
# reliably, so nothing is sent.
if command -v jq >/dev/null 2>&1; then
	report=$(printf '%s' "${payload}" | jq -c --arg v "${TREDY_HOOK_VERSION}" '{
		hook_event_name: (.hook_event_name // "PostToolUse"),
		session_id, tool_use_id, tool_name, cwd,
		tool_input: ((.tool_input // {}) | if type == "object"
			then del(.content, .old_string, .new_string, .edits, .new_source) else {} end),
		tredy_context: {hook_version: $v}
	}' 2>/dev/null) || exit 0
elif command -v python3 >/dev/null 2>&1; then
	report=$(printf '%s' "${payload}" | TREDY_HOOK_VERSION="${TREDY_HOOK_VERSION}" python3 -c '
import json, os, sys
body = json.load(sys.stdin)
tool_input = body.get("tool_input")
tool_input = tool_input if isinstance(tool_input, dict) else {}
for key in ("content", "old_string", "new_string", "edits", "new_source"):
	tool_input.pop(key, None)
print(json.dumps({
	"hook_event_name": body.get("hook_event_name") or "PostToolUse",
	"session_id": body.get("session_id"),
	"tool_use_id": body.get("tool_use_id"),
	"tool_name": body.get("tool_name"),
	"cwd": body.get("cwd"),
	"tool_input": tool_input,
	"tredy_context": {"hook_version": os.environ["TREDY_HOOK_VERSION"]},
}))' 2>/dev/null) || exit 0
else
	exit 0
fi

case "${report}" in
	"{"*) ;;
	*) exit 0 ;;
esac

# Detached, output discarded: Claude Code never waits on Tredy after a tool has run.
(
	printf '%s' "${report}" | curl -sS -m 3 -o /dev/null \
		-H "Authorization: Bearer ${TREDY_API_KEY}" \
		-H "Content-Type: application/json" \
		--data-binary @- \
		"${base}/api/v1/claude-code/runtime/check"
) </dev/null >/dev/null 2>&1 &

exit 0
