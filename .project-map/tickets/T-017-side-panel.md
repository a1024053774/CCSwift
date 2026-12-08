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

- [x] A switch syncs after Claude quits and before the other account loads (core tests)
- [x] What needs the person and what was handled survives a restart of Claude (sidebar tests)
- [x] At full width, the real panel and Claude's window do not overlap
- [x] A Desktop session's reading reaches its account; a terminal's does not
- [x] Settings toggle opens and closes the bundled panel
- [ ] Real account switch from the panel (user-run; Claude quits)

## Resolution

Progress 2026-12-08 (not closed: the last box needs a user-run switch).

- Sync in a switch: `crates/core/tests/sync.rs`, red before the change ("answered in A, still asking in B").
- Sidebar: 15 tests; mutants of the in-view rule, the empty read, handled, undo and the window fit each
  fail one. Run on the real panel: **Clear all**, one ✓ and Undo, 5 asking sessions to 0 and back.
- Real window, 1920 wide: Claude 0–1534, panel 1540–1920; folded, Claude 0–1874, panel 1880–1920. Quitting
  the panel after 0.1 to 2 s, or CCSwift, gives Claude its 1920 back.
- Usage: the mod in a real `claude -p` run wrote the reading for a Desktop entry point and nothing for a
  terminal one. With a copy of the real state folder, a reading went to the signed-in account alone.
- The Settings toggle was clicked in the installed app: off quits the panel, on opens it.
- Against Claude's own list, 36 of 40 sessions agreed: two unread ones from before the panel's first look
  count as seen, and two questions Claude counts as acknowledged still show (its record of that is kept per
  account, outside the session files). ✓ clears them.

Independent review of b382e25 (fresh context, another model): INCOMPLETE, because no real switch has been
run. It found no wrong result in goals 1-4. Two findings were fixed with one test: the reading taken
last before a switch was lost, and nothing covered the moment between the swap and the next account
loading (`a_switch_files_the_last_reading_under_the_account_it_leaves`; red before the fix, red without
the account match). Two were left: a partly failed sync is already logged and shown in the window, and
a sync that fails outright refuses the switch with nothing changed, on purpose.

A 5-hour reading older than half an hour now shows as "–" on the ring instead of a number.
