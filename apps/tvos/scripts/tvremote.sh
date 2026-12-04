#!/bin/bash
# Sends commands to the running RemoteServer UI test (see UITests/Sources/RemoteServer.swift).
#   scripts/tvremote.sh "press down 2" "wait 1" "shot home"
# Start the server first with scripts/tvremote-start.sh.
DIR="${FLIXOR_REMOTE_DIR:-/tmp/flixor-tvremote}"
mkdir -p "$DIR/in" "$DIR/out" "$DIR/shots"
for cmd in "$@"; do
  n=$(( $(find "$DIR/in" -name '*.cmd' | wc -l) + 1 ))
  printf '%s\n' "$cmd" > "$DIR/in/$n.tmp" && mv "$DIR/in/$n.tmp" "$DIR/in/$n.cmd"
  i=0
  while [ ! -f "$DIR/out/$n.done" ] && [ $i -lt 900 ]; do sleep 0.1; i=$((i+1)); done
  echo "$cmd -> $(cat "$DIR/out/$n.done" 2>/dev/null || echo timeout)"
done
