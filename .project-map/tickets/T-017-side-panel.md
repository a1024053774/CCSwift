---
id: T-017
title: Side panel in CCSwift, account switching from it, and state that survives a switch
type: build
status: open
blocked_by: []
claimed_by: claude-2026-12-07
supersedes:
---

## What to build

User request, 2026-12-07: bring the Session Tree panel (claude-session-tree) into CCSwift, switch
accounts from it through CCSwift's interface, and carry "needs you" across accounts. Right side only;
do not cover Claude's window; mark finished sessions as handled without archiving; usage that updates.

## Acceptance

- [ ] A switch syncs after Claude quits and before the other account loads (core tests)
- [ ] What needs the person and what was handled survives a restart of Claude (sidebar tests)
- [ ] At full width, the real panel and Claude's window do not overlap
- [ ] A Desktop session's reading reaches its account; a terminal's does not
- [ ] Settings toggle opens and closes the bundled panel
- [ ] Real account switch from the panel (user-run; Claude quits)
