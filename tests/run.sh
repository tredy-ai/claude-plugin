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

hash=$(sed -n 's/^  "hash": "\(.*\)"$/\1/p' "${here}/bundle.json")
closed="http://127.0.0.1:1"
failures=0
passed=0
cases=0

check() { # name, what was got, a pattern it must match
	# shellcheck disable=SC2053
	if [[ "$2" == $3 ]]; then
		printf 'ok    %s\n' "$1"
		passed=$((passed + 1))
	else
		printf 'FAIL  %s\n      got:      %s\n      expected: %s\n' "$1" "$2" "$3"
		failures=$((failures + 1))
	fi
}

sha256() {
	if command -v sha256sum >/dev/null 2>&1; then sha256sum; else shasum -a 256; fi | cut -c1-64
}

fresh() { # url, key: a new, empty cache, and a server with its usual answers, once earlier requests are in.
	sleep 0.5
	cases=$((cases + 1))
	data="${work}/data-${cases}"
	mkdir "${data}" || exit 1
	file="${data}/bundle-$(printf '%s\n%s' "$1" "$2" | sha256).json"
	for name in log auth bundle bundle-status bundle-etag bundle-delay check check-status check-delay; do : >"${server}/${name}"; done
}

synced() { # url, key: as after a sync a moment ago, so no refresh is due.
	fresh "$1" "$2"
	cp "${here}/bundle.json" "${file}"
	date +%s >"${file}.tried"
}

rules() { # JavaScript that changes `bundle`; only(id, change) keeps one rule, changed. Prints the made-up rules after it,
	# with the hash that belongs to them.
	node -e '
		const bundle = require(process.argv[1]);
		const only = (id, change) => (bundle.rules = bundle.rules.filter(rule => rule.id === id).map(rule => ({ ...rule, ...change })));
		eval(process.argv[2]);
		bundle.hash = require(process.argv[3]).bundleHash(bundle);
		console.log(JSON.stringify(bundle));
	' "${here}/bundle.json" "$1" "${scripts}/tredy-decide.cjs"
}

due() { echo 0 >"${file}.tried"; } # The next action asks for the bundle again.

aged() { # hours: as if the last answer that confirmed the cached bundle was that long ago.
	node -e 'const t = Date.now() / 1000 - process.argv[2] * 3600; require("node:fs").utimesSync(process.argv[1], t, t)' "${file}" "$1"
}

raw() { # script, url, key, path: the hook, with its input on stdin
	env -i PATH="$4" HOME="${work}/home" CLAUDE_PLUGIN_DATA="${data}" \
		CLAUDE_PLUGIN_OPTION_TREDY_URL="$2" CLAUDE_PLUGIN_OPTION_API_KEY="$3" "${scripts}/$1"
}
hook() { # script, url, key, path, hook event, tool, tool_use_id
	printf '{"hook_event_name":"%s","tool_name":"%s","tool_use_id":"%s","session_id":"s","cwd":"/","tool_input":{"command":"echo hi","file_path":"/tmp/x","content":"the text"}}' "$5" "$6" "$7" |
		raw "$1" "$2" "$3" "$4"
}
pre() { hook tredy-pretool.sh "$1" "$2" "${PATH}" PreToolUse "$3" "$4"; } # url, key, tool, tool_use_id
post() { hook tredy-posttool.sh "$1" "$2" "${PATH}" "$3" "$4" "$5"; }     # url, key, event, tool, tool_use_id

slow_node() { # seconds: puts a node first on the PATH that waits that long before it starts
	mkdir -p "${work}/slow"
	printf '#!/bin/bash\nsleep %s\nexec "%s" "$@"\n' "$1" "$(command -v node)" >"${work}/slow/node"
	chmod +x "${work}/slow/node"
}
slow_pre() { hook tredy-pretool.sh "$1" "$2" "${work}/slow:${PATH}" PreToolUse "$3" "$4"; } # as pre, with that node

requests() { # What the server got, once the hook's background requests are in.
	sleep 0.7
	cat "${server}/log"
}

order() { # The hook's requests to the server so far, in the order they came in, without those for the rules.
	grep -o 'runtime/[a-z]*' "${server}/log" | tr '\n' ' '
}

count() { # text, pattern: the lines that have it
	printf '%s\n' "$1" | grep -c "$2"
}

deny='*"permissionDecision":"deny"*'
ask='*"permissionDecision":"ask"*'
unchecked='{"systemMessage":"Tredy: action not checked (unreachable)"}'

echo "# The hash of the rules"
# The one in bundle.json was made with the server's own code. Make it that way again when the file changes.
check "is made as Tredy makes it" "$(rules '' | grep -o '"hash":"[^"]*"')" "\"hash\":\"${hash}\""
check "doesn't depend on when a rule was saved" \
	"$(rules 'bundle.rules[0].updatedAt = "x"; bundle.compiledAt = "x"' | grep -o '"hash":"[^"]*"')" "\"hash\":\"${hash}\""

# This one was built by the server's own code, whole, and is never changed here.
built="${here}/server-bundle.json"
check "is the one Tredy gave the rules it built" \
	"$(node -p 'require(process.argv[1]).bundleHash(require(process.argv[2]))' "${scripts}/tredy-decide.cjs" "${built}")" \
	"$(node -p 'require(process.argv[1]).hash' "${built}")"
synced "${closed}" key-one
cp "${built}" "${file}"
check "those rules stop a command" "$(pre "${closed}" key-one Bash t1)" "${deny}"
check "and ask a person about a write" "$(pre "${closed}" key-one Write t1)" "${ask}"

echo "# Tredy can't be reached, the rules were synced before"
synced "${closed}" key-one
check "a block rule stops the command" "$(pre "${closed}" key-one Bash t1)" "${deny}"
pre "${closed}" key-one Bash t1 >/dev/null 2>&1
check "and the hook ends normally" "$?" 0
check "and says nothing else" "$(pre "${closed}" key-one Bash t1 2>&1 | grep -c .)" 1
check "its message has the rule and the reason" "$(pre "${closed}" key-one Bash t1)" \
	'*"Tredy blocked this action. Rule: Example: no shell commands. Made-up reason."*'
check "though the rules have one that allows it, listed first" \
	"$(rules '' | grep -c '"rules":\[{"id":7,[^{]*"actions":\["Bash"\],[^{]*"decision":"allow"')" 1
check "a hold rule asks a person" "$(pre "${closed}" key-one Write t1)" "${ask}"
check "an action no rule stops goes ahead silently" "$(pre "${closed}" key-one Read t1)" '{}'
check "a rule with an exception for a kind of data, or for a department, is left to Tredy" "$(pre "${closed}" key-one Edit t1)" "${unchecked}"
check "another key doesn't read these rules" "$(pre "${closed}" key-two Bash t1)" "${unchecked}"
check "another address doesn't read these rules" "$(pre "http://127.0.0.1:2" key-one Bash t1)" "${unchecked}"

for tool in bash cat curl sed tr cut head tail grep jq python3 date id hostname basename dirname git sleep od sha256sum shasum; do
	found=$(command -v "${tool}") && ln -s "${found}" "${work}/bin/${tool}"
done
check "without node, the hook does what it did before" \
	"$(hook tredy-pretool.sh "${closed}" key-one "${work}/bin" PreToolUse Bash t1)" "${unchecked}"

later="2999-01-01T00:00:00.000Z"
department='scope: { type: "department", id: "7" }'
while IFS='|' read -r what change expected; do
	synced "${closed}" key-one
	rules "${change}" >"${file}"
	check "left to Tredy, and that is said: ${what}" "$(pre "${closed}" key-one Bash t1)" "${expected}"
done <<EOF
a rule for a department|only(1, { ${department} })|${unchecked}
a rule for an agent|only(1, { scope: { type: "agent", id: "7" } })|${unchecked}
a rule for a service|only(1, { scope: { type: "service", id: "7" } })|${unchecked}
a rule for a kind of data|only(1, { dataCategories: ["personal"] })|${unchecked}
an exception for a kind of data|only(1, { exceptions: [{ id: "a", dataCategory: "public", expiresAt: "${later}" }] })|${unchecked}
an exception for a department|only(1, { exceptions: [{ id: "a", action: "Bash", departmentId: "7", expiresAt: "${later}" }] })|${unchecked}
an exception for a kind of data and this tool|only(1, { exceptions: [{ id: "a", action: "Bash", dataCategory: "public", expiresAt: "${later}" }] })|${unchecked}
an exception for a department and this kind of instance|only(1, { exceptions: [{ id: "a", instance: "unsanctioned", departmentId: "7", expiresAt: "${later}" }] })|${unchecked}
the same, when the rules sanction this tool|bundle.sanctionedInstances = ["claude"]; only(1, { exceptions: [{ id: "a", instance: "sanctioned", departmentId: "7", expiresAt: "${later}" }] })|${unchecked}
an exception for a kind of data and this host|only(1, { exceptions: [{ id: "a", host: "Claude", dataCategory: "public", expiresAt: "${later}" }] })|${unchecked}
EOF

# Tredy's built-in protections read the command or the path, and only a file read has none.
for tool in Bash Write Edit; do
	synced "${closed}" key-one
	rules 'only(4, {})' >"${file}"
	check "left to Tredy, and that is said: ${tool} when no rule stops it, for Tredy's built-in protections" \
		"$(pre "${closed}" key-one "${tool}" t1)" "${unchecked}"
done
reads="actions: [\"Read\"], ${department}"
while IFS='|' read -r what change expected; do
	synced "${closed}" key-one
	rules "${change}" >"${file}"
	check "a file read, ${what}" "$(pre "${closed}" key-one Read t1)" "${expected}"
done <<EOF
left to Tredy, and that is said: a rule for a department|only(1, { ${reads} })|${unchecked}
but not for a rule that stops nothing|only(1, { ${reads}, decision: "allow" })|{}
but not for a rule that only watches|only(1, { ${reads}, mode: "watch" })|{}
but not for a rule for another tool|only(1, { ${department}, actions: ["Edit"] })|{}
but not for a rule for another channel|only(1, { ${reads}, channels: ["mcp"] })|{}
EOF
synced "${closed}" key-one
rules "bundle.rules.push({ ...bundle.rules.find(rule => rule.id === 1), id: 9, ${department} })" >"${file}"
check "a block here stands when another rule is left to Tredy" "$(pre "${closed}" key-one Bash t1)" "${deny}"

while IFS='|' read -r what exception; do
	synced "${closed}" key-one
	rules "only(1, { exceptions: [{ id: \"a\", ${exception} }] })" >"${file}"
	check "decided here: an exception ${what}" "$(pre "${closed}" key-one Bash t1)" "${deny}"
done <<EOF
for a kind of data that has expired|dataCategory: "public", expiresAt: "2020-01-01T00:00:00.000Z"
for a department that has expired|action: "Bash", departmentId: "7", expiresAt: "2020-01-01T00:00:00.000Z"
for a kind of data and another tool|action: "Write", dataCategory: "public", expiresAt: "${later}"
for a kind of data without an end date|dataCategory: "public"
for a department and nothing else|departmentId: "7", expiresAt: "${later}"
for a department and another host|departmentId: "7", host: "github.com", expiresAt: "${later}"
for a kind of data and another host|dataCategory: "public", host: "github.com", expiresAt: "${later}"
for a department and another kind of instance|departmentId: "7", instance: "sanctioned", expiresAt: "${later}"
EOF

synced "${closed}" key-one
slow_node 1.2
check "a node that takes over a second to start still stops the command" "$(slow_pre "${closed}" key-one Bash t1)" "${deny}"
slow_node 8
started=$(date +%s)
check "with a node that takes longer than the limit, nothing is decided here, and that is said" \
	"$(slow_pre "${closed}" key-one Bash t1)" "${unchecked}"
check "(it took less than 5 seconds)" "$(($(date +%s) - started))" '[0-4]'

aged 10000
due
check "rules of any age count while Tredy can't be reached" "$(pre "${closed}" key-one Bash t1)" "${deny}"
sleep 0.5
check "and still do after asking for new ones" "$(pre "${closed}" key-one Bash t1)" "${deny}"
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
check "a stop is reported once, with the rules' hash" "$(printf '%s' "${got}" | grep /ack)" \
	"POST /api/v1/claude-code/runtime/ack  {\"tool_use_id\":\"t1\",\"outcome\":\"stopped\",\"bundle_hash\":\"${hash}\",\"hook_version\":\"20*\"}"

synced "${url}" key-one
echo 2500 >"${server}/check-delay"
started=$(date +%s)
check "a block here doesn't wait for Tredy" "$(pre "${url}" key-one Bash t1)" "${deny}"
check "(it took less than 2 seconds)" "$(($(date +%s) - started))" '[01]'
got=$(requests)
check "Tredy is then sent one check" "$(count "${got}" '/runtime/check .*"tool_use_id":"t1"')" 1
check "and no report before it has answered" "$(order)" 'runtime/check '
sleep 2.5
check "then one report, after the check" "$(order)" 'runtime/check runtime/ack '

synced "${url}" key-one
echo 500 >"${server}/check-status"
pre "${url}" key-one Bash t1 >/dev/null
requests >/dev/null
check "an error is an answer too: the report follows" "$(order)" 'runtime/check runtime/ack '

synced "${url}" key-one
echo 4500 >"${server}/check-delay"
check "a block stands when Tredy never answers the check" "$(pre "${url}" key-one Bash t1)" "${deny}"
sleep 4.5
check "and no report follows" "$(order)" 'runtime/check '

for id in '' ',"tool_use_id":""' ',"tool_use_id":7'; do
	synced "${url}" key-one
	check "a call without a usable id is stopped too (${id:-none})" \
		"$(printf '{"tool_name":"Bash"%s}' "${id}" | raw tredy-pretool.sh "${url}" key-one "${PATH}")" "${deny}"
	check "and isn't reported under a made-up one" "$(count "$(requests)" '/ack ')" 0
done

synced "${url}" key-one
due
check "an allow is silent" "$(pre "${url}" key-one Read t1)" '{}'
pre "${url}" key-one Read t1 >/dev/null
got=$(requests)
check "a refresh names the rules it has" "${got}" "*GET /api/v1/policy/bundle \"${hash}\"*"
check "there is one refresh a minute" "$(printf '%s\n' "${got}" | grep -c /policy/bundle)" 1
check "an allow still asks Tredy" "$(printf '%s\n' "${got}" | grep -c /runtime/check)" 2
check "an allow sends no report" "$(printf '%s\n' "${got}" | grep -c /ack)" 0
check "a file's text is never sent" "$(printf '%s\n' "${got}" | grep -c 'the text')" 0

synced "${url}" key-one
rules "only(1, { ${department} })" >"${file}"
due
check "a rule left to Tredy, and Tredy allows" "$(pre "${url}" key-one Bash t1)" '{}'
check "and a refresh still names the rules it has" "$(requests | grep -c 'GET /api/v1/policy/bundle "[0-9a-f]*"')" 1
synced "${url}" key-one
rules "only(1, { ${department} })" >"${file}"
echo '{"hookSpecificOutput":{"permissionDecision":"deny","permissionDecisionReason":"from Tredy"}}' >"${server}/check"
check "a rule left to Tredy, and Tredy blocks" "$(pre "${url}" key-one Bash t1)" '*"deny"*from Tredy*'

refreshed() { # One action that asks for the bundle, and the wait for the answer.
	due
	pre "${url}" key-one Read t1 >/dev/null
	requests >/dev/null
}

for status in 403 503; do
	synced "${url}" key-one
	echo "${status}" >"${server}/bundle-status"
	aged 23
	refreshed
	check "a ${status} keeps the rules for a day" "$(pre "${url}" key-one Bash t1)" "${deny}"
	aged 25
	refreshed
	check "and then drops them" "$(pre "${url}" key-one Bash t1)" '{}'
done

synced "${url}" key-one
aged 25
refreshed
echo 503 >"${server}/bundle-status"
refreshed
check "a 304 starts the day again" "$(pre "${url}" key-one Bash t1)" "${deny}"

for page in '<html>portal' '{"signIn":true}' "$(sed 's/"block"/"allow"/' "${here}/bundle.json")"; do
	synced "${url}" key-one
	due
	echo 200 >"${server}/bundle-status"
	echo "${page}" >"${server}/bundle"
	echo '<html>portal' >"${server}/check"
	check "a proxy answers everything with ${page:0:20}: the command is stopped" "$(pre "${url}" key-one Bash t1)" "${deny}"
	check "Tredy was asked for the rules" "$(count "$(requests)" /policy/bundle)" 1
	check "the cached rules are kept" "$(cmp "${here}/bundle.json" "${file}" 2>&1)" ""
	check "and still stop the command" "$(pre "${url}" key-one Bash t1)" "${deny}"
	aged 25
	refreshed
	check "but not for longer than a day" "$(find "${data}" -name '*.json')" ""
done

synced "${url}" key-one
sed '/^  "rules"/,/^  \],/c\
  "rules": [],
' "${here}/bundle.json" >"${file}"
due
echo 503 >"${server}/check-status"
check "cached rules that don't match their hash aren't used" "$(pre "${url}" key-one Bash t1)" '*not checked (server_error)*'
check "Tredy is asked for all the rules" "$(requests | grep -c 'GET /api/v1/policy/bundle  $')" 1
check "and they are back" "$(cmp "${here}/bundle.json" "${file}" 2>&1)" ""
check "and stop the command" "$(pre "${url}" key-one Bash t1)" "${deny}"

for case in "404" "a newer schema" "a rule it can't read" "another hash than its header"; do
	synced "${url}" key-one
	echo 200 >"${server}/bundle-status"
	case "${case}" in
		404) echo 404 >"${server}/bundle-status" ;;
		"a newer schema") rules 'bundle.schemaVersion = 4' >"${server}/bundle" ;;
		"a rule it can't read") rules 'only(1, { kind: "new" })' >"${server}/bundle" ;;
		*) printf 'cd%.0s' {1..32} >"${server}/bundle-etag" ;;
	esac
	refreshed
	check "the rules are dropped after: ${case}" "$(pre "${url}" key-one Bash t1)" '{}'
	check "and Tredy is asked" "$(count "$(requests)" /runtime/check)" 2
done

synced "${url}" key-one
touch "${file}.new.now"
touch -t 202001010000 "${file}.new.old"
refreshed
check "a cut-off download is swept, one under way isn't" "$(cd "${data}" && echo *.new.*)" '*.new.now'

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
echo '{"hookSpecificOutput":{"permissionDecision":"allow","permissionDecisionReason":"from Tredy"}}' >"${server}/check"
check "a hold here stands when Tredy says allow" "$(pre "${url}" key-one Write t5)" "${ask}"

synced "${url}" key-one
echo 403 >"${server}/check-status"
check "a refused key is said on an allow" "$(pre "${url}" key-one Read t6)" '*not checked (key_refused)*'
check "a refused key doesn't lift a hold" "$(pre "${url}" key-one Write t6)" "${ask}"

echo "# The local check fails, so only Tredy decides"
synced "${url}" key-one
check "input that isn't JSON" "$(echo 'not json' | raw tredy-pretool.sh "${url}" key-one "${PATH}")" '*not checked (unreadable_input)*'
rules 'bundle.schemaVersion = 4' >"${file}"
check "cached rules of another schema" "$(pre "${url}" key-one Bash t7)" '{}'
check "and Tredy is asked" "$(count "$(requests)" /runtime/check)" 1
mkdir "${work}/scripts"
cp "${scripts}"/* "${work}/scripts/"
for body in 'throw new Error("made up")' 'for (;;);'; do
	synced "${url}" key-one
	echo "exports.evaluate = () => { ${body} };" >"${work}/scripts/tredy-evaluate.cjs"
	started=$(date +%s)
	check "an evaluator that does: ${body}" "$(scripts="${work}/scripts" pre "${url}" key-one Bash t8)" '{}'
	check "(it took less than 5 seconds)" "$(($(date +%s) - started))" '[0-4]'
	check "and Tredy is asked" "$(count "$(requests)" /runtime/check)" 1
done

echo "# This computer is too slow to check new rules (the evaluator still hangs)"
for hours in 23 25; do
	synced "${url}" key-one
	rules 'bundle.rules.pop()' >"${server}/bundle"
	echo 200 >"${server}/bundle-status"
	sed 's/.*"hash":"\([^"]*\)".*/\1/' "${server}/bundle" >"${server}/bundle-etag"
	aged "${hours}"
	due
	scripts="${work}/scripts" pre "${url}" key-one Read t1 >/dev/null
	sleep 1 # The new rules are checked in the background, for up to a second.
	check "Tredy was asked for them (${hours} hours)" "$(count "$(requests)" /policy/bundle)" 1
	if [ "${hours}" = 23 ]; then
		check "the cached rules stay for a day, and the new ones aren't used" "$(cmp "${here}/bundle.json" "${file}" 2>&1)" ""
		date +%s >"${file}.tried"
		check "and still decide" "$(pre "${url}" key-one Bash t1)" "${deny}"
	else
		check "after a day the cached rules are dropped" "$(find "${data}" -name '*.json')" ""
	fi
done

echo "# The longest an action waits (Claude Code ends the hook after 10 seconds)"
echo 'exports.evaluate = () => { if (process.argv[2] !== "--check") for (;;); return { decision: "allow" }; };' \
	>"${work}/scripts/tredy-evaluate.cjs"
for cached in no yes; do
	fresh "${url}" key-one
	[ "${cached}" = no ] || cp "${here}/bundle.json" "${file}"
	echo 1800 >"${server}/bundle-delay"
	echo 4500 >"${server}/check-delay"
	started=$(date +%s)
	check "every step runs out of time (cached rules: ${cached}), and that is said" \
		"$(scripts="${work}/scripts" pre "${url}" key-one Bash t1)" "${unchecked}"
	took=$(($(date +%s) - started))
	check "(${took} seconds, less than 10)" "${took}" '[0-9]'
	sleep 2
	check "Tredy was asked once for the rules, and once for the action" \
		"$(count "$(requests)" /policy/bundle) $(count "$(requests)" /runtime/check)" '1 1'
done

echo "# The key"
key='key-"one\two'
fresh "${url}" "${key}"
mkdir "${work}/spy"
printf '#!/bin/bash\nprintf "%%s\\n" "$*" >>"%s"\nexec "%s" "$@"\n' "${work}/arguments" "$(command -v curl)" >"${work}/spy/curl"
chmod +x "${work}/spy/curl"
hook tredy-pretool.sh "${url}" "${key}" "${work}/spy:${PATH}" PreToolUse Write t9 >/dev/null
requests >/dev/null
hook tredy-posttool.sh "${url}" "${key}" "${work}/spy:${PATH}" PostToolUse Write t9
hook tredy-posttool.sh "${url}" "${key}" "${work}/spy:${PATH}" PostToolUse Read t9
requests >/dev/null
check "curl ran for the rules, the check, both reports and the after-action report" "$(grep -c . "${work}/arguments")" 5
check "the key is never in its arguments" "$(grep -c key- "${work}/arguments")" 0
check "Tredy gets the key as it is" "$(sort -u "${server}/auth")" 'Bearer key-"one\\two'

echo
if [ "${failures}" -gt 0 ]; then
	echo "${failures} failed"
	exit 1
fi
echo "all ${passed} passed"
