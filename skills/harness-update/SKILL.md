---
name: harness-update
description: Update the Claude Code harness in this project to the version of the installed plugin (the latest release from its maintainer). Keeps the project's config, CLAUDE.md and its own settings.
disable-model-invocation: true
---

# Update the harness in this project

This brings the project's harness (hooks, scripts, reviewer agents, commands) up to the version of the
installed plugin, which is the maintainer's latest release. It never changes what that release contains,
and it keeps everything that belongs to the project: `config.json` values, `CLAUDE.md`, and the
project's own settings and hooks. Only a person starts this command.

1. Check that the harness is installed here: `test -f .claude/harness/config.json`. If it is not, tell the
   user to run `/harness-kit:harness-setup` instead, and stop.
2. Compare versions:

   ```bash
   jq -r '.version' .claude/harness/kit.json 2>/dev/null || head -1 .claude/harness/kit-version 2>/dev/null
   jq -r '.version' "${CLAUDE_PLUGIN_ROOT}/.claude-plugin/plugin.json"
   ```

   If the project already has the plugin's version, say it is up to date and stop. If the project is
   newer than the plugin, tell the user to update the plugin first
   (`claude plugin update harness-kit@harness-kit`, then a new session), and stop.
3. Update:

   ```bash
   bash "${CLAUDE_PLUGIN_ROOT}/install.sh" "$(git rev-parse --show-toplevel)" --update
   ```

4. Read the output. The doctor runs at the end and must show no `✗` lines and `0 failed`. If a self-test
   fails, show the failing lines and the related part of `.claude/harness/config.json`, and explain. Do not
   edit harness files to make tests pass.
5. Report: the version change (old → new), the files updated (the `updated` lines), and the doctor result.
   Then tell the user to review the changes with `git diff`, commit them, and start a new Claude Code
   session so the new hooks load. You never commit.
