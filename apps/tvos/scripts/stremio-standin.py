#!/usr/bin/env python3
"""A local stand-in for Stremio addons, for driving Flixor's "Choose a Source"
in the Apple TV simulator without real addons or accounts.

    stremio-standin.py serve --title "Movie Name" --year 2026 [--dir DIR] [--port N]
    stremio-standin.py send URL          sends the addon link to the app's
                                         Phone Setup form (URL with its code)
    stremio-standin.py send URL --link L sends any addon link (a configured one)

Two addons on one port (8793): http://localhost:8793/a/manifest.json answers
with a spread of releases named for --title (remux, WEB-DL, encodes, a cinema
recording, the same file on two servers, a torrent the app can't play, and one
file for a different title); http://localhost:8793/b/manifest.json answers
after two seconds with two more, and http://localhost:8793/down/manifest.json
installs but fails every stream request. Addon "b" also has a catalog, "Stand-in Picks". Addon "a" also returns one file on
three servers and two "Alternate Platforms" sources (a web link and a YouTube
video). http://localhost:8793/cfg/manifest.json is a configurable addon that
needs configuring: its page /cfg/configure picks a quality and gives a new link,
/cfg/q=<quality>/manifest.json, whose streams are that quality only.
/cfgsub/ is the same for a subtitles-only addon (configured links
/cfgsub/q=<language>/manifest.json; q=broken answers 500, for a failed
reinstall). Every
playable source is the same two-minute test pattern. Nothing leaves this Mac.

Remove the addons in Settings > Stremio when you are done.
"""
import argparse, json, os, re, shutil, subprocess, sys, tempfile, time
import urllib.parse, urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

PORT = 8793
GB = 1_000_000_000


def make_media(directory):
    hls = os.path.join(directory, "hls")
    ffmpeg = shutil.which("ffmpeg")
    if os.path.exists(os.path.join(hls, "seg59.ts")):
        return
    if not ffmpeg:
        print("ffmpeg not found: sources will not play", flush=True)
        return
    os.makedirs(hls, exist_ok=True)
    subprocess.run([ffmpeg, "-hide_banner", "-loglevel", "error", "-y", "-f", "lavfi", "-i", "testsrc2=size=1280x720:rate=30",
                    "-f", "lavfi", "-i", "anullsrc=channel_layout=stereo:sample_rate=48000", "-t", "120",
                    "-c:v", "libx264", "-preset", "veryfast", "-g", "60", "-keyint_min", "60", "-sc_threshold", "0",
                    "-pix_fmt", "yuv420p", "-b:v", "1500k", "-c:a", "aac", "-b:a", "64k", "-f", "hls", "-hls_time", "2",
                    "-hls_list_size", "0", "-hls_segment_filename", os.path.join(hls, "seg%d.ts"),
                    os.path.join(hls, "vod.m3u8")], check=False)


def manifest(addon, config=None):
    names = {"a": "Stand-in Streams", "b": "Stand-in Slow", "down": "Stand-in Offline", "cfg": "Stand-in Configurable",
             "cfgsub": "Stand-in Subtitles"}
    body = {"id": f"org.flixor.standin.{addon}", "version": "1.0.0", "name": names[addon],
            "description": "Generated test sources for Flixor.", "resources": ["stream"],
            "types": ["movie", "series"], "idPrefixes": ["tt", "tmdb:"], "catalogs": []}
    if addon == "cfgsub":
        body["resources"] = ["subtitles"]
    if addon == "b":
        # A catalog, for the Home row per addon catalog.
        body["resources"] = ["stream", "catalog"]
        body["catalogs"] = [{"type": "movie", "id": "picks", "name": "Stand-in Picks"}]
    if addon in ("cfg", "cfgsub"):
        body["behaviorHints"] = {"configurable": True, "configurationRequired": config is None}
        if config:
            body["name"] = f"{names[addon]} ({config})"
    return body


def configure_page(addon, config):
    choices = ("en", "fr", "broken") if addon == "cfgsub" else ("4K", "1080p", "720p")
    options = "".join(f'<li><a href="/{addon}/q={q}/manifest.json">{q}</a> &rarr; <code>http://localhost:{PORT}/{addon}/q={q}/manifest.json</code></li>'
                      for q in choices)
    current = f"<p>Configured: {config}</p>" if config else "<p>Not configured yet.</p>"
    return f"<!doctype html><title>Configure</title><h1>Stand-in Configurable</h1>{current}<p>Pick a quality; each link is the addon's new install link:</p><ul>{options}</ul>".encode()


def streams(addon, kind, content_id, title, year, config=None):
    dotted = re.sub(r"[^A-Za-z0-9]+", ".", title).strip(".")
    # "tt123:1:2" for an episode
    parts = content_id.split(":")
    tag = f"S{int(parts[-2]):02d}E{int(parts[-1]):02d}" if kind == "series" and len(parts) >= 3 and parts[-1].isdigit() else str(year)
    video = f"http://localhost:{PORT}/video/movie.m3u8"

    def source(release, size_gb, label, cached=True, url=video, **extra):
        filename = f"{dotted}.{tag}.{release}.mkv"
        entry = {"name": f"[TB{'+' if cached else ''}] Stand-in\n{label}",
                 "title": f"{filename}\n👤 24 💾 {size_gb} GB ⚙️ StandIn\n🌐 EN / FR",
                 "behaviorHints": {"filename": filename, "videoSize": int(size_gb * GB), "bingeGroup": f"standin|{label}",
                                   "cached": cached}}
        if url:
            entry["url"] = url
        entry.update(extra)
        return entry

    if addon == "down":
        return None
    if addon == "cfg":
        if not config:
            return []
        label = {"4K": "2160p", "1080p": "1080p", "720p": "720p"}.get(config, "1080p")
        return [source(f"{label}.WEB-DL.DDP5.1.H.264-CFG", 7.7, config)]
    if addon == "b":
        time.sleep(2)
        return [source("2160p.WEB-DL.DV.HDR10Plus.DDP5.1.Atmos.HEVC-SLOW", 19.4, "4K"),
                source("1080p.BluRay.x264.DTS-HD.MA.5.1-SLOW", 13.1, "1080p")]
    other = {"name": "[TB+] Stand-in\n1080p", "title": "Some.Other.Film.1999.1080p.BluRay.x264-NOPE.mkv\n💾 9.8 GB",
             "url": video, "behaviorHints": {"filename": "Some.Other.Film.1999.1080p.BluRay.x264-NOPE.mkv", "videoSize": int(9.8 * GB)}}
    return [
        source("2160p.UHD.BluRay.REMUX.DV.HDR.TrueHD.Atmos.7.1.HEVC-FLX", 58.4, "4K"),
        source("1080p.BluRay.REMUX.AVC.DTS-HD.MA.5.1-FLX", 31.2, "1080p"),
        source("2160p.WEB-DL.DV.HDR.DDP5.1.Atmos.H.265-FLX", 22.1, "4K"),
        source("1080p.WEB-DL.DDP5.1.H.264-FLX", 6.3, "1080p"),
        source("2160p.BluRay.x265.HDR10.DTS-HD.MA.5.1-ENC", 18.9, "4K"),
        source("1080p.BluRay.x264.DTS.5.1-ENC", 12.7, "1080p"),
        source("1080p.BluRay.x265.AAC.5.1-ENC", 4.4, "1080p"),
        source("1080p.WEBRip.x264.AAC.2.0-ENC", 2.4, "1080p", cached=False),
        source("720p.WEBRip.x264.AAC.2.0-ENC", 1.1, "720p"),
        # The same file on two more servers: the app shows one row with "3 servers".
        source("1080p.WEB-DL.DDP5.1.H.264-FLX", 6.3, "1080p"),
        source("1080p.WEB-DL.DDP5.1.H.264-FLX", 6.3, "1080p"),
        source("HDCAM.x264-NOPE", 1.8, "CAM"),
        other,
        {"name": "Stand-in\nTorrent", "title": f"{dotted}.{tag}.1080p.BluRay.x264-P2P.mkv\n👤 311 💾 8.2 GB",
         "infoHash": "0123456789abcdef0123456789abcdef01234567", "fileIdx": 0},
        # "Alternate Platforms": a web link and a YouTube video.
        {"name": "Stand-in\nWeb", "title": f"Watch {title} on the stand-in website\n🌐 EN",
         "externalUrl": f"https://example.com/watch/{dotted.lower()}?account=standin-key"},
        {"name": "Stand-in\nYouTube", "title": f"{title} — official trailer", "ytId": "dQw4w9WgXcQ"},
    ]


def serve(directory, title, year):
    make_media(directory)
    hls = os.path.join(directory, "hls")

    class Handler(BaseHTTPRequestHandler):
        protocol_version = "HTTP/1.1"

        def log_message(self, fmt, *args):
            pass

        def send(self, status, body=b"", ctype="application/json"):
            self.send_response(status)
            self.send_header("Content-Type", ctype)
            self.send_header("Content-Length", str(len(body)))
            self.send_header("Access-Control-Allow-Origin", "*")
            self.end_headers()
            self.wfile.write(body)

        def do_GET(self):
            parts = urllib.parse.unquote(urllib.parse.urlparse(self.path).path).strip("/").split("/")
            if parts[0] == "video" and len(parts) == 2:
                if parts[1].endswith(".m3u8"):
                    lines = ["#EXTM3U", "#EXT-X-VERSION:3", "#EXT-X-TARGETDURATION:2", "#EXT-X-MEDIA-SEQUENCE:0", "#EXT-X-PLAYLIST-TYPE:VOD"]
                    for n in range(60):
                        lines += ["#EXTINF:2.0,", f"/video/seg{n}.ts"]
                    lines.append("#EXT-X-ENDLIST")
                    return self.send(200, ("\n".join(lines) + "\n").encode(), "application/vnd.apple.mpegurl")
                path = os.path.join(hls, os.path.basename(parts[1]))
                if os.path.exists(path):
                    return self.send(200, open(path, "rb").read(), "video/mp2t")
                return self.send(404)
            if parts[0] not in ("a", "b", "down", "cfg", "cfgsub"):
                return self.send(404)
            addon = parts[0]
            config = None
            # /cfg/q=4K/...: a configured install of the configurable addon.
            if addon in ("cfg", "cfgsub") and len(parts) > 1 and parts[1].startswith("q="):
                config = parts[1][2:]
                parts = [parts[0]] + parts[2:]
            if addon in ("cfg", "cfgsub") and parts[1:] == ["configure"]:
                return self.send(200, configure_page(addon, config), "text/html; charset=utf-8")
            if config == "broken":
                return self.send(500, b"{}")
            if addon == "b" and len(parts) >= 4 and parts[1] == "catalog":
                metas = [{"id": "tt16995302", "type": "movie", "name": "The Man with the Bag",
                          "poster": f"http://localhost:{PORT}/poster.png"},
                         {"id": "tt0111161", "type": "movie", "name": "The Shawshank Redemption",
                          "poster": f"http://localhost:{PORT}/poster.png"}]
                return self.send(200, json.dumps({"metas": metas}).encode())
            if addon == "cfgsub" and len(parts) == 4 and parts[1] == "subtitles":
                return self.send(200, b'{"subtitles": []}')
            if parts[1:] == ["manifest.json"]:
                return self.send(200, json.dumps(manifest(addon, config)).encode())
            if len(parts) == 4 and parts[1] == "stream" and parts[3].endswith(".json"):
                found = streams(addon, parts[2], parts[3][:-5], title, year, config)
                if found is None:
                    return self.send(503, b"{}")
                return self.send(200, json.dumps({"streams": found}).encode())
            return self.send(404)

    print(f"stand-in addons on :{PORT} for \"{title}\" ({year}); files in {directory}", flush=True)
    ThreadingHTTPServer(("127.0.0.1", PORT), Handler).serve_forever()


def send(url, addon, link=None):
    parsed = urllib.parse.urlparse(url)
    code = urllib.parse.parse_qs(parsed.query)["code"][0]
    data = urllib.parse.urlencode({"code": code, "stremioAddon": link or f"http://localhost:{PORT}/{addon}/manifest.json"}).encode()
    page = urllib.request.urlopen(urllib.request.Request(f"{parsed.scheme}://{parsed.netloc}/save", data=data), timeout=10).read().decode()
    print("answer:", re.findall(r"<li>(.*?)</li>", page))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("command", choices=["serve", "send"])
    parser.add_argument("url", nargs="?")
    parser.add_argument("--title", default="Test Title")
    parser.add_argument("--year", type=int, default=2026)
    parser.add_argument("--addon", default="a", choices=["a", "b", "down", "cfg", "cfgsub"])
    parser.add_argument("--link", help="send this addon link instead of a stand-in one")
    parser.add_argument("--port", type=int, default=PORT, help="serve on (or send links for) another port")
    parser.add_argument("--dir", default=os.path.join(tempfile.gettempdir(), "flixor-stremio-standin"))
    args = parser.parse_args()
    PORT = args.port
    if args.command == "serve":
        serve(args.dir, args.title, args.year)
    elif not args.url:
        parser.error("send needs the Phone Setup URL")
    else:
        send(args.url, args.addon, args.link)
