cli() { "$S" cli "$RUN" -- "$@"; }

shot() {
  sleep 1
  "$S" shot "$RUN" "$1" >/dev/null
}

step() { printf '==> %s\n' "$*"; }

expect_eq() {
  if [ "$2" = "$3" ]; then
    printf 'ok    %s\n' "$1"
  else
    printf 'FAIL  %s\n  expected: %s\n  actual:   %s\n' "$1" "$3" "$2" >&2
    exit 1
  fi
}

expect_ne() {
  if [ "$2" != "$3" ]; then
    printf 'ok    %s\n' "$1"
  else
    printf 'FAIL  %s\n  both are: %s\n' "$1" "$2" >&2
    exit 1
  fi
}

collect() {
  local i
  for i in $(seq 1 80); do
    if [ -s "$STATE/$1" ]; then
      cp "$STATE/$1" "$EVIDENCE/$1"
      return 0
    fi
    sleep 0.25
  done
  printf 'FAIL  %s never appeared\n' "$STATE/$1" >&2
  exit 1
}
