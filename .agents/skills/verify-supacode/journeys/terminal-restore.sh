step "Split the seed worktree and give each pane an uneven share"
W="$(cli worktree list | head -1 | cut -f1)"
cli worktree focus -w "$W"
LEFT="$(cli tab list -w "$W" | head -1)"
RIGHT="$(cli pane split -w "$W" -d h)"
cli pane resize -w "$W" -p "$LEFT" -d right --ratio 0.3

step "Mark each shell and record its grid"
cli tab send -w "$W" -t "$LEFT" -i "export SV_MARK=left; stty size > $STATE/grid-left-before.txt"
cli tab send -w "$W" -t "$RIGHT" -i "export SV_MARK=right; stty size > $STATE/grid-right-before.txt"
collect grid-left-before.txt
collect grid-right-before.txt
expect_ne "the two panes start with different grids" \
  "$(cat "$EVIDENCE/grid-left-before.txt")" "$(cat "$EVIDENCE/grid-right-before.txt")"
PANES="$(cli pane list -w "$W" | sort)"
TABS="$(cli tab list -w "$W" | sort)"
SESSIONS="$("$S" sessions "$RUN")"
expect_eq "each tab has its own zmx session" "$(printf '%s\n' "$SESSIONS" | grep -c supa-)" 2
shot restore-before

step "Quit and start the app again"
"$S" relaunch "$RUN"
cli worktree focus -w "$W"

step "The layout and both sessions are the ones from before"
expect_eq "panes survive the relaunch" "$(cli pane list -w "$W" | sort)" "$PANES"
expect_eq "tabs survive the relaunch" "$(cli tab list -w "$W" | sort)" "$TABS"
expect_eq "zmx sessions survive the relaunch" "$("$S" sessions "$RUN")" "$SESSIONS"

step "Each restored tab is attached to the shell it had before"
cli tab send -w "$W" -t "$LEFT" -i "echo \$SV_MARK > $STATE/mark-left.txt; stty size > $STATE/grid-left-after.txt"
cli tab send -w "$W" -t "$RIGHT" -i "echo \$SV_MARK > $STATE/mark-right.txt; stty size > $STATE/grid-right-after.txt"
collect grid-left-after.txt
collect grid-right-after.txt
collect mark-left.txt
collect mark-right.txt
expect_eq "left tab kept its shell" "$(cat "$EVIDENCE/mark-left.txt")" left
expect_eq "right tab kept its shell" "$(cat "$EVIDENCE/mark-right.txt")" right
expect_eq "left tab kept its grid" "$(cat "$EVIDENCE/grid-left-after.txt")" "$(cat "$EVIDENCE/grid-left-before.txt")"
expect_eq "right tab kept its grid" "$(cat "$EVIDENCE/grid-right-after.txt")" "$(cat "$EVIDENCE/grid-right-before.txt")"
shot restore-after
