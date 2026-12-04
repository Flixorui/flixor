#!/usr/bin/env python3
"""A local stand-in for an Xtream provider and an xtream-web guide server, for
driving Flixor's Live TV in the Apple TV simulator without a real account.

    livetv-standin.py serve [--dir DIR]          provider on :8791, guide on :8792
    livetv-standin.py send URL [--dir DIR]       sends the test account to the app's
                                                 Phone Setup form (URL with its code)

The channel list is the one the Mac app cached (so the curated lineup matches
for real); the account is a test one generated here and kept in DIR; the guide
and the video are generated. Nothing leaves this Mac: stream icons are blanked
so the app makes no requests to outside hosts.

In the app the account is  http://localhost:8791  and the guide server
http://localhost:8792  (the simulator shares this Mac's localhost).

To make a source fail, put its stream id in DIR/fail.txt (one per line):
Auto then moves to the next verified source, and a pinned source shows its
error. Remove the test account in Settings > Live TV when you are done.
"""
import argparse, base64, glob, hashlib, json, os, re, secrets, shutil, subprocess, sys, tempfile, threading, time
import urllib.parse, urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, unquote, urlparse

PROVIDER_PORT, GUIDE_PORT = 8791, 8792
MAC_SUPPORT = os.path.expanduser("~/Library/Application Support/Flixor/LiveTV")
TITLES = ["Morning Report", "The Long Game", "City Desk", "Kitchen Table", "Night Shift", "Open Road",
          "Second Half", "The Verdict", "Wild Coast", "Late Edition", "Home Stretch", "Paper Trail",
          "North Star", "Full Count", "The Workshop", "Skyline", "Deep Field", "Front Row"]
DURATIONS = [30, 60, 60, 90, 30, 120, 60]
COLORS = ["7A1F2B", "1F4E7A", "2E6B3F", "6B4A1F", "4A2E6B", "1F6B6B", "7A5A1F", "3A3A52"]


def load_creds(directory):
    path = os.path.join(directory, "creds.json")
    if not os.path.exists(path):
        os.makedirs(directory, exist_ok=True)
        with open(path, "w") as f:
            json.dump({"username": "test-" + secrets.token_hex(4), "password": secrets.token_hex(8),
                       "guidePassword": secrets.token_hex(8)}, f)
        os.chmod(path, 0o600)
    return json.load(open(path))


def make_media(directory):
    """A two-second-segment test pattern and a few artwork tiles, made once with ffmpeg."""
    hls, art = os.path.join(directory, "hls"), os.path.join(directory, "art")
    ffmpeg = shutil.which("ffmpeg")
    if not ffmpeg:
        print("ffmpeg not found: channels will have no video or artwork", flush=True)
        return
    quiet = [ffmpeg, "-hide_banner", "-loglevel", "error", "-y"]
    if not os.path.exists(os.path.join(hls, "seg5.ts")):
        os.makedirs(hls, exist_ok=True)
        subprocess.run(quiet + ["-f", "lavfi", "-i", "testsrc2=size=1280x720:rate=30",
                                "-f", "lavfi", "-i", "anullsrc=channel_layout=stereo:sample_rate=48000", "-t", "12",
                                "-c:v", "libx264", "-preset", "veryfast", "-g", "60", "-keyint_min", "60",
                                "-sc_threshold", "0", "-pix_fmt", "yuv420p", "-b:v", "1500k", "-c:a", "aac", "-b:a", "64k",
                                "-f", "hls", "-hls_time", "2", "-hls_list_size", "0",
                                "-hls_segment_filename", os.path.join(hls, "seg%d.ts"), os.path.join(hls, "vod.m3u8")], check=False)
    if not os.path.exists(os.path.join(art, "t7.jpg")):
        os.makedirs(art, exist_ok=True)
        for i, color in enumerate(COLORS):
            subprocess.run(quiet + ["-f", "lavfi", "-i",
                                    f"gradients=s=640x360:c0=0x{color}:c1=0x101014:x0=0:y0=0:x1=640:y1=360:duration=1",
                                    "-frames:v", "1", os.path.join(art, f"t{i}.jpg")], check=False)


def schedule(sid):
    """Programs on half-hour marks from three hours ago to fourteen hours ahead."""
    seed = int(hashlib.sha1(sid.encode()).hexdigest(), 16)
    t = (int(time.time()) // 1800) * 1800 - 3 * 3600
    end = t + 17 * 3600
    out, i = [], 0
    while t < end:
        d = DURATIONS[(seed + i) % len(DURATIONS)] * 60
        title = TITLES[(seed // 7 + i * 5) % len(TITLES)]
        out.append({"id": f"{sid}-{t}", "title": title,
                    "description": f"{title}: a generated test program for channel {sid}.", "start": t, "end": t + d})
        t += d
        i += 1
    return out


def serve(directory):
    creds = load_creds(directory)
    make_media(directory)
    session = secrets.token_hex(16)
    caches = glob.glob(os.path.join(MAC_SUPPORT, "cache-*", ""))
    if not caches:
        sys.exit(f"No cached channel list under {MAC_SUPPORT}: open Live TV in the Mac app once first.")
    categories = open(os.path.join(caches[0], "get_live_categories.json"), "rb").read()
    streams = json.load(open(os.path.join(caches[0], "get_live_streams.json")))
    for s in streams:  # hermetic: no logo fetches from outside hosts
        s["stream_icon"] = ""
        s["direct_source"] = ""
    streams = json.dumps(streams).encode()

    def failing():
        try:
            return set(open(os.path.join(directory, "fail.txt")).read().split())
        except OSError:
            return set()

    class Handler(BaseHTTPRequestHandler):
        protocol_version = "HTTP/1.1"

        def log_message(self, fmt, *args):  # request lines carry the test account
            pass

        def send(self, status, body=b"", ctype="application/json", headers=()):
            self.send_response(status)
            self.send_header("Content-Type", ctype)
            self.send_header("Content-Length", str(len(body)))
            for k, v in headers:
                self.send_header(k, v)
            self.end_headers()
            self.wfile.write(body)

        def provider(self, url, q):
            if url.path == "/player_api.php":
                if q.get("username", [""])[0] != creds["username"] or q.get("password", [""])[0] != creds["password"]:
                    return self.send(200, json.dumps({"user_info": {"auth": 0}}).encode())
                action = q.get("action", [None])[0]
                if action is None:
                    return self.send(200, json.dumps({"user_info": {
                        "auth": 1, "status": "Active", "exp_date": str(int(time.time()) + 90 * 86400),
                        "max_connections": "2", "active_cons": "0"}, "server_info": {}}).encode())
                if action == "get_live_categories":
                    return self.send(200, categories)
                if action == "get_live_streams":
                    return self.send(200, streams)
                if action == "get_short_epg":
                    sid, now = q.get("stream_id", [""])[0], time.time()
                    rows = [{"id": p["id"], "title": base64.b64encode(p["title"].encode()).decode(),
                             "description": base64.b64encode(p["description"].encode()).decode(),
                             "start_timestamp": str(p["start"]), "stop_timestamp": str(p["end"])}
                            for p in schedule(sid) if p["end"] > now][:12]
                    return self.send(200, json.dumps({"epg_listings": rows}).encode())
                return self.send(200, b"[]")
            parts = url.path.strip("/").split("/")
            if len(parts) == 4 and parts[0] == "live" and parts[3].endswith(".m3u8"):
                if unquote(parts[1]) != creds["username"] or unquote(parts[2]) != creds["password"]:
                    return self.send(403)
                if parts[3][:-5] in failing():
                    return self.send(404)
                seq = int(time.time()) // 2
                lines = ["#EXTM3U", "#EXT-X-VERSION:3", "#EXT-X-TARGETDURATION:2",
                         f"#EXT-X-MEDIA-SEQUENCE:{seq}", f"#EXT-X-DISCONTINUITY-SEQUENCE:{max(0, (seq - 1) // 6)}"]
                for n in range(seq, seq + 4):
                    if n % 6 == 0:
                        lines.append("#EXT-X-DISCONTINUITY")
                    lines += ["#EXTINF:2.0,", f"/hls/seg{n % 6}.ts"]
                return self.send(200, ("\n".join(lines) + "\n").encode(), "application/vnd.apple.mpegurl")
            if len(parts) == 2 and parts[0] == "hls":
                path = os.path.join(directory, "hls", os.path.basename(parts[1]))
                if os.path.exists(path):
                    return self.send(200, open(path, "rb").read(), "video/mp2t")
            return self.send(404)

        def guide(self, url, q):
            if f"__Host-tuned-session={session}" not in (self.headers.get("Cookie") or ""):
                return self.send(401)
            if url.path == "/api/guide":
                out = {}
                for sid in filter(None, q.get("ids", [""])[0].split(",")):
                    out[sid] = {"unavailable": False, "source": "Test guide (local stand-in)", "programs": [
                        {"id": p["id"], "title": p["title"], "description": p["description"], "metadata": "TV-PG · Test",
                         "start": p["start"] * 1000, "end": p["end"] * 1000} for p in schedule(sid)]}
                return self.send(200, json.dumps(out).encode())
            if url.path.startswith("/api/thumbnail/"):
                n = int(hashlib.sha1(url.path.rsplit("/", 1)[1].encode()).hexdigest(), 16) % 10
                path = os.path.join(directory, "art", f"t{n}.jpg")
                if n >= 8 or not os.path.exists(path):  # some channels have no artwork: the logo tile shows
                    return self.send(404)
                return self.send(200, open(path, "rb").read(), "image/jpeg")
            return self.send(404)

        def do_GET(self):
            url = urlparse(self.path)
            q = parse_qs(url.query, keep_blank_values=True)
            return self.provider(url, q) if self.server.server_port == PROVIDER_PORT else self.guide(url, q)

        def do_POST(self):
            form = parse_qs(self.rfile.read(int(self.headers.get("Content-Length") or 0)).decode(), keep_blank_values=True)
            if self.server.server_port == GUIDE_PORT and urlparse(self.path).path == "/api/auth/login":
                if form.get("password", [""])[0] == creds["guidePassword"]:
                    return self.send(303, headers=[("Location", "/"), ("Set-Cookie", f"__Host-tuned-session={session}; Path=/; HttpOnly")])
                return self.send(303, headers=[("Location", "/login?error=1")])
            return self.send(404)

    servers = [ThreadingHTTPServer(("127.0.0.1", port), Handler) for port in (PROVIDER_PORT, GUIDE_PORT)]
    threading.Thread(target=servers[1].serve_forever, daemon=True).start()
    print(f"stand-in provider on :{PROVIDER_PORT}, guide on :{GUIDE_PORT} (files in {directory})", flush=True)
    servers[0].serve_forever()


def send(directory, url):
    """Posts the test account to the app's Phone Setup form, without printing it."""
    creds = load_creds(directory)
    parsed = urllib.parse.urlparse(url)
    code = urllib.parse.parse_qs(parsed.query)["code"][0]
    data = urllib.parse.urlencode({
        "code": code, "liveServer": f"http://localhost:{PROVIDER_PORT}", "liveUsername": creds["username"],
        "livePassword": creds["password"], "liveGuideUrl": f"http://localhost:{GUIDE_PORT}",
        "liveGuidePassword": creds["guidePassword"]}).encode()
    request = urllib.request.Request(f"{parsed.scheme}://{parsed.netloc}/save", data=data)
    page = urllib.request.urlopen(request, timeout=10).read().decode()
    print("saved:", re.findall(r"<li>(.*?)</li>", page))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("command", choices=["serve", "send"])
    parser.add_argument("url", nargs="?")
    parser.add_argument("--dir", default=os.path.join(tempfile.gettempdir(), "flixor-livetv-standin"))
    args = parser.parse_args()
    if args.command == "serve":
        serve(args.dir)
    elif not args.url:
        parser.error("send needs the Phone Setup URL")
    else:
        send(args.dir, args.url)
