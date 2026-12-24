# Worktrees

Each sidebar row under a repository is a git worktree. Users create worktrees on new branches, pin them, customize their sidebar title and tint, archive them, and delete them, and each change shows in the sidebar and on disk.

## Sub-features

- `wt-new` creates a worktree on a new branch from a base ref, or on an existing local branch with `--reuse-existing-branch`.
- `wt-focus` selects a worktree in the sidebar.
- `wt-pin` pins and unpins a worktree.
- `wt-appearance` sets a sidebar title or tint override.
- `wt-archive` archives and unarchives a worktree.
- `wt-delete` deletes the worktree folder and its local branch. `Delete local branch with worktree` (`deleteBranchOnDeleteWorktree`) is on by default.
- `wt-missing` keeps a worktree's open tabs running after its directory is deleted from disk, refuses new terminals there, and offers `Delete Worktree…`.

## How to get to it (user POV)

- Choose `New Worktree…` (`⌘N`) from the `Worktrees` menu.
- Choose `Archive Worktree…` (`⌘⌫`), `Delete Worktree…` (`⌘⇧⌫`), or `Customize Appearance…` from the menu bar or the sidebar row's context menu.
- Choose `Archived Worktrees` (`⌘⌃A`) to see archived rows.
- Choose `Delete Worktree…` on the `Working directory missing` banner or screen of a worktree whose directory is gone.
- Run `supacode repo worktree-new` or `supacode worktree focus|pin|unpin|appearance|archive|unarchive|delete|status|list`.

## Driving it with supacode-verify

Preconditions:

- Doctor passes. `repo worktree-new --branch` never opens the New Worktree dialog and fetches only with `--fetch`, so creation needs no network. The seed config also sets `promptForWorktreeCreation` and `fetchOriginBeforeWorktreeCreation` to false (the app defaults are true), which only matters for `New Worktree…` and `worktree-new` without `--branch`.
- `R="$($S cli <run> -- repo list | head -1)"` holds the seed repository id, and `M="$($S cli <run> -- worktree list --status main | head -1)"` holds the main worktree id.

- **Create.** Run `NW="$($S cli <run> -- repo worktree-new -r "$R" --branch verify-wt)"`. Stdout is the new worktree id. Running `git -C /tmp/sv-<run>/seed-repo worktree list` shows `/private/tmp/sv-<run>/worktrees/seed-repo/verify-wt <sha> [verify-wt] locked`. The new worktree takes focus, so the AX `window` name becomes `seed-repo · /t/s/w/s/verify-wt`, and `$S ax <run> wt-created` has a `treeitem` named `verify-wt`.
- **Status.** Run `$S cli <run> -- worktree status -w "$NW"`. It prints `status=unpinned`, `archived=false`, and `focused=true`.
- **Focus.** Run `$S cli <run> -- worktree focus -w "$M"`. `worktree list -f` prints `$M`.
- **Pin.** Run `$S cli <run> -- worktree pin -w "$NW"`. `worktree list --status pinned` includes `$NW`, and `worktree status` prints `status=pinned`. With View › `Group Relevant Sidebar Rows` › `Group Pinned Rows` on (the default; the run keeps the user's `sidebarGroupPinnedRows` UserDefault), a pinned row moves to a `Pinned` section (an AX `heading`) at the top of the sidebar. Trust the CLI status either way. Run `$S cli <run> -- worktree unpin -w "$NW"`, and `worktree status` prints `status=unpinned` again.
- **Appearance.** Run `$S cli <run> -- worktree appearance -w "$NW" --title "Verify Row" --color teal`. Running `appearance -w "$NW"` with no flags prints `title=Verify Row`, `color=teal`, and `displayTitle=Verify Row`. Focus `$M` first so the row is not drawn selected, then `$S ax <run> wt-appearance` has a `treeitem` named `Verify Row verify-wt`, and `$S shot <run> wt-appearance` shows the title text in teal.
- **Archive.** Run `$S cli <run> -- worktree pin -w "$NW"` again and confirm `status=pinned`, so unarchive can prove the pin is dropped. Then run `$S cli <run> -- worktree archive -w "$NW"`. No sheet appears. `worktree list --not-archived` no longer includes it, `worktree status` prints `status=archived`, `archived=true`, and `focused=false`, and the sidebar AX tree drops the row. `git worktree list` still lists it, and its folder stays on disk.
- **Unarchive.** Run `$S cli <run> -- worktree unarchive -w "$NW"`. `worktree status` prints `status=unpinned` and `archived=false`, even if the row was pinned before archiving.
- **Delete.** Confirm `git -C "$SEED_REPO" branch --list verify-wt` prints the branch, then run `$S cli <run> -- worktree delete -w "$NW"`. `git -C "$SEED_REPO" worktree list` no longer shows `verify-wt`, its folder is gone, the same `branch --list` prints nothing, and `worktree status -w "$NW"` fails with `Worktree not found: <id>`.
- **Reuse a branch.** Run `git -C "$SEED_REPO" branch verify-reuse`, then `RW="$($S cli <run> -- repo worktree-new -r "$R" --branch verify-reuse --reuse-existing-branch --pin --background)"`. `worktree status -w "$RW"` prints `status=pinned` and `focused=false`, and `git worktree list` shows `verify-reuse` at the branch's existing commit. `worktree delete -w "$RW"` also deletes the branch. Without `--branch`, `--reuse-existing-branch` fails in the CLI with exit `64`. `--branch nope --reuse-existing-branch` fails with exit `1` (`No local branch named 'nope' exists. Choose an existing local branch.`) and a `Local branch not found` alert. `--branch` naming an existing branch without the flag fails with exit `1` (`Choose a different branch name and try again.`) and a `Branch name already exists` alert. Dismiss each alert as described in `SKILL.md` under Alerts.
- **Missing directory: baseline.** Run `MW="$($S cli <run> -- repo worktree-new -r "$R" --branch verify-miss)"`, poll `tab list -w "$MW"` until it prints a UUID, and set `MT` to it. Start a heartbeat with `$S cli <run> -- tab send -w "$MW" -t "$MT" -i "sh -c 'while :; do date +%s >> /tmp/sv-<run>/hb.txt; sleep 1; done'"`, poll until `hb.txt` has lines, and take `$S shot <run> wt-missing-before`.
- **Missing directory: delete.** Run `rm -rf /tmp/sv-<run>/worktrees/seed-repo/verify-miss`, then reload worktrees with `$S cli <run> -- repo open "$SEED_REPO"`. The reload is asynchronous, so poll `$S ax <run> wt-missing` until it has a `button` named `Delete Worktree…` before any other check. Then `worktree list` still has `$MW`, `tab list -w "$MW"` still prints `$MT`, the run's zmx list (see `SKILL.md` under Evidence) still has `supa-<$MT lowercased>`, and `hb.txt` gains new lines. `$S shot <run> wt-missing` shows a `Working directory missing` banner above the tab strip, a warning icon on the sidebar row, and a greyed New Tab button.
- **Missing directory: refusals.** Run `$S cli <run> -- tab new -w "$MW"`. It fails with exit `1` and `verify-miss has no working directory on disk. Restore it or delete the worktree.`, raises a `Working directory missing` alert, and `tab list` still prints only `$MT`. Dismiss the alert as described in `SKILL.md` under Alerts. Then run `$S cli <run> -- pane split -w "$MW" -d h`, which fails and alerts the same way while `pane list` keeps one pane, and dismiss again. `tab rename -w "$MW" -t "$MT" --title miss-tab` still works.
- **Missing directory: close and delete.** Run `$S cli <run> -- tab close -w "$MW" -t "$MT"`. `tab list -w "$MW"` prints nothing, polling the run's zmx list shows `$MT`'s session gone, and `$S shot <run> wt-missing-empty` shows the full `Working directory missing` screen with `Delete Worktree…`. `$S cli <run> -- worktree delete -w "$MW"` removes it from `git -C "$SEED_REPO" worktree list` and deletes branch `verify-miss`.

## Gotchas

- Every worktree command except `appearance` and `tab rename` focuses its target unless you pass `--background`. That includes `pin`, `unpin`, `unarchive`, and `repo worktree-new`, so refocus `$M` before a check that expects it focused.
- Worktree ids are percent-encoded absolute paths with a trailing `%2F`. Copy them from CLI output.
- `--status` takes `main|pinned|unpinned|archived`, comma separated. Bare `--status` is an error, and so is combining `--status` with `--not-archived`. `--with-status` prints `<id><TAB><status>`.
- The option is `--color`, not `--tint`. It takes `red|orange|yellow|green|teal|blue|purple`, `#RRGGBB[AA]`, or `none`. An unknown value fails in the CLI with exit `64`.
- Sidebar `treeitem` names join the title and subtitle. While a second worktree sits unpinned in the same section, the main row reads `main Default`. A row in the `Pinned` section also names its repo in the subtitle, such as `Verify Row seed-repo, verify-wt`.
- `Allow dangerous actions` defaults to `CLI only`, and the seed config keeps that default, so CLI archive and delete run without a confirmation sheet. If the CLI times out, snapshot `--surface sheet` on the run's window and report it.
- `worktree pin` on the main worktree exits `0` and leaves `status=main`. Archiving the main worktree fails with exit `1` (`Archiving the main worktree is not allowed.`) and leaves an alert in the main window. Dismiss it as described in `SKILL.md` under Alerts.
- Git reports paths under `/private/tmp`, the resolved form of `/tmp`. Match on the suffix.
- `worktree status` does not report a missing directory. It still prints `status=unpinned`. Check the screenshot and the `Delete Worktree…` button instead. The banner text is not in the AX tree.
- Supacode locks the worktrees it creates (`locked` in `git worktree list`). Plain `git worktree remove` refuses them. Delete through the app.
