# Glossary

- **Desktop account**: a Claude Desktop sign-in, saved by CC Same under `<state>/logins/`. Switching it restarts Claude Desktop.
- **CLI account**: a Claude Code (terminal `claude`) sign-in, kept in claude-swap's store (`~/.claude-swap-backup/sequence.json` plus its Keychain items). Switching first saves the outgoing credential into its slot, then changes the active `Claude Code-credentials` Keychain item and `oauthAccount` in `~/.claude.json`; Desktop is untouched.
- **Active**: the account currently in use by Desktop or by the CLI, decided separately for each. The CLI list matches `.claude.json`'s email and organization to a stored slot, as `cswap list` does; `activeAccountNumber` can be stale.
- **Usage**: 5-hour and weekly plan percentages for an account, with when they were read.
- **Session reading**: the usage, with reset times, that comes with each answer in a Desktop session, written to `live-usage.json` by the mod in `mods/ccswift-usage`. It belongs to the account Desktop had loaded when it was taken and is kept in that account's `usage` in `accounts.json`.
- **Side panel**: the app in `sidebar/`, shipped in `CCSwift.app/Contents/Helpers`, at the right of Claude's window. `sidePanel` in the app config turns it on, `sidePanelHides` and `sidePanelMakesRoom` set how it behaves; `sidebar.json` in the state folder holds its width and whether it is folded, written by both the panel and the app. It quits with CCSwift. It reads session records and calls `cc-same` for accounts and switching.
- **Enchanting**: the sessions in hand, picked one by one and shown at the top of the side panel on the colour of their group. `focus` in the panel's layout file lists their ids in order; a session there stays filed in its group.
- **Needs you**: a session whose last turn ended on a question that still stands (asking) or ended unseen (unread). What was seen and what was marked **handled** is kept in `sidebar-seen.json` and belongs to no account.
- **Inline usage**: 5-hour and weekly readings in each Desktop or CLI account row. Desktop rows show the newest of the session reading, the CLI reading for the same email and Desktop’s local history. Reset times come with the first two, else from the last ones saved for the email (`cli-resets.json`), and show only while still ahead.

- **Carried preferences**: at a Desktop switch, an allowlist of per-account entries in Claude's `claude_desktop_config.json` is copied from the account left to the target before any sign-in moves (`desktop_prefs`). A missing source entry never deletes the target's; permission modes and bypass gates are never copied.
- **Keep browser sign-ins**: `keepBrowserSignIns` in the app config. When on, each switch sets Claude's `launchPreviewStorage` to `shared`, whose jar under `Partitions/` is not keyed by account and never moved by a switch.

- **CLI capture**: save the terminal’s current login into the claude-swap store. Add returns an existing slot without rewriting it; Update login replaces only a slot with the same email and organization. Both use the switch locks and roll back failed writes.
- **CLI status**: Valid after a successful usage fetch; RenewsOnSwitch when stored access has expired and a refresh token exists; Expired after a non-expired credential receives HTTP 401/403; Unknown before reading or after a network/429 failure. CCSwift does not refresh tokens.

- **Tutorial completion**: `tutorialDone` in the existing app config is false until the first tutorial is finished or skipped. Replay starts the five steps without clearing that flag.
