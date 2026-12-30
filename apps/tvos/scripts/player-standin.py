#!/usr/bin/env python3
"""A local stand-in Stremio stream addon and subtitle addon, with generated
media, for testing Flixor's Apple TV player without real addons, accounts or
library items.

    player-standin.py serve --title "Show Name" [--year 2026] [--port 8801] [--dir DIR]
    player-standin.py send URL [--port 8801] [--addon streams|subs]
                                          installs an addon through the app's
                                          Phone Setup form (URL with its code)

On one port (default 8801):
  /streams/manifest.json   stream addon (movies and series, tt / tmdb: ids):
    - "MKV · 2 audio · 2 subs": 150 s MKV, English and Spanish audio, English
      and French SRT subtitles, chapters Intro / Part 1 / Part 2 / Credits
    - "MP4 · 2 audio · 2 subs": the same as MP4 with mov_text subtitles (AVKit)
    - "Header-gated": the MKV behind a check that answers 403 unless the request
      carries the header the addon declares in behaviorHints.proxyHeaders
    - "Header-gated MP4": the same for AVKit
    - "Dead link": answers 404; "Mirror server" is the same file on another
      server (same binge group), where dead-link recovery should land
    - "Dies after 18 s": sends the first 12% of the file, then the connection
      drops and the rest answers 503 (a source that dies mid-playback);
      /dropping/<file> is the same with every later connection cut instead
    - "Faces (X-Ray)": only when DIR/faces.mkv exists (a clip of portraits made
      locally, for testing X-Ray; the script does not make it)
    Episode requests (tt…:S:E) answer for any episode, named S01E01, S01E02…
  /subs/manifest.json      subtitle addon: an English SRT and a German VTT
                           ("ADDON English 1", "ADDON Deutsch 1" …)
Release names are built from --title so the app's title matcher keeps them.
Requests are logged (path, and whether the gate header was present) so a test
can prove the header was sent. Nothing leaves this Mac.

Remove both addons in Settings > Stremio when done.
"""
import argparse, json, os, re, shutil, time, subprocess, tempfile, urllib.parse, urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

PORT = 8801
DURATION = 150
GATE_HEADER = "X-Standin-Key"
# A made-up value (not a secret): the UI tests send it with -stagePlayerHeader.
GATE_VALUE = "flixor-standin-gate"


def srt_time(seconds):
    return "%02d:%02d:%02d,000" % (seconds // 3600, seconds % 3600 // 60, seconds % 60)


def write_srt(path, text, step=5, start=1):
    lines = []
    for n, t in enumerate(range(start, DURATION, step), 1):
        lines += [str(n), f"{srt_time(t)} --> {srt_time(t + step - 1)}", f"{text} {n}", ""]
    open(path, "w").write("\n".join(lines))


def write_vtt(path, text, step=5, start=1):
    lines = ["WEBVTT", ""]
    for n, t in enumerate(range(start, DURATION, step), 1):
        lines += [f"{srt_time(t).replace(',', '.')} --> {srt_time(t + step - 1).replace(',', '.')}", f"{text} {n}", ""]
    open(path, "w").write("\n".join(lines))


def make_media(directory):
    os.makedirs(directory, exist_ok=True)
    write_srt(os.path.join(directory, "embedded-en.srt"), "Embedded English line")
    write_srt(os.path.join(directory, "embedded-fr.srt"), "Ligne intégrée française")
    write_srt(os.path.join(directory, "addon-en.srt"), "ADDON English", step=4, start=2)
    write_vtt(os.path.join(directory, "addon-de.vtt"), "ADDON Deutsch", step=4, start=2)
    chapters = os.path.join(directory, "chapters.txt")
    marks = [("Intro", 0, 35), ("Part 1", 35, 80), ("Part 2", 80, 120), ("Credits", 120, DURATION)]
    with open(chapters, "w") as f:
        f.write(";FFMETADATA1\ntitle=Flixor stand-in\n")
        for title, s, e in marks:
            f.write(f"[CHAPTER]\nTIMEBASE=1/1000\nSTART={s * 1000}\nEND={e * 1000}\ntitle={title}\n")
    ffmpeg = shutil.which("ffmpeg")
    if not ffmpeg:
        print("ffmpeg not found: sources will not play", flush=True)
        return
    for ext, subcodec in (("mkv", "srt"), ("mp4", "mov_text")):
        out = os.path.join(directory, f"multi.{ext}")
        if os.path.exists(out):
            continue
        cmd = [ffmpeg, "-hide_banner", "-loglevel", "error", "-y",
               "-f", "lavfi", "-i", "testsrc2=size=1280x720:rate=24",
               "-f", "lavfi", "-i", "sine=frequency=440:sample_rate=48000,volume=0.02",
               "-f", "lavfi", "-i", "sine=frequency=880:sample_rate=48000,volume=0.02",
               "-i", os.path.join(directory, "embedded-en.srt"),
               "-i", os.path.join(directory, "embedded-fr.srt"),
               "-i", chapters,
               "-map", "0:v", "-map", "1:a", "-map", "2:a", "-map", "3:s", "-map", "4:s",
               "-map_metadata", "5", "-map_chapters", "5", "-t", str(DURATION),
               "-c:v", "libx264", "-preset", "veryfast", "-b:v", "900k", "-pix_fmt", "yuv420p", "-g", "48",
               "-c:a", "aac", "-b:a", "64k", "-ac", "2", "-c:s", subcodec,
               "-metadata:s:a:0", "language=eng", "-metadata:s:a:0", "title=English",
               "-metadata:s:a:1", "language=spa", "-metadata:s:a:1", "title=Spanish",
               "-metadata:s:s:0", "language=eng", "-metadata:s:s:0", "title=English",
               "-metadata:s:s:1", "language=fre", "-metadata:s:s:1", "title=French",
               "-disposition:a:0", "default", "-disposition:a:1", "0",
               "-disposition:s:0", "0", "-disposition:s:1", "0"]
        if ext == "mp4":
            cmd += ["-movflags", "+faststart"]
        subprocess.run(cmd + [out], check=False)
        print(f"made {out}", flush=True)


def manifest(addon):
    if addon == "subs":
        return {"id": "org.flixor.playerstandin.subs", "version": "1.0.0", "name": "Stand-in Subtitles",
                "description": "Generated subtitles for testing Flixor's player.", "resources": ["subtitles"],
                "types": ["movie", "series"], "idPrefixes": ["tt", "tmdb:"], "catalogs": []}
    return {"id": "org.flixor.playerstandin.streams", "version": "1.0.0", "name": "Stand-in Player",
            "description": "Generated multi-track sources for testing Flixor's player.", "resources": ["stream"],
            "types": ["movie", "series"], "idPrefixes": ["tt", "tmdb:"], "catalogs": []}


def streams(kind, content_id, title, year):
    dotted = re.sub(r"[^A-Za-z0-9]+", ".", title).strip(".")
    parts = content_id.split(":")
    tag = f"S{int(parts[-2]):02d}E{int(parts[-1]):02d}" if kind == "series" and len(parts) >= 3 and parts[-1].isdigit() else str(year)
    base = f"http://localhost:{PORT}"

    def source(label, path, release, group=None, **hints):
        filename = f"{dotted}.{tag}.{release}"
        behavior = {"filename": filename, "bingeGroup": f"playerstandin|{group or label}", "videoSize": 20_000_000}
        behavior.update(hints)
        return {"name": f"Stand-in Player\n{label}", "title": f"{filename}\n💾 0.02 GB ⚙️ StandIn", "url": base + path,
                "behaviorHints": behavior}

    gate = {"proxyHeaders": {"request": {GATE_HEADER: GATE_VALUE}}, "notWebReady": True}
    return [
        source("MKV · 2 audio · 2 subs", "/media/multi.mkv", "1080p.WEB-DL.AAC2.0.H.264-MULTI.mkv"),
        source("MP4 · 2 audio · 2 subs", "/media/multi.mp4", "1080p.WEB-DL.AAC2.0.H.264-MPFOUR.mp4"),
        source("Header-gated", "/gated/multi.mkv", "1080p.WEB-DL.AAC2.0.H.264-GATED.mkv", **gate),
        source("Header-gated MP4", "/gated/multi.mp4", "720p.WEB-DL.AAC2.0.H.264-GATEDMP4.mp4", **gate),
        # The same 480p file on two servers (one binge group): the first is dead, so
        # recovery should land on the mirror.
        source("Dead link", "/media/gone.mkv", "480p.WEB-DL.AAC2.0.H.264-DEAD.mkv", group="mirror"),
        source("Mirror server", "/mirror/multi.mkv", "480p.WEB-DL.AAC2.0.H.264-DEAD.mkv", group="mirror"),
        source("Dies after 18 s", "/dying/multi.mkv", "1080p.WEB-DL.AAC2.0.H.264-DYING.mkv"),
    ] + ([source("Faces (X-Ray)", "/media/faces.mkv", "720p.WEB-DL.AAC2.0.H.264-FACES.mkv")]
         if os.path.exists(os.path.join(MEDIA_DIR, "faces.mkv")) else [])


def subtitles():
    base = f"http://localhost:{PORT}/subs/files"
    return [{"id": "standin-addon-en", "url": f"{base}/addon-en.srt", "lang": "eng"},
            {"id": "standin-addon-de", "url": f"{base}/addon-de.vtt", "lang": "ger"}]


MEDIA_DIR = ""


def serve(directory, title, year):
    global MEDIA_DIR
    MEDIA_DIR = directory
    make_media(directory)

    class Handler(BaseHTTPRequestHandler):
        protocol_version = "HTTP/1.1"

        def log_message(self, fmt, *args):
            pass

        def send(self, status, body=b"", ctype="application/json", extra=None):
            self.send_response(status)
            self.send_header("Content-Type", ctype)
            self.send_header("Content-Length", str(len(body)))
            for k, v in (extra or {}).items():
                self.send_header(k, v)
            self.end_headers()
            if self.command != "HEAD":
                try:
                    self.wfile.write(body)
                except (BrokenPipeError, ConnectionResetError):
                    pass  # the player dropped a range request it no longer needs

        def send_file(self, path, ctype):
            if not os.path.exists(path):
                return self.send(404)
            size = os.path.getsize(path)
            start, end = 0, size - 1
            ranged = self.headers.get("Range")
            if ranged:
                m = re.match(r"bytes=(\d*)-(\d*)", ranged)
                if m:
                    if m.group(1):
                        start = int(m.group(1))
                        end = int(m.group(2)) if m.group(2) else size - 1
                    else:
                        start = max(0, size - int(m.group(2)))
                end = min(end, size - 1)
            with open(path, "rb") as f:
                f.seek(start)
                body = f.read(end - start + 1)
            headers = {"Accept-Ranges": "bytes"}
            if ranged:
                headers["Content-Range"] = f"bytes {start}-{end}/{size}"
            self.send(206 if ranged else 200, body, ctype, headers)

        def send_dying(self, path, drops=False):
            """Serves the first 12% of the file, then drops the connection; later
            requests for the rest answer 503 (a stream that dies mid-playback),
            or with `drops` are accepted and cut at once (a connection lost,
            with about 18 s of the title already sent)."""
            size = os.path.getsize(path)
            cutoff = int(size * 0.12)
            start = 0
            m = re.match(r"bytes=(\d+)-", self.headers.get("Range") or "")
            if m:
                start = int(m.group(1))
            print(f"{self.command} /dying start={start} cutoff={cutoff}", flush=True)
            if start >= size * 0.9:
                # The container index at the end of the file still answers.
                return self.send_file(path, "video/x-matroska")
            if start >= cutoff and not drops:
                return self.send(503, b"gone", "text/plain")
            self.send_response(206 if m else 200)
            self.send_header("Content-Type", "video/x-matroska")
            self.send_header("Accept-Ranges", "bytes")
            self.send_header("Content-Length", str(size - start))
            if m:
                self.send_header("Content-Range", f"bytes {start}-{size - 1}/{size}")
            self.end_headers()
            if self.command == "HEAD":
                return
            # About the file's own bitrate, so the cut lands about 18 s into playback.
            with open(path, "rb") as f:
                f.seek(start)
                left = cutoff - start
                try:
                    while left > 0:
                        chunk = f.read(min(64_000, left))
                        self.wfile.write(chunk)
                        self.wfile.flush()
                        left -= len(chunk)
                        if not drops:
                            time.sleep(0.4)
                except (BrokenPipeError, ConnectionResetError):
                    pass
            self.close_connection = True

        def do_HEAD(self):
            self.do_GET()

        def do_GET(self):
            parts = urllib.parse.unquote(urllib.parse.urlparse(self.path).path).strip("/").split("/")
            if parts[0] in ("dying", "dropping") and len(parts) == 2:
                return self.send_dying(os.path.join(directory, os.path.basename(parts[1])), drops=parts[0] == "dropping")
            if parts[0] in ("media", "gated", "mirror") and len(parts) == 2:
                if parts[0] == "mirror":
                    print(f"{self.command} /mirror/{parts[1]}", flush=True)
                    # ?delay=N: a slow server, so the player's "finding a replacement" state can be seen.
                    delay = urllib.parse.parse_qs(urllib.parse.urlparse(self.path).query).get("delay", ["0"])[0]
                    time.sleep(min(10, float(delay)))
                if parts[0] == "gated":
                    ok = self.headers.get(GATE_HEADER) == GATE_VALUE
                    print(f"{self.command} /gated/{parts[1]} header={'yes' if ok else 'no'}", flush=True)
                    if not ok:
                        return self.send(403, b"forbidden: missing request header", "text/plain")
                ctype = "video/mp4" if parts[1].endswith(".mp4") else "video/x-matroska"
                return self.send_file(os.path.join(directory, os.path.basename(parts[1])), ctype)
            if parts[0] == "subs" and len(parts) == 3 and parts[1] == "files":
                print(f"GET /subs/files/{parts[2]}", flush=True)
                ctype = "text/vtt" if parts[2].endswith(".vtt") else "application/x-subrip"
                return self.send_file(os.path.join(directory, os.path.basename(parts[2])), ctype)
            if parts[0] not in ("streams", "subs"):
                return self.send(404)
            if parts[1:] == ["manifest.json"]:
                return self.send(200, json.dumps(manifest(parts[0])).encode())
            # /streams/stream/<type>/<id>.json, /subs/subtitles/<type>/<id>[/<extra>].json
            if parts[0] == "streams" and len(parts) == 4 and parts[1] == "stream":
                print(f"streams for {parts[2]} {parts[3]}", flush=True)
                return self.send(200, json.dumps({"streams": streams(parts[2], parts[3][:-5], title, year)}).encode())
            if parts[0] == "subs" and len(parts) >= 4 and parts[1] == "subtitles":
                print(f"subtitles for {parts[2]} {parts[3]}", flush=True)
                return self.send(200, json.dumps({"subtitles": subtitles()}).encode())
            return self.send(404)

    print(f"player stand-in on :{PORT} for \"{title}\" ({year}); gate header {GATE_HEADER}; files in {directory}", flush=True)
    ThreadingHTTPServer(("127.0.0.1", PORT), Handler).serve_forever()


def send(url, addon):
    parsed = urllib.parse.urlparse(url)
    code = urllib.parse.parse_qs(parsed.query)["code"][0]
    link = f"http://localhost:{PORT}/{addon}/manifest.json"
    data = urllib.parse.urlencode({"code": code, "stremioAddon": link}).encode()
    page = urllib.request.urlopen(urllib.request.Request(f"{parsed.scheme}://{parsed.netloc}/save", data=data), timeout=10).read().decode()
    print("answer:", re.findall(r"<li>(.*?)</li>", page))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("command", choices=["serve", "send"])
    parser.add_argument("url", nargs="?")
    parser.add_argument("--title", default="Test Title")
    parser.add_argument("--year", type=int, default=2026)
    parser.add_argument("--addon", default="streams", choices=["streams", "subs"])
    parser.add_argument("--port", type=int, default=PORT)
    parser.add_argument("--dir", default=os.path.join(tempfile.gettempdir(), "flixor-player-standin"))
    args = parser.parse_args()
    PORT = args.port
    if args.command == "serve":
        serve(args.dir, args.title, args.year)
    elif not args.url:
        parser.error("send needs the Phone Setup URL")
    else:
        send(args.url, args.addon)
