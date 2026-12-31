# Tredy for Claude Code

Tredy checks every Claude Code action against your organization's rules, before it runs.

- **Allowed:** the action runs, and Tredy logs it.
- **Blocked:** Claude Code stops the action and shows the rule and the reason.
- **Held:** Claude Code asks before it runs, and Tredy records whether it ran.

Every decision shows in Tredy under Incidents, with who ran it and in which repo.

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

## What it sends to Tredy

**Before an action:** the tool name and its input (the command, or the file path and the new text), the working folder, the session id, and:

- your operating-system user name and the computer's name
- the git repository name, its remote URL (without any user name or token), and the branch
- the Claude model in use, read from the session's local transcript

**After an action:** the tool name, its input without file contents, the working folder and the session id. It never sends the tool's output.

Your API key is kept in Claude Code's credential store, not in a settings file.

## If Tredy can't be reached

Your work is never stopped by Tredy being unavailable. If the key or the address is missing, or Tredy doesn't answer within 3 seconds, the action goes ahead without a check.

## Requirements

`bash` and `curl`. `jq` or `python3` is needed for the after-action report; without either, that report is skipped.

## Already installed by hand?

If you set up Tredy with `~/.claude/tredy.env` and the hooks in `~/.claude/settings.json`, remove those hooks after installing the plugin, so each action isn't checked twice.

## For maintainers

`scripts/tredy-evaluate.cjs` is built from the Tredy server's rule evaluator, so that both decide alike. Don't edit it. To rebuild it, in a checkout of the server at the commit you want:

```
bun build src/services/policy/evaluate.ts --target=browser --format=cjs
```

Put the output under the file's header, and change the commit and the bun version there. Then read the file before you commit it: this repository is public, and it must hold the evaluator's logic and nothing else.
