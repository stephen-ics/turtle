---
description: Switch this session to another Claude account, keeping the conversation
argument-hint: "[account]"
---
The user ran /switch to move this session to another Claude account. That is done by a hook, which stops this message before it reaches you. You are reading it, so the hook is not set up. Tell the user in one line that the `claude-as --switch-hook` hook from turtle/claude/hooks.json is missing from their Claude Code settings, and do nothing else.
