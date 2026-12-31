#!/usr/bin/env bash
# Runs the real hook scripts against made-up rules (bundle.json). Talks only to local ports.
# Needs bash, curl, node, and jq or python3. Usage: tests/run.sh
# Works in a new folder under the system's temporary folder, and deletes nothing.
set -u

here=$(cd "$(dirname "$0")" && pwd) || exit 1
scripts="${here}/../scripts"
work=$(mktemp -d) || exit 1
[ -d "${work}" ] || exit 1
server="${work}/server"
mkdir "${server}" "${work}/home" "${work}/bin" || exit 1
stub_pid=""
trap '[ -z "${stub_pid}" ] || kill "${stub_pid}" 2>/dev/null' EXIT

hash=$(printf 'ab%.0s' {1..32})
closed="http://127.0.0.1:1"
failures=0
cases=0

check() { # name, what was got, a pattern it must match
	# shellcheck disable=SC2053
	if [[ "$2" == $3 ]]; then
		printf 'ok    %s\n' "$1"
	else
		printf 'FAIL  %s\n      got:      %s\n      expected: %s\n' "$1" "$2" "$3"
		failures=$((failures + 1))
	fi
}

sha256() {
	if command -v sha256sum >/dev/null 2>&1; then sha256sum; else shasum -a 256; fi | cut -c1-64
}

fresh() { # url, key: a new, empty cache, and a server with its usual answers.
	cases=$((cases + 1))
	data="${work}/data-${cases}"
	mkdir "${data}" || exit 1
	file="${data}/bundle-$(printf '%s\n%s' "$1" "$2" | sha256).json"
	for name in log bundle-status check-status check; do : >"${server}/${name}"; done
}

synced() { # url, key: as after a sync a moment ago, so no refresh is due.
	fresh "$1" "$2"
	cp "${here}/bundle.json" "${file}"
	date +%s >"${file}.tried"
}

hook() { # script, url, key, path, hook event, tool, tool_use_id
	printf '{"hook_event_name":"%s","tool_name":"%s","tool_use_id":"%s","session_id":"s","cwd":"/","tool_input":{"command":"echo hi","file_path":"/tmp/x","content":"the text"}}' "$5" "$6" "$7" |
		env -i PATH="$4" HOME="${work}/home" CLAUDE_PLUGIN_DATA="${data}" \
			CLAUDE_PLUGIN_OPTION_TREDY_URL="$2" CLAUDE_PLUGIN_OPTION_API_KEY="$3" "${scripts}/$1"
}
pre() { hook tredy-pretool.sh "$1" "$2" "${PATH}" PreToolUse "$3" "$4"; } # url, key, tool, tool_use_id
post() { hook tredy-posttool.sh "$1" "$2" "${PATH}" "$3" "$4" "$5"; }     # url, key, event, tool, tool_use_id

requests() { # What the server got, once the hook's background requests are in.
	sleep 0.7
	cat "${server}/log"
}

deny='*"permissionDecision":"deny"*'
ask='*"permissionDecision":"ask"*'
unchecked='{"systemMessage":"Tredy: action not checked (unreachable)"}'

echo "# Tredy can't be reached, the rules were synced before"
synced "${closed}" key-one
check "a block rule stops the command" "$(pre "${closed}" key-one Bash t1)" "${deny}"
check "its message names the rule" "$(pre "${closed}" key-one Bash t1)" '*Tredy blocked this action. Rule: Example: no shell commands.*'
check "a hold rule asks a person" "$(pre "${closed}" key-one Write t1)" "${ask}"
check "an action no rule stops goes ahead silently" "$(pre "${closed}" key-one Read t1)" '{}'
check "another key doesn't read these rules" "$(pre "${closed}" key-two Bash t1)" "${unchecked}"
check "another address doesn't read these rules" "$(pre "http://127.0.0.1:2" key-one Bash t1)" "${unchecked}"

for tool in bash cat curl sed tr cut head tail grep jq python3 date id hostname basename dirname git sleep od sha256sum shasum; do
	found=$(command -v "${tool}") && ln -s "${found}" "${work}/bin/${tool}"
done
check "without node, the hook does what it did before" \
	"$(hook tredy-pretool.sh "${closed}" key-one "${work}/bin" PreToolUse Bash t1)" "${unchecked}"

touch -t 202001010000 "${file}"
check "old rules still count" "$(pre "${closed}" key-one Bash t1)" "${deny}"
: >"${file}.refused"
check "but not a day after Tredy refused the key" "$(pre "${closed}" key-one Bash t1)" "${unchecked}"
touch "${file}"
check "within that day they do" "$(pre "${closed}" key-one Bash t1)" "${deny}"
echo '{"hash":' >"${file}"
check "a damaged cache never stops a command" "$(pre "${closed}" key-one Bash t1)" "${unchecked}"

echo "# Tredy answers"
node "${here}/stub.cjs" "${server}" &
stub_pid=$!
for _ in {1..50}; do
	[ -s "${server}/port" ] && break
	sleep 0.1
done
url="http://127.0.0.1:$(cat "${server}/port")"

fresh "${url}" key-one
check "the first action fetches the rules and is decided by them" "$(pre "${url}" key-one Bash t1)" "${deny}"
got=$(requests)
check "the cache is for this user only" "$(find "${data}" -type f ! -perm 600)" ""
check "a stop is reported once, with the rules' hash" "$(printf '%s' "${got}" | grep -v /policy/bundle)" \
	"POST /api/v1/claude-code/runtime/ack  {\"tool_use_id\":\"t1\",\"outcome\":\"stopped\",\"bundle_hash\":\"${hash}\",\"hook_version\":\"20*\"}"

synced "${url}" key-one
echo 0 >"${file}.tried"
check "an allow is silent" "$(pre "${url}" key-one Read t1)" '{}'
pre "${url}" key-one Read t1 >/dev/null
got=$(requests)
check "a refresh names the rules it has" "${got}" "*GET /api/v1/policy/bundle \"${hash}\"*"
check "there is one refresh a minute" "$(printf '%s\n' "${got}" | grep -c /policy/bundle)" 1
check "an allow still asks Tredy" "$(printf '%s\n' "${got}" | grep -c /runtime/check)" 2
check "an allow sends no report" "$(printf '%s\n' "${got}" | grep -c /ack)" 0
check "a file's text is never sent" "$(printf '%s\n' "${got}" | grep -c 'the text')" 0

for status in 403 503; do
	synced "${url}" key-one
	echo 0 >"${file}.tried"
	echo "${status}" >"${server}/bundle-status"
	pre "${url}" key-one Read t1 >/dev/null
	requests >/dev/null
	check "a ${status} keeps the cached rules" "$(pre "${url}" key-one Bash t1)" "${deny}"
done

synced "${url}" key-one
check "a hold here is stricter than Tredy's allow" "$(pre "${url}" key-one Write t2)" "${ask}"
check "the hold is reported" "$(requests)" "*/ack  {\"tool_use_id\":\"t2\",\"outcome\":\"held\",\"bundle_hash\":\"${hash}\"*"
: >"${server}/log"
post "${url}" key-one PostToolUse Write t2
check "a held call that ran is reported as done, and only that" "$(requests)" \
	"POST /api/v1/claude-code/runtime/ack  {\"tool_use_id\":\"t2\",\"outcome\":\"done\",\"bundle_hash\":\"${hash}\"*"
check "and then forgotten" "$(find "${data}" -name 'held-*')" ""
pre "${url}" key-one Write t3 >/dev/null
requests >/dev/null
: >"${server}/log"
post "${url}" key-one PostToolUseFailure Write t3
check "a held call that failed is reported as failed" "$(requests)" '*/ack *"tool_use_id":"t3","outcome":"failed"*'
: >"${server}/log"
post "${url}" key-one PostToolUseFailure Read t4
check "another failed call is not reported" "$(requests)" ""
post "${url}" key-one PostToolUse Read t4
check "another call that ran is reported as before" "$(requests)" 'POST /api/v1/claude-code/runtime/check *"tool_use_id":"t4"*'

for answer in deny ask; do
	synced "${url}" key-one
	echo "{\"hookSpecificOutput\":{\"permissionDecision\":\"${answer}\",\"permissionDecisionReason\":\"from Tredy\"}}" >"${server}/check"
	check "Tredy's ${answer} decides over a hold here" "$(pre "${url}" key-one Write t5)" "*\"${answer}\"*from Tredy*"
	check "and only its confirmation is sent" "$(requests | grep /ack)" "POST */ack  {\"tool_use_id\":\"t5\",\"permission_decision\":\"${answer}\",*"
done

synced "${url}" key-one
echo 403 >"${server}/check-status"
check "a refused key is said on an allow" "$(pre "${url}" key-one Read t6)" '*not checked (key_refused)*'
check "a refused key doesn't lift a hold" "$(pre "${url}" key-one Write t6)" "${ask}"

echo
if [ "${failures}" -gt 0 ]; then
	echo "${failures} failed"
	exit 1
fi
echo "all passed"
