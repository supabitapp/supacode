step "Open two sessions in the same Supacode launch"
W="$(cli worktree list | head -1 | cut -f1)"
cli worktree focus -w "$W"
FIRST="$(cli tab list -w "$W" | head -1)"
SECOND="$(cli tab new -w "$W")"
for tab in "$FIRST" "$SECOND"; do
  cli tab send -w "$W" -t "$tab" -i "/bin/sh -c 'echo \$PPID' > $STATE/$tab.pid"
  collect "$tab.pid"
done
shot isolation-before

step "Check that Supacode and the two shells have separate resource coalitions"
FIRST_PID="$(cat "$STATE/$FIRST.pid")"
SECOND_PID="$(cat "$STATE/$SECOND.pid")"
APP_PID="$("$S" env "$RUN" | sed -n 's/^PID=//p')"
/usr/bin/python3 - "$APP_PID" "$FIRST_PID" "$SECOND_PID" <<'PY' | tee "$EVIDENCE/coalitions.txt"
import ctypes
import sys

PROC_PIDCOALITIONINFO = 20
proc_pidinfo = ctypes.CDLL("/usr/lib/libproc.dylib").proc_pidinfo
coalitions = set()
for pid in map(int, sys.argv[1:]):
    info = (ctypes.c_uint64 * 16)()
    if proc_pidinfo(pid, PROC_PIDCOALITIONINFO, 0, info, ctypes.sizeof(info)) < 8 or not info[0]:
        sys.exit(f"Cannot read resource coalition for {pid}")
    print(f"PID {pid} has resource coalition {info[0]}")
    coalitions.add(info[0])
if len(coalitions) != 3:
    sys.exit("Expected three distinct resource coalitions")
PY

step "Close the first tab and check that the same shell still answers in the second"
cli tab close -w "$W" -t "$FIRST"
cli tab send -w "$W" -t "$SECOND" -i "/bin/sh -c 'echo \$PPID' > $STATE/survivor.pid"
collect survivor.pid
expect_eq "the same shell still responds" "$(cat "$STATE/survivor.pid")" "$SECOND_PID"
shot isolation-after
expect_eq "only the second session remains" "$("$S" sessions "$RUN")" "supa-$(echo "$SECOND" | tr '[:upper:]' '[:lower:]')"
