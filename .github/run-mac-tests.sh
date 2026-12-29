#!/bin/bash
# Runs the given command. Apple's speech code sometimes locks up on GitHub's Macs, so a run
# that prints nothing for 3 minutes is stopped and started again. A failed test is never retried.
quiet=${STALL_SECONDS:-180}
out=$(mktemp)

stop_tree() {
  local child
  for child in $(pgrep -P "$1"); do stop_tree "$child"; done
  kill -9 "$1" 2>/dev/null
}

for try in 1 2 3; do
  : > "$out"
  # `script` gives the command a terminal, which makes its output arrive line by line.
  # -t 0 writes the file at once instead of every 30 seconds.
  script -q -t 0 "$out" "$@" < /dev/null &
  pid=$!
  size=0; since=$SECONDS
  while kill -0 "$pid" 2>/dev/null && [ $((SECONDS - since)) -lt "$quiet" ]; do
    sleep 1
    now=$(stat -f %z "$out")
    [ "$now" = "$size" ] || { size=$now; since=$SECONDS; }
  done
  if ! kill -0 "$pid" 2>/dev/null; then wait "$pid"; exit $?; fi
  stop_tree "$pid"; wait "$pid" 2>/dev/null
  if grep -aqE 'recorded an issue|failed after' "$out"; then
    echo "::error::The tests locked up after a test had already failed."; exit 1
  fi
  echo "::warning::Try $try printed nothing for $quiet seconds, so it was stopped."
done
echo "::error::The tests locked up three times."; exit 1
