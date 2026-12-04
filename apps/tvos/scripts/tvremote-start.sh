#!/bin/bash
# Builds and runs the RemoteServer UI test against a booted Apple TV simulator.
# It keeps running (one hour idle limit) and takes commands from scripts/tvremote.sh.
#   scripts/tvremote-start.sh <simulator-udid> [derived-data-dir]
set -e
HERE="$(cd "$(dirname "$0")" && pwd)"
UDID="$1"
DD="${2:-$HERE/../UITests/.derived}"
DIR="${FLIXOR_REMOTE_DIR:-/tmp/flixor-tvremote}"
mkdir -p "$DIR"
find "$DIR" -type f \( -name '*.cmd' -o -name '*.done' -o -name 'ready' \) -delete
export TEST_RUNNER_FLIXOR_REMOTE_DIR="$DIR"
exec xcodebuild test -project "$HERE/../UITests/FlixorTVUITests.xcodeproj" -scheme FlixorTVUITests \
  -destination "platform=tvOS Simulator,id=$UDID" -derivedDataPath "$DD" \
  -only-testing:FlixorTVUITests/RemoteServer/testServe
