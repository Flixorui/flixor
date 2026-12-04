#!/bin/bash
# Sends your Flixor setup from the Mac app to Flixor on an Apple TV, through the
# TV's own Phone Setup form (Settings > Phone Setup), as if you had pasted each
# value on your phone. Nothing is printed except what the TV says it saved.
#
#   scripts/mac-setup-to-tv.sh '<the link in the TV's QR code>' [--skip-addons 'Name One,Name Two']
#
# --skip-addons leaves out addons the TV already has (sending a stream addon
# twice installs it twice).
#
# The link looks like http://192.168.1.20:62306/?code=…  The code is only in the
# QR code (the address the TV prints has no code): scan it with your phone, copy
# the link, and paste it here (with Universal Clipboard: "$(pbpaste)").
# Keep the Phone Setup screen open on the TV while this runs.
#
# What is sent, when the Mac has it:
# - Live TV account and guide server, MyBluray key, Top 10 Lists keys (FlixPatrol
#   APIs, Streaming Availability), AI keys: read from the Mac app's Keychain
#   entries (macOS asks you to allow each one).
# - Stremio addons, in your order: read from the Mac app's settings.
# Values travel over your local network to the TV, as they do from a phone.
set -euo pipefail
[ $# -ge 1 ] || { echo "usage: $0 '<link from the TV QR code>' [--skip-addons 'Name One,Name Two']"; exit 1; }

python3 - "$@" <<'PY'
import json, plistlib, re, subprocess, sys, time, urllib.parse, urllib.request

link = sys.argv[1].strip()
skipped = set()
if "--skip-addons" in sys.argv[2:]:
    index = sys.argv.index("--skip-addons")
    skipped = {name.strip().lower() for name in (sys.argv[index + 1] if len(sys.argv) > index + 1 else "").split(",") if name.strip()}
parsed = urllib.parse.urlparse(link if "://" in link else "http://" + link)
code = urllib.parse.parse_qs(parsed.query).get("code", [""])[0]
if not parsed.netloc or not code:
    sys.exit("That link has no code. Scan the QR code on the TV and use the full link (…/?code=…).")
base = f"{parsed.scheme}://{parsed.netloc}"


def secret(account):
    """A Keychain entry of the Mac app, or None."""
    out = subprocess.run(["security", "find-generic-password", "-s", "com.flixor.mac.secrets", "-a", account, "-w"],
                         capture_output=True, text=True)
    value = out.stdout.strip()
    return value or None


def decoded(account):
    """A JSON Keychain entry (security prints non-ASCII values as hex)."""
    value = secret(account)
    if not value:
        return None
    for candidate in (value, ):
        try:
            return json.loads(candidate)
        except ValueError:
            pass
    try:
        return json.loads(bytes.fromhex(value).decode("utf-8"))
    except ValueError:
        return None


def send(fields, what):
    fields = {k: v for k, v in fields.items() if v}
    if not fields:
        return
    data = urllib.parse.urlencode({"code": code, **fields}).encode()
    page = None
    for attempt in range(4):
        try:
            page = urllib.request.urlopen(urllib.request.Request(base + "/save", data=data), timeout=45).read().decode()
            break
        except Exception as error:
            # The first connection to a device on your network can be refused until
            # macOS's "find devices on local networks" question is answered: try again.
            reason = getattr(error, "reason", error)
            why = re.sub(r"https?://\S+", "the TV", str(reason))
            if attempt == 3:
                print(f"{what}: could not reach the TV ({why}). Is Phone Setup still open, and is this app allowed on the local network?")
                return
            time.sleep(4)
    said = [re.sub(r"<[^>]+>", "", item) for item in re.findall(r"<li>(.*?)</li>", page, re.S)]
    print(f"{what}: " + ("; ".join(said) if said else "nothing saved"))


# Single values: one request.
first = {}
account = decoded("liveTV.account") or {}
first.update(liveServer=account.get("serverURL"), liveUsername=account.get("username"), livePassword=account.get("password"))
guide = decoded("liveTV.guideServer") or {}
first.update(liveGuideUrl=guide.get("url"), liveGuidePassword=guide.get("password"))
first.update(myblurayKey=secret("myblurayApiKey"), aiOpenAIKey=secret("aiOpenAIKey"), aiAnthropicKey=secret("aiAnthropicKey"))
send(first, "Live TV, MyBluray and AI")

# Lists: one request per entry.
for source in decoded("flixPatrol.sources") or []:
    send({"flixPatrolURL": source.get("url"), "flixPatrolKey": source.get("key")}, "FlixPatrol API")
for key in decoded("streamingAvailability.apiKeys") or []:
    send({"streamingAvailabilityKey": key}, "Streaming Availability key")

mac = plistlib.loads(subprocess.run(["defaults", "export", "com.flixor.mac", "-"], capture_output=True, check=True).stdout)
addons = json.loads(mac["stremioAddons"]) if "stremioAddons" in mac else []
order = json.loads(mac["stremioAddonOrder"]) if "stremioAddonOrder" in mac else []
rank = {identifier: index for index, identifier in enumerate(order)}
addons.sort(key=lambda addon: rank.get(addon.get("installationId"), rank.get(addon.get("id"), len(rank))))
for addon in addons:
    if addon.get("name", "").strip().lower() in skipped:
        print(f"Stremio addon {addon.get('name', '')}: skipped")
        continue
    url = addon.get("originalURL") or addon.get("url") or addon.get("transportURL")
    send({"stremioAddon": url}, f"Stremio addon {addon.get('name', '')}".strip())
    time.sleep(5)  # the TV installs one at a time; this keeps your order

print("Done. Check Settings on the TV: Live TV, Stremio, MyBluray, Top 10 Lists and AI.")
PY
