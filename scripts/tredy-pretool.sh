#!/usr/bin/env bash
# Tredy Claude Code hook. Reads hook JSON on stdin, asks Tredy, prints Claude Code JSON.
# Fail-open: missing config or a Tredy outage never blocks the tool.
# TREDY_URL must be the API origin (local: http://localhost:3001), not the Vite app.
set -u

# Keep equal to CURRENT_CLAUDE_CODE_HOOK_VERSION (server/src/services/claude_code_runtime/hook_version.ts).
TREDY_HOOK_VERSION="2026-09-14.1"

if [ -f "${HOME}/.claude/tredy.env" ]; then
	set -a
	# shellcheck disable=SC1090
	. "${HOME}/.claude/tredy.env"
	set +a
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
	printf '%s\n' '{}'
	exit 0
fi

payload=$(cat || true)
if [ -z "${payload}" ]; then
	payload='{}'
fi
base="${TREDY_URL%/}"

# --- Who/where enrichment -----------------------------------------------------
# Adds {"tredy_context":{os_user,hostname,git_repo,git_remote,git_branch}} so a risk
# owner can see who ran the held command and in which repo. Best effort: any failure
# posts the original payload unchanged, and git lookups are capped at ~300ms total.

# JSON string body: escape backslash and quote, drop control characters.
json_escape() {
	printf '%s' "$1" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g' | tr -d '\000-\037'
}

# Run a command, killing it after 0.3s. The watchdog's output goes to /dev/null so
# a command substitution around this never waits for the sleep.
run_bounded() {
	"$@" &
	cmd_pid=$!
	(sleep 0.3 && kill "${cmd_pid}") >/dev/null 2>&1 &
	watch_pid=$!
	wait "${cmd_pid}" 2>/dev/null
	kill "${watch_pid}" >/dev/null 2>&1
	return 0
}

# Prints three lines: repo toplevel, branch, origin URL (empty lines when unknown).
git_lookup() {
	top_branch=$(git -C "$1" rev-parse --show-toplevel --abbrev-ref HEAD 2>/dev/null) || top_branch=""
	if [ -z "${top_branch}" ]; then
		return 0
	fi
	printf '%s\n' "${top_branch}"
	git -C "$1" config --get remote.origin.url 2>/dev/null || printf '\n'
}

enrich_payload() {
	trimmed="${payload#"${payload%%[![:space:]]*}"}"
	case "${trimmed}" in
		"{"*) ;;
		*) return 1 ;;
	esac

	cwd=""
	if command -v jq >/dev/null 2>&1; then
		cwd=$(printf '%s' "${trimmed}" | jq -r '.cwd // empty' 2>/dev/null) || cwd=""
	else
		cwd=$(printf '%s' "${trimmed}" | head -c 65536 | tr '\n' ' ' |
			sed -n 's/.*"cwd"[[:space:]]*:[[:space:]]*"\([^"\\]*\)".*/\1/p' 2>/dev/null) || cwd=""
	fi

	os_user=$(id -un 2>/dev/null) || os_user=""
	[ -n "${os_user}" ] || os_user="${USER:-}"
	host=$(hostname -s 2>/dev/null) || host=""

	git_repo=""
	git_branch=""
	git_remote=""
	if [ -n "${cwd}" ] && [ -d "${cwd}" ] && command -v git >/dev/null 2>&1; then
		git_out=$(GIT_OPTIONAL_LOCKS=0 GIT_TERMINAL_PROMPT=0 run_bounded git_lookup "${cwd}") || git_out=""
		if [ -n "${git_out}" ]; then
			toplevel=$(printf '%s\n' "${git_out}" | sed -n '1p')
			git_branch=$(printf '%s\n' "${git_out}" | sed -n '2p')
			git_remote=$(printf '%s\n' "${git_out}" | sed -n '3p')
			[ -n "${toplevel}" ] && git_repo=$(basename "${toplevel}")
			[ "${git_branch}" = "HEAD" ] && git_branch=""
			# Never send credentials: drop any userinfo (user:token@) from URL remotes.
			git_remote=$(printf '%s' "${git_remote}" | sed -E 's#^([A-Za-z][A-Za-z0-9+.-]*://)[^/@]*@#\1#')
		fi
	fi

	ctx="{\"os_user\":\"$(json_escape "${os_user}")\",\"hostname\":\"$(json_escape "${host}")\",\"git_repo\":\"$(json_escape "${git_repo}")\",\"git_remote\":\"$(json_escape "${git_remote}")\",\"git_branch\":\"$(json_escape "${git_branch}")\",\"hook_version\":\"$(json_escape "${TREDY_HOOK_VERSION}")\"}"

	rest="${trimmed#\{}"
	rest_trimmed="${rest#"${rest%%[![:space:]]*}"}"
	case "${rest_trimmed}" in
		"}"*) separator="" ;;
		*) separator="," ;;
	esac
	printf '{"tredy_context":%s%s%s' "${ctx}" "${separator}" "${rest}"
}

enriched=$(enrich_payload 2>/dev/null) || enriched=""
case "${enriched}" in
	"{\"tredy_context\":"*) payload="${enriched}" ;;
esac

# Pipe the payload instead of passing it via -d: a large Write tool_input can
# exceed ARG_MAX, and -d would treat a leading @ as a filename.
response=$(
	printf '%s' "${payload}" | curl -sS -m 3 -f \
		-H "Authorization: Bearer ${TREDY_API_KEY}" \
		-H "Content-Type: application/json" \
		--data-binary @- \
		"${base}/api/v1/claude-code/runtime/check" \
		2>/dev/null
) || {
	printf '%s\n' '{}'
	exit 0
}

# Only forward something that looks like the JSON object Claude Code expects.
# A captive portal or proxy returning 200 HTML would otherwise break parsing.
first_char=$(printf '%s' "${response}" | tr -d '[:space:]' | cut -c1)
if [ "${first_char}" = "{" ]; then
	printf '%s\n' "${response}"
else
	printf '%s\n' '{}'
fi
exit 0
