# Changelog

## 0.1.0

First release.

- Menu bar app plus a full window that shows what is heating your Mac, holding its ports and keeping it awake, with a button to end each culprit.
- Sections for Chrome (per tab, with a companion extension), VS Code, Claude, Ports, Sleep, Runs and everything else.
- Sleep: every power assertion, with `caffeinate` traced back to the Claude Code session that started it.
- `term` command that shows a command's output in your terminal and in Terminator at the same time.
- Optional Claude Code integration: runs Claude's commands through `term` and keeps the Mac awake per session, with an idle limit so an interrupted turn cannot hold it awake forever.
- Notifications for lingering `caffeinate` and sustained heat, all switchable.
- Setup screen for the optional steps. Everything stays on your Mac.
- Unsigned (ad-hoc) universal build for Apple silicon and Intel, macOS 15 or later.
