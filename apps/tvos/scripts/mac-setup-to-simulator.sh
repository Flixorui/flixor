#!/bin/bash
# Copies your Flixor setup from the Mac app into Flixor in an Apple TV simulator,
# so the simulator can be tested with real data. Nothing leaves this Mac and no
# value is printed.
#
#   scripts/mac-setup-to-simulator.sh [simulator-udid]     (default: the booted Apple TV)
#
# - Stremio addons, their order and the Stremio Playback switch, the AI options
#   (engine, models, feature switches) and the Top 10 Lists options: copied from
#   the Mac app's settings (com.flixor.mac) into the simulator app's settings.
# - MyBluray key, Top 10 Lists keys (FlixPatrol APIs, Streaming Availability) and
#   AI keys (OpenAI, Anthropic): read from the Mac app's Keychain entries (macOS
#   asks you to allow each one) and handed to a Debug build of the app at launch,
#   which saves them in the simulator's Keychain exactly as its Settings would.
#
# Needs a Debug build of FlixorTV installed in that simulator.
set -euo pipefail
UDID="${1:-$(xcrun simctl list devices booted | grep -i 'apple tv' | head -1 | grep -oE '[0-9A-F-]{36}')}"
[ -n "$UDID" ] || { echo "No booted Apple TV simulator found."; exit 1; }
BUNDLE=xyz.flixor.tv
PLIST=$(ls "$HOME/Library/Developer/CoreSimulator/Devices/$UDID/data/Containers/Data/Application"/*/Library/Preferences/$BUNDLE.plist 2>/dev/null | head -1)
[ -n "$PLIST" ] || { echo "Flixor has not been run in simulator $UDID yet."; exit 1; }

xcrun simctl terminate "$UDID" $BUNDLE >/dev/null 2>&1 || true

python3 - "$PLIST" <<'PY'
import plistlib, subprocess, sys
mac = plistlib.loads(subprocess.run(["defaults", "export", "com.flixor.mac", "-"], capture_output=True, check=True).stdout)
path = sys.argv[1]
tv = plistlib.load(open(path, "rb"))
copied = []
keys = ["stremioAddons", "stremioAddonOrder", "stremioRemovedDefaultAddons", "stremioPlaybackEnabled"]
# AI options and Top 10 Lists options; not the Streaming Availability call counters.
keys += [k for k in mac if (k.startswith("ai") and k[2:3].isupper()) or (k.startswith("streamingAvailability.") and ".budget." not in k) or k.startswith("flixPatrol.")]
for key in keys:
    if key in mac:
        tv[key] = mac[key]
        copied.append(key)
plistlib.dump(tv, open(path, "wb"))
print("Settings copied:", ", ".join(copied) if copied else "none found on the Mac")
PY
# The simulator's settings daemon keeps its own copy: restart it so the file is read again.
PID=$(xcrun simctl spawn "$UDID" launchctl list 2>/dev/null | awk '/cfprefsd.xpc.daemon$|com.apple.cfprefsd.xpc.agent$/ {print $1}' | grep -E '^[0-9]+$' | head -1 || true)
[ -n "${PID:-}" ] && kill "$PID" 2>/dev/null || true

# name in the app's environment = Keychain account in the Mac app
SECRETS="MYBLURAY_KEY=myblurayApiKey STREAMING_KEYS=streamingAvailability.apiKeys FLIXPATROL_SOURCES=flixPatrol.sources AI_OPENAI_KEY=aiOpenAIKey AI_ANTHROPIC_KEY=aiAnthropicKey"
ARGS=(); FOUND=""
for pair in $SECRETS; do
  name="${pair%%=*}"; account="${pair#*=}"
  if value=$(security find-generic-password -s com.flixor.mac.secrets -a "$account" -w 2>/dev/null) && [ -n "$value" ]; then
    ARGS+=("SIMCTL_CHILD_FLIXOR_DEBUG_$name=$value"); FOUND="$FOUND $account"
  fi
  unset value
done
if [ ${#ARGS[@]} -gt 0 ]; then
  env "${ARGS[@]}" xcrun simctl launch "$UDID" $BUNDLE >/dev/null
  sleep 6
  xcrun simctl terminate "$UDID" $BUNDLE >/dev/null 2>&1 || true
  echo "Keys saved in the simulator:$FOUND"
else
  echo "No keys were read (none saved on the Mac, or the Keychain requests were declined)."
fi
unset ARGS
xcrun simctl launch "$UDID" $BUNDLE >/dev/null
echo "Done: Flixor relaunched in simulator $UDID."
