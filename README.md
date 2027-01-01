# Tredy for Claude Code

Tredy checks every Claude Code action against your organization's rules, before it runs.

- **Allowed:** the action runs, and Tredy logs it.
- **Blocked:** Claude Code stops the action and shows the rule and the reason.
- **Held:** Claude Code asks before it runs, and Tredy records whether it ran.

Tredy lists its decisions under Incidents, with who ran it and in which repo. When only your computer stopped an action or asked about it (see below), and Tredy's own check would have let it through, Tredy gets a report but doesn't list it there yet.

## Install

1. Install the **Tredy** plugin in Claude Code.
2. Paste your Tredy API key when asked. You create it in Tredy: **Connectors > Claude Code > Create key**.
3. Leave the API address as `https://api.tredy.ai`, unless your organization runs its own Tredy.

To try it before the directory listing, add this repository as a marketplace:

```
/plugin marketplace add tredy-ai/claude-plugin
/plugin install tredy@tredy
```

## What it checks

Shell commands, file writes, file edits and file reads (`Bash`, `Write`, `Edit`, `Read`). Other tools are not checked.

Each action is checked twice, and the stricter answer counts:

1. **On your computer**, with a copy of your organization's rules. A block stops the action at once, without waiting for Tredy.
2. **By Tredy**. After a block on your computer this happens in the background, so that Tredy has the action on record, and the answer changes nothing.

The copy is fetched with your first action and kept in the plugin's data folder, readable only by you. When you run an action and the last request is over a minute old, the plugin asks for changes in the background. So after a rule changes, it can take a minute, and then one more action, before your computer uses it. While Tredy can't be reached or can't answer, it takes longer:

| Tredy's answer | What happens to the copy |
| --- | --- |
| No answer | It stays in use, however old it is. |
| An error, such as Tredy not being able to put the rules together, or a refused key. Also when something else answers, such as a proxy's sign-in page, or the rules arrive damaged, or your computer is too slow to check new rules | It stays in use until a day after Tredy last confirmed it, and is then deleted. |
| Rules this version of the plugin can't read, or no such service | It is deleted at once. Update the plugin if this lasts. |

A copy that was changed or damaged on your computer isn't used, and is replaced with the next request.

Without a copy, only Tredy checks.

The check on your computer knows less than Tredy does:

- **It can match** a rule for a tool (`Bash`, `Write`, `Edit`, `Read`), or for every action, that applies to coding agents or AI services and to your whole organization.
- **It can't match yet** a rule that depends on what a command does, on which file is touched, on the kind of data, or on your department. Only Tredy checks those.
- **It leaves to Tredy** a rule with an exception for a kind of data or for a department, because it can't tell whether the exception applies. An exception that can't apply, such as one that has expired or is for another tool, doesn't count.
- **It doesn't know about** extra conditions on a rule. It applies such a rule without them, as Tredy does today, so the rule can stop more than it says.
- When one of your rules allows an action and another blocks it, the block counts.

## What it sends to Tredy

**Before an action:** the tool name, the command or the file path, the working folder, the session id and the action's id, and:

- your operating-system user name and the computer's name
- the git repository name, its remote URL (without any user name or token), and the branch
- the version of the hook
- when the action has other input, such as the text of a file: a fingerprint of it, made with your API key. The text itself is never sent.

**After an action:** the tool name, its input without file contents, the working folder, the session id and the action's id. It never sends the tool's output.

**When your computer decided:** the action's id, what happened (stopped, held, done or failed), which version of the rules was used, and the version of the hook. After a block, it follows the check above, once Tredy has answered that. An action your computer held and that then ran sends this in place of the after-action report.

**To get the rules:** your API key, and which version of the rules it already has.

Your API key is kept in Claude Code's credential store, not in a settings file.

## If Tredy can't be reached

Your computer keeps deciding with its copy of the rules: a block still stops the action, a hold still asks you, and anything else goes ahead. When a shell command, a file write or a file edit goes ahead this way, Claude Code says that the action wasn't checked: Tredy's built-in protections look at the command or the file's path, and only Tredy can do that. A file read goes ahead without a message, unless a rule that only Tredy can check might have stopped it. A session that Tredy had paused isn't held meanwhile: the copy of the rules doesn't record the pause, so commands, file writes, edits and reads in it are decided in the same way, with the same messages. What your computer decided meanwhile isn't sent later.

Without a copy of the rules, or without `node`, the action goes ahead without a check, and Claude Code says so. Tredy counts as unavailable when it doesn't answer within 3 seconds. If the key or the address is missing, nothing is checked.

## Requirements

`bash` and `curl`.

- `node` (16 or newer) is needed for the check on your computer. Without it, or when the check takes longer than 3 seconds, only Tredy checks. The first action, which also fetches the rules, has less time.
- `jq` or `python3` is needed for the check by Tredy and for the after-action report. Without either, those are skipped, a block on your computer isn't reported, and Claude Code says when an action wasn't checked.

## Already installed by hand?

If you set up Tredy with `~/.claude/tredy.env` and the hooks in `~/.claude/settings.json`, remove those hooks after installing the plugin, so each action isn't checked twice.

## For maintainers

`tests/run.sh` runs the hook scripts against made-up rules. It needs `node`, and `jq` or `python3`, and talks only to local ports.

`scripts/tredy-evaluate.cjs` is built from the Tredy server's rule evaluator, so that both decide alike. Don't edit it. To rebuild it, in a checkout of the server at the commit you want:

```
bun build src/services/policy/evaluate.ts --target=browser --format=cjs
```

Put the output under the file's header, and change the commit and the bun version there. Then read the file before you commit it: this repository is public, and it must hold the evaluator's logic and nothing else. Run `tests/run.sh`.

When a script changes, raise `TREDY_HOOK_VERSION` in both hook scripts, and `version` in `.claude-plugin/plugin.json`, or installed plugins don't update.
