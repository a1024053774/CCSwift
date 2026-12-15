---
id: T-018
title: Enchanting, the sessions in hand, and new sessions from the side panel
type: build
status: closed
blocked_by: []
claimed_by: claude-2026-12-14
supersedes:
---

## What to build

User request, 2026-12-14: start a new session from the panel, and add a section called Enchanting that
holds single sessions (not project folders) the user is working on, coloured by the group each belongs
to and kept in step with it.

Assumed: the user picks the sessions; a session stays in its group too, and is not listed a second time
under "Needs you" while it is in Enchanting.

## Acceptance

- [x] A session goes in by drag, button or menu, can be reordered and taken out, and stays in its group
- [x] Colour and name follow when the session is moved or the group recoloured; the name leads to it there
- [x] A new session is filed where it was started, once, also from a worktree
- [x] The installed panel opens a draft in Claude in the chosen folder

## Resolution

In `sidebar/`: `focus` in the layout file, `ClaudeLink` for the link, the rest in `Web/index.html`.

- The page in a browser with made-up sessions, driven by real clicks, drags and menu picks: 21 checks over the
  first three boxes passed (pin, order, remove, archived id, regroup, recolour, jump, one filing per request,
  worktree, chosen folder, other group's project, folded strip). Not kept as an automated test: the repository
  has no runner for the page.
- `swift test`: 16 pass, one new: a folder with spaces, `+`, `&`, `#`, `%` and Chinese survives a form decode.
- Installed build, 2026-12-14: **New session → ClaudeMods** in the panel opened Claude's draft with that
  folder chosen. No message was sent, so filing a session that really started was seen only in the page.
