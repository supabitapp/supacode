# Session restore

A worktree's panes, tabs, and terminal sessions survive quitting Supacode. On the next launch the layout comes back and each tab reattaches to the zmx session it had, with the same shell, environment, and grid.

## Sub-features

- `restore-layout` brings back the same panes and tabs, with their ids.
- `restore-sessions` reattaches each tab to its zmx session, so the shell and its environment are the ones from before the quit.
- `restore-grid` gives each restored terminal the grid it had.

## How to get to it (user POV)

- Quit Supacode with `Terminate sessions on quit` off, which is the default, then open it again.

## Driving it with supacode-verify

Run `$S journey terminal-restore` with no run open. The steps live in `journeys/terminal-restore.sh`:

- **Arrange.** Splits the seed worktree right and gives the left pane 30% of the width, so the two grids differ.
- **Mark.** Exports `SV_MARK` in each shell and writes each `stty size` to a file that lands in `EVIDENCE/grid-<side>-before.txt`. The two grids must differ, and `$S sessions <run>` must list two sessions.
- **Relaunch.** Runs `$S relaunch <run>`, then focuses the worktree.
- **Check.** `pane list`, `tab list`, and `$S sessions <run>` print what they printed before the relaunch. Each tab still expands `$SV_MARK` to its own side, and its `stty size` matches the recorded grid.
- **Proof.** Keep `restore-before.png`, `restore-after.png`, the `grid-*.txt` and `mark-*.txt` files, and `cli.log`.

Run `$S journey session-isolation` to check that two tabs opened in one launch have distinct macOS resource coalitions. The journey verifies both shells are isolated from the app and closing one tab leaves the other shell running with the same PID.

## Gotchas

- `relaunch` quits with an AppleScript `quit` event, which skips the `Quit Supacode` menu item. The quit confirmation and `Terminate sessions on quit` do not apply on that path: with the setting on, both sessions still survived a relaunch. The menu item needs physical input and has not been driven.
- A terminal does not repaint while its window is covered by other windows. A screenshot taken after a `pane resize` on a covered window shows empty panes, even though both shells ran their commands. The panes paint once the window is visible. Assert on files, not on terminal text in a screenshot.
