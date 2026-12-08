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
- [x] The window has a Side panel tab; the menu bar shows and folds the panel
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

Side panel tab and menu bar items, run on the installed app (window frames read from the window server):
another app in front with **Hide with Claude** off leaves the panel at the normal level right above
Claude's window; folding narrows Claude to 1874; **Make room** off gives it 1920 back; turning the
panel off quits it. The same from the menu bar. The usage switch uninstalled and reinstalled the mod
in the real Claude Code settings. Adding it from the public repository with the Claude Code that
Desktop ships was run in a temporary config folder. `side_panel.rs` has three tests.

No switch has been run with the new build: Claude's log shows no restart since 22:45 on 2026-12-07,
before it was installed. The user asked to publish; the release notes say it is unchecked.

Real switch with the reset-time build (2026-12-08, run by the user): `state.json` `lastSync` reason `switch` at
01:14:01, Claude's `Initialization succeeded` for the next account at 01:14:04, so the sync ran before it
loaded. Within a minute the mod wrote that account's first reading with both reset times; the window's
Desktop rows showed it ("01:40 重置", "12/08 07:00 重置") and the panel's rings followed it (9, then 10).
Desktop rows now take the newer of the session reading and the CLI one (`the_newer_reading_is_shown_with_its_reset_times`);
mutants of the age rule, the reset fallback, the reset-since rule, the five-hour reset, the kept reset times and
the mod's seconds each fail a test.
