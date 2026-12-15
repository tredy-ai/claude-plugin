#!/usr/bin/env bash
# Tredy plugin, PreToolUse hook. Sends the tool call to Tredy and passes on only a block ("deny")
# or a request to confirm ("ask"). It never approves a call and never changes its input: any
# other answer, an error, a timeout or a missing key gives no decision, and Claude Code goes on
# as usual. The key and address come only from the plugin's install settings.
set -u

# Keep equal to CURRENT_CLAUDE_CODE_HOOK_VERSION (server/src/services/claude_code_runtime/hook_version.ts).
TREDY_HOOK_VERSION="2026-09-14.1"

key="${CLAUDE_PLUGIN_OPTION_API_KEY:-}"
base="${CLAUDE_PLUGIN_OPTION_TREDY_URL:-https://api.tredy.ai}"
base="${base%/}"

payload=$(cat 2>/dev/null) || payload=""
[ -n "${payload}" ] || payload="{}"

answer="{}"
if [ -n "${key}" ]; then
	# Who and where, so a risk owner sees who ran it and in which repo. Needs jq; without it the
	# call goes as Claude Code sent it.
	if command -v jq >/dev/null 2>&1; then
		cwd=$(echo "${payload}" | jq -r '.cwd // empty' 2>/dev/null) || cwd=""
		transcript=$(echo "${payload}" | jq -r '.transcript_path // empty' 2>/dev/null) || transcript=""
		os_user=$(id -un 2>/dev/null) || os_user="${USER:-}"
		# macOS renames hostname with the network; its LocalHostName stays put.
		host=$(scutil --get LocalHostName 2>/dev/null) || host=$(hostname -s 2>/dev/null) || host=""
		git_repo=""
		git_branch=""
		git_remote=""
		if [ -n "${cwd}" ] && [ -d "${cwd}" ] && command -v git >/dev/null 2>&1; then
			toplevel=$(GIT_OPTIONAL_LOCKS=0 git -C "${cwd}" rev-parse --show-toplevel 2>/dev/null) || toplevel=""
			if [ -n "${toplevel}" ]; then
				git_repo=$(basename "${toplevel}")
				git_branch=$(GIT_OPTIONAL_LOCKS=0 git -C "${cwd}" rev-parse --abbrev-ref HEAD 2>/dev/null) || git_branch=""
				[ "${git_branch}" = "HEAD" ] && git_branch=""
				git_remote=$(GIT_OPTIONAL_LOCKS=0 git -C "${cwd}" config --get remote.origin.url 2>/dev/null) || git_remote=""
				# Never send credentials: drop any user:token@ from a URL remote.
				case "${git_remote}" in
					*://*@*)
						scheme="${git_remote%%://*}"
						rest="${git_remote#*://}"
						case "${rest%%/*}" in
							*@*) git_remote="${scheme}://${rest#*@}" ;;
						esac
						;;
				esac
			fi
		fi
		# The model running the session, from the end of the local transcript.
		model=""
		if [ -n "${transcript}" ] && [ -f "${transcript}" ]; then
			model=$(tail -n 40 "${transcript}" 2>/dev/null |
				jq -r -n '[inputs | select(.type == "assistant") | .message.model | select(. != null)] | last // empty' 2>/dev/null) || model=""
		fi
		enriched=$(echo "${payload}" | jq -c --arg os_user "${os_user}" --arg hostname "${host}" --arg git_repo "${git_repo}" --arg git_remote "${git_remote}" --arg git_branch "${git_branch}" --arg hook_version "${TREDY_HOOK_VERSION}" --arg model "${model}" 'if type == "object" then {tredy_context: {os_user: $os_user, hostname: $hostname, git_repo: $git_repo, git_remote: $git_remote, git_branch: $git_branch, hook_version: $hook_version, model: $model}} + . else . end' 2>/dev/null) || enriched=""
		[ -n "${enriched}" ] && payload="${enriched}"
	fi

	response=$(echo "${payload}" | curl -sS -m 3 -f -H "Authorization: Bearer ${key}" -H "Content-Type: application/json" --data-binary @- "${base}/api/v1/claude-code/runtime/check" 2>/dev/null) || response=""

	# Pass on only a block or a request to confirm, and never one that rewrites the tool's input.
	if echo "${response}" | grep -Eq '"permissionDecision"[[:space:]]*:[[:space:]]*"(deny|ask)"'; then
		if ! echo "${response}" | grep -q 'updatedInput'; then
			answer="${response}"
		fi
	fi
fi

echo "${answer}"
exit 0
