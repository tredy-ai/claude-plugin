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

Your work is never stopped by Tredy being unavailable. If the key or the address is missing, or Tredy doesn't answer within 3 seconds, the action goes ahead without a check. The report after an action runs in the background, so you never wait for it.

## What it never does

It only passes on Tredy's block, or Tredy's request that you confirm. Any other answer leaves Claude Code's own permission rules in charge.

The plugin reads your key and address only from its install settings, never from files on your computer.

## Requirements

Node.js 18 or later, found as `node` on your PATH. Without it, Claude Code warns that the Tredy plugin didn't check the action, and the action goes ahead.

Behind a proxy, Tredy uses your `HTTPS_PROXY` and `NO_PROXY` settings with Node.js 22.21 or 24.5 and later. With an older Node.js, Claude Code shows that Tredy didn't check the action. If your network inspects TLS, Tredy also trusts your computer's own certificates (Node.js 22.15 or later), or the file in `NODE_EXTRA_CA_CERTS`.

## Already installed by hand?

If you set up Tredy's hooks by hand in your Claude Code settings, remove them after installing the plugin, so each action isn't checked twice.
