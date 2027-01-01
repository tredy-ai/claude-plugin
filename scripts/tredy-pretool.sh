#!/usr/bin/env bash
# Tredy Claude Code hook. Reads hook JSON on stdin, decides on this machine with a synced copy of the
# organization's rules, asks Tredy, applies the stricter answer and prints Claude Code JSON.
# Fail-open: missing config never blocks the tool, and a Tredy outage only does when the synced copy blocks it.
# TREDY_URL must be the API origin (local: http://localhost:3001), not the Vite app.
set -u

# Keep equal to CURRENT_CLAUDE_CODE_HOOK_VERSION (server/src/services/claude_code_runtime/hook_version.ts).
TREDY_HOOK_VERSION="2026-12-31.1"

# tredy.env fills in only what isn't set already: a managed rollout passes TREDY_URL and
# TREDY_API_KEY on the hook's command line, and an old personal tredy.env must not override them.
if [ -f "${HOME}/.claude/tredy.env" ]; then
	tredy_preset_url="${TREDY_URL:-}"
	tredy_preset_key="${TREDY_API_KEY:-}"
	set -a
	# shellcheck disable=SC1090
	. "${HOME}/.claude/tredy.env"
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
	printf '%s\n' '{}'
	exit 0
fi

payload=$(cat || true)
if [ -z "${payload}" ]; then
	payload='{}'
fi
base="${TREDY_URL%/}"

# One line Claude Code shows the person, so a check that didn't happen is never silent.
# Tredy being down blocks nothing by itself: this exits 0 with no decision.
# With a decision made here, that one stands instead. A complete allow made here (a file read that no rule could
# stop) is silent while Tredy can't be reached, but not when Tredy can't be asked until someone changes something.
not_checked() {
	case "$1" in
		key_refused | no_jq_or_python3) server="needs_fixing" ;;
		*) server="no_answer" ;;
	esac
	if [ "$(decided_by "${server}")" = "local" ]; then
		apply_local_decision
	fi
	printf '{"systemMessage":"Tredy: action not checked (%s)"}\n' "$1"
	exit 0
}

# curl with the API key as a header. The key is handed over in a file descriptor, never on the command line,
# where other programs see it. -K does that on every curl, and "-H @file" only from 7.55 on.
tredy_curl() {
	key="${TREDY_API_KEY//[$'\r\n']/}"
	key="${key//\\/\\\\}"
	curl -sS -K <(printf 'header = "Authorization: Bearer %s"\n' "${key//\"/\\\"}") "$@"
}

# JSON string body: escape backslash and quote, drop control characters.
json_escape() {
	printf '%s' "$1" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g' | tr -d '\000-\037'
}

# Run a command, killing it after $1 seconds. It reads this function's stdin. The watchdog's output goes to
# /dev/null so a command substitution around this never waits for the sleep.
run_bounded() {
	limit="$1"
	shift
	set -m # In a process group of its own, so that the limit also ends what the command started.
	"$@" <&0 &
	cmd_pid=$!
	set +m
	(sleep "${limit}" && kill -- "-${cmd_pid}") >/dev/null 2>&1 &
	watch_pid=$!
	wait "${cmd_pid}" 2>/dev/null
	kill "${watch_pid}" >/dev/null 2>&1
	return 0
}

# --- Only what the check reads (TRE-5514) --------------------------------------
# Sent: the ids, the tool, the folder, a prompt, and from the tool input the command or file path.
# Never sent: the text being written, old_string, other tool input fields, or anything else. Only one
# fingerprint of them is sent (TRE-6990). Tredy never receives the text: the fingerprint, made with the
# API key, only tells two changes to the same file apart. A command's description is left out:
# it is worded anew on each retry.

random_fingerprint() {
	random=$(od -An -N32 -tx1 /dev/urandom 2>/dev/null | tr -d ' \n') || random=""
	printf '%s' "${random:-none-$$-${RANDOM}${RANDOM}-$(date +%s)}"
}

# Reads the text on stdin. The key goes in with it, never on a command line, where other programs see it.
sha256_hex() {
	if command -v sha256sum >/dev/null 2>&1; then sha256sum; else shasum -a 256; fi 2>/dev/null | cut -c1-64
}

# The fingerprint of the tool input fields that aren't sent; empty when there are none. If it can't be
# made, a random value: that call then matches no other.
unsent_fingerprint() {
	unsent=$(printf '%s' "$1" | jq -cS '
		(.tool_input | if type == "object" then . else {} end)
		| if .command != null then del(.description) else . end
		| del(.command, .file_path, .notebook_path, .path)
		| with_entries(select(.value != null))
		| if . == {} then empty else . end' 2>/dev/null) || {
		random_fingerprint
		return 0
	}
	[ -n "${unsent}" ] || return 0
	digest=$(printf '%s\n%s' "${TREDY_API_KEY}" "${unsent}" | sha256_hex) || digest=""
	case "${digest}" in
		*[!0-9a-f]*) digest="" ;;
	esac
	if [ "${#digest}" -eq 64 ]; then printf '%s' "${digest}"; else random_fingerprint; fi
}

# --- Decide on this machine ------------------------------------------------------
# Needs node, tredy-decide.cjs and tredy-evaluate.cjs beside this script, and a cached copy of the rules
# (the "bundle"). When any of it is missing or fails, local_decision stays empty and the hook only asks Tredy.

# Names who decides, "local" or "server", from local_decision (block, hold, allow, partial or empty) and the server's
# answer: deny, ask, allow, no_answer (not reached) or needs_fixing (can't be asked until someone changes something).
# Partial is an allow that left out a rule or a built-in protection which might stop the action, so it never stands
# in for Tredy's answer.
# The stricter one wins. When both hold, it is the server's: its hold is the one Tredy lists and follows up.
# ponytail: strictest of the two. The alternatives are "local only" (never asks, so Tredy lists nothing the hook
# decided) and "server only" (as before the bundle: nothing is stopped while Tredy can't be reached).
decided_by() {
	case "${local_decision}:$1" in
		block:* | hold:allow | hold:no_answer | hold:needs_fixing | allow:no_answer) printf 'local' ;;
		*) printf 'server' ;;
	esac
}

# Tells Tredy what the hook did with a decision, within 2s.
send_ack() {
	printf '%s' "$1" | tredy_curl -m 2 -o /dev/null \
		-H "Content-Type: application/json" \
		--data-binary @- \
		"${base}/api/v1/claude-code/runtime/ack"
}

# The same, detached, so it never delays the decision.
post_ack() {
	(send_ack "$1" >/dev/null 2>&1 &) >/dev/null 2>&1
}

# Hands the local decision to Claude Code, reports a stop or a hold, and ends the hook. A held call is
# remembered by its id, so tredy-posttool.sh can report that it ran.
apply_local_decision() {
	outcome=""
	report=""
	case "${local_decision}" in
		block) outcome="stopped" ;;
		hold)
			outcome="held"
			[ -z "${local_id}" ] || printf '%s\n' "${local_hash}" 2>/dev/null >"${cache_dir}/held-${local_id}"
			;;
	esac
	printf '%s\n' "${local_output}"
	if [ -n "${outcome}" ] && [ -n "${local_id}" ]; then
		report="{\"tool_use_id\":\"${local_id}\",\"outcome\":\"${outcome}\",\"bundle_hash\":\"${local_hash}\",\"hook_version\":\"${TREDY_HOOK_VERSION}\"}"
	fi
	if [ "${local_decision}" = "block" ]; then
		(record_blocked_call </dev/null >/dev/null 2>&1 &) >/dev/null 2>&1
	elif [ -n "${report}" ]; then
		post_ack "${report}"
	fi
	exit 0
}

# A block comes before Tredy was asked. So Tredy is sent the usual check afterwards, to have the call on record, and
# what it answers changes nothing. The report follows once there is an answer, never before the check and never alone.
record_blocked_call() {
	build_check && post_check && [ -n "${report}" ] && send_ack "${report}"
}

# Sets local_decision, local_hash, local_id and local_output from the cached bundle, within $1 seconds; all empty when
# it can't.
decide_locally() {
	local_decision=""
	local_hash=""
	local_id=""
	local_output=""
	[ -f "${bundle}" ] || return 0
	decided=$(printf '%s' "${payload}" | run_bounded "$1" node "${script_dir}/tredy-decide.cjs" "${bundle}" 2>/dev/null) || return 0
	case "${decided}" in
		"allow
"* | "hold
"* | "block
"* | "partial
"*) ;;
		*) return 0 ;;
	esac
	{
		IFS= read -r local_decision
		IFS= read -r local_hash
		IFS= read -r local_id
		IFS= read -r local_output
	} <<<"${decided}"
}

# What one answer to the request for the bundle does with the cached one. $1 is the HTTP status, empty when there was
# no complete answer; $2 is the body received. Prints:
#   store    a bundle this hook can use: it replaces the cached one.
#   confirm  the cached one is current.
#   drop     the cached one may hold rules that are gone, so from now on only Tredy decides. That is a bundle this hook
#            can't use (such as one made for a newer hook), or a Tredy that has no bundles.
#   keep     Tredy can't be reached: the cached one stays, however old it is.
# Anything else (Tredy can't build the bundle now, or refuses the key, or a proxy answered with a page of its own, or
# the new one was damaged on its way, or this computer was too slow to check it) keeps it until a day after the last
# store or confirm, which is the file's time, and then drops it. ponytail: one day, fixed.
bundle_fate() {
	answer="$1"
	if [ "${answer}" = "200" ]; then
		answer=$(run_bounded 1 node "${script_dir}/tredy-decide.cjs" --check "$2" "$2.headers" 2>/dev/null)
		answer="${answer:-not checked}"
	fi
	case "${answer}" in
		usable) printf 'store' ;;
		304) printf 'confirm' ;;
		unusable | 404) printf 'drop' ;;
		"") printf 'keep' ;;
		*) if [ -n "$(find "${bundle}" -mmin +1440 2>/dev/null)" ]; then printf 'drop'; else printf 'keep'; fi ;;
	esac
}

# Asks Tredy for the bundle, within $1 seconds, saying which one is here ($2: its hash, or empty) so an unchanged one
# isn't sent again. Succeeds only when a new bundle was stored.
# ponytail: at most once a minute, fixed.
refresh_bundle() {
	now=$(date +%s)
	last=""
	[ ! -f "${bundle}.tried" ] || IFS= read -r last <"${bundle}.tried"
	case "${last}" in
		"" | *[!0-9]*) last=0 ;;
	esac
	if [ "${now}" -ge "${last}" ] && [ $((now - last)) -lt 60 ]; then
		return 1
	fi
	printf '%s\n' "${now}" >"${bundle}.tried" || return 1
	fetched=$(mktemp "${bundle}.new.XXXXXX") || return 1
	limit="$1"
	if [ -n "$2" ]; then
		set -- -H "If-None-Match: \"$2\""
	else
		set --
	fi
	fetch_status=$(tredy_curl -m "${limit}" -o "${fetched}" -D "${fetched}.headers" -w '%{http_code}' "$@" \
		"${base}/api/v1/policy/bundle") || fetch_status=""
	stored=1
	case "$(bundle_fate "${fetch_status}" "${fetched}")" in
		store) mv -f "${fetched}" "${bundle}" && stored=0 ;;
		confirm) touch -c "${bundle}" ;;
		drop) rm -f "${bundle}" ;;
	esac
	rm -f "${fetched}" "${fetched}.headers"
	# Leftovers: a download that was cut off, a held call that was never run, and the bundle of another key.
	find "${cache_dir}" -maxdepth 1 -type f \( -name 'bundle-*.new.*' -mmin +10 -o -name 'held-*' -mtime +1 \
		-o -name 'bundle-*' ! -name "${bundle##*/}*" -mtime +30 \) -exec rm -f {} +
	return "${stored}"
}

# The bundle's file name is made from the API address and the key, so another key never reads this one's rules.
# Files are for this user only.
#
# The longest an action waits, in seconds. The plugin's hooks.json ends the hook after 10, and the action goes ahead.
# The settings.json and the rollout file that the web app serves set no limit, so there only these limits apply.
#   with a cached bundle:  decide 3, git 0.3, Tredy 3                             = 6.3
#   without one:           download 2, check it 1, decide 2, git 0.3, Tredy 3     = 8.3
# The rest is for starting programs. So only an action without a cached bundle waits for a download. With one that
# can't be used, or not in time, Tredy decides this action and a new bundle is fetched in the background.
start_local_decision() {
	command -v node >/dev/null 2>&1 || return 0
	script_dir=$(cd "$(dirname "$0")" >/dev/null 2>&1 && pwd) || return 0
	cache_dir="${CLAUDE_PLUGIN_DATA:-${HOME}/.claude/tredy}"
	umask 077
	[ -d "${cache_dir}" ] || mkdir -p "${cache_dir}" 2>/dev/null || return 0
	cache_id=$(printf '%s\n%s' "${base}" "${TREDY_API_KEY}" | sha256_hex) || return 0
	[ "${#cache_id}" -eq 64 ] || return 0
	bundle="${cache_dir}/bundle-${cache_id}.json"

	if [ -f "${bundle}" ]; then
		decide_locally 3
		(refresh_bundle 10 "${local_hash}" </dev/null >/dev/null 2>&1 &) >/dev/null 2>&1
	elif refresh_bundle 2 "" 2>/dev/null; then
		decide_locally 2
	fi
}

# --- Ask Tredy -------------------------------------------------------------------
# Without jq or python3 the payload can't be cut down reliably, and input that isn't a JSON object
# can't be read; either way nothing is sent and the action goes through unchecked, saying so.
# Turns payload into the body of the check. When it can't, fails with check_problem saying why.
build_check() {
	if command -v jq >/dev/null 2>&1; then
		fingerprint=$(unsent_fingerprint "${payload}")
		payload=$(printf '%s' "${payload}" | jq -c --arg fingerprint "${fingerprint}" '
			def keep: with_entries(select(.value != null));
			if type != "object" then error("not an object") else . end
			| . as $in
			| ($in.tool_input | if type == "object" then . else {} end) as $ti
			| ({hook_event_name, tool_name, tool_use_id, session_id, cwd, prompt} | keep)
			+ {tool_input: (({command: $ti.command, file_path: $ti.file_path, notebook_path: $ti.notebook_path, path: $ti.path} | keep)
				+ (if $fingerprint == "" then {} else {unsent_fingerprint: $fingerprint} end))}' 2>/dev/null) || payload=""
	elif command -v python3 >/dev/null 2>&1; then
		# The plugin's own key isn't in the environment, so it is handed over here.
		payload=$(printf '%s' "${payload}" | TREDY_API_KEY="${TREDY_API_KEY}" python3 -c '
import hashlib, json, os, sys
body = json.load(sys.stdin)
if not isinstance(body, dict):
    sys.exit(1)
kept = {key: body[key] for key in ("hook_event_name", "tool_name", "tool_use_id", "session_id", "cwd", "prompt") if body.get(key) is not None}
tool_input = body.get("tool_input")
tool_input = tool_input if isinstance(tool_input, dict) else {}
kept["tool_input"] = {key: tool_input[key] for key in ("command", "file_path", "notebook_path", "path") if tool_input.get(key) is not None}
skipped = ["command", "file_path", "notebook_path", "path"] + (["description"] if tool_input.get("command") is not None else [])
unsent = {key: value for key, value in tool_input.items() if key not in skipped and value is not None}
if unsent:
    try:
        # The same text the jq path hashes: the key, a newline, then compact JSON with sorted keys.
        text = os.environ["TREDY_API_KEY"] + "\n" + json.dumps(unsent, sort_keys=True, separators=(",", ":"), ensure_ascii=False)
        fingerprint = hashlib.sha256(text.encode()).hexdigest()
    except Exception:
        fingerprint = os.urandom(32).hex()
    kept["tool_input"]["unsent_fingerprint"] = fingerprint
print(json.dumps(kept, separators=(",", ":"), ensure_ascii=False))
' 2>/dev/null) || payload=""
	else
		check_problem="no_jq_or_python3"
		return 1
	fi
	if [ -z "${payload}" ]; then
		check_problem="unreadable_input"
		return 1
	fi

	enriched=$(enrich_payload 2>/dev/null) || enriched=""
	case "${enriched}" in
		"{\"tredy_context\":"*) payload="${enriched}" ;;
	esac
}

# --- Who/where enrichment -----------------------------------------------------
# Adds {"tredy_context":{os_user,hostname,git_repo,git_remote,git_branch}} so a risk
# owner can see who ran the held command and in which repo. Best effort: any failure
# posts the original payload unchanged, and git lookups are capped at ~300ms total.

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
		git_out=$(GIT_OPTIONAL_LOCKS=0 GIT_TERMINAL_PROMPT=0 run_bounded 0.3 git_lookup "${cwd}") || git_out=""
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

# Sends the check and prints Tredy's answer, then its HTTP status on a line of its own.
# Pipe the payload instead of passing it via -d, which would treat a leading @ as a filename.
post_check() {
	printf '%s' "${payload}" | tredy_curl -m 3 \
		-H "Content-Type: application/json" \
		--data-binary @- \
		-w '\n%{http_code}' \
		"${base}/api/v1/claude-code/runtime/check" \
		2>/dev/null
}

# --- Run ---------------------------------------------------------------------------
local_decision=""
start_local_decision
if [ "${local_decision}" = "block" ]; then
	apply_local_decision
fi

build_check || not_checked "${check_problem}"
reply=$(post_check) || not_checked "unreachable"
status=$(printf '%s' "${reply}" | tail -n 1)
response=$(printf '%s' "${reply}" | sed '$d')
case "${status}" in
	2??) ;;
	401 | 403) not_checked "key_refused" ;;
	*) not_checked "server_error" ;;
esac

# Only forward something that looks like the JSON object Claude Code expects.
# A captive portal or proxy returning 200 HTML would otherwise break parsing.
first_char=$(printf '%s' "${response}" | tr -d '[:space:]' | cut -c1)
if [ "${first_char}" != "{" ]; then
	not_checked "bad_response"
fi

delivered=$(printf '%s' "${response}" | tr -d '\n' |
	grep -Eo '"permissionDecision"[[:space:]]*:[[:space:]]*"(deny|ask)"' | head -n 1 |
	grep -Eo '(deny|ask)"$' | tr -d '"' 2>/dev/null) || delivered=""
if [ "$(decided_by "${delivered:-allow}")" = "local" ]; then
	apply_local_decision
fi
printf '%s\n' "${response}"

# --- Confirm the hand-off (ACK) ---------------------------------------------------
# Tredy shows "Blocked" only for a stop it can prove: tell it this deny (or ask) was handed
# to Claude Code, keyed by the call's tool_use_id. A deny with no PostToolUse after it is then
# a confirmed stop.
if [ -n "${delivered}" ]; then
	# The payload sent above is the cut one: small, with no written text, so read it whole.
	# jq when available; sed otherwise.
	tool_use_id=""
	if command -v jq >/dev/null 2>&1; then
		tool_use_id=$(printf '%s' "${payload}" | jq -r '.tool_use_id // empty' 2>/dev/null) || tool_use_id=""
	fi
	if [ -z "${tool_use_id}" ]; then
		tool_use_id=$(printf '%s' "${payload}" | tr '\n' ' ' |
			sed -n 's/.*"tool_use_id"[[:space:]]*:[[:space:]]*"\([^"\\]*\)".*/\1/p' 2>/dev/null) || tool_use_id=""
	fi
	if [ -n "${tool_use_id}" ]; then
		post_ack "{\"tool_use_id\":\"$(json_escape "${tool_use_id}")\",\"permission_decision\":\"${delivered}\",\"hook_version\":\"$(json_escape "${TREDY_HOOK_VERSION}")\"}"
	fi
fi
exit 0
