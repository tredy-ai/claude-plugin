#!/usr/bin/env bash
# Tredy plugin, PostToolUse hook. Tells Tredy that a checked tool call ran, so a held call shows
# whether the developer went ahead. Prints nothing and never decides anything. Sends only the
# event name, session id, tool use id, tool name, working folder and the tool input without file
# contents; never the tool's output. Needs jq; without it nothing is sent.
set -u

TREDY_HOOK_VERSION="2026-09-14.1"

key="${CLAUDE_PLUGIN_OPTION_API_KEY:-}"
base="${CLAUDE_PLUGIN_OPTION_TREDY_URL:-https://api.tredy.ai}"
base="${base%/}"
[ -n "${key}" ] || exit 0
command -v jq >/dev/null 2>&1 || exit 0

payload=$(cat 2>/dev/null) || exit 0
[ -n "${payload}" ] || exit 0

report=$(echo "${payload}" | jq -c --arg v "${TREDY_HOOK_VERSION}" '{hook_event_name: (.hook_event_name // "PostToolUse"), session_id, tool_use_id, tool_name, cwd, tool_input: ((.tool_input // {}) | if type == "object" then del(.content, .old_string, .new_string, .edits, .new_source) else {} end), tredy_context: {hook_version: $v, pre_checked: true}}' 2>/dev/null) || exit 0
[ -n "${report}" ] || exit 0

# In the background, output discarded: Claude Code never waits on Tredy after a tool has run.
(echo "${report}" | curl -sS -m 3 -o /dev/null -H "Authorization: Bearer ${key}" -H "Content-Type: application/json" --data-binary @- "${base}/api/v1/claude-code/runtime/check") </dev/null >/dev/null 2>&1 &
exit 0
