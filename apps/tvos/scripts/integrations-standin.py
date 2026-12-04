#!/usr/bin/env python3
"""Local stand-in for the services behind Flixor's MyBluray, Top 10 Lists and
FlixPatrol features, for testing the Apple TV app without anyone's real keys.

  integrations-standin.py serve [--port 8831]
      Answers, in the shapes the Mac's clients parse:
        /v2/...      the MyBluray API (titles, parents guide, offers, Blu-ray.com
                     films and editions, the collection)
        /v4/...      Streaming Availability (Movie of the Night)
        /fp/v2/...   a FlixPatrol JSON API
      with generated data for a few real TMDB titles (The Dark Knight, Inception,
      Oppenheimer, Breaking Bad, Stranger Things), an HLS test pattern as the
      Apple TV trailer and generated cover and screenshot images.
      Keys are generated on first run and printed: only those are accepted.
      Special keys: a MyBluray key ending in "_down" gets 503s, one ending in
      "_nocollection" has no Blu-ray.com login. The IMDb id tt0000404 has no
      match, tt0000500 fails with 500.

  integrations-standin.py revoke | unrevoke
      The generated MyBluray key is answered as revoked (401 API_KEY_REVOKED)
      until unrevoke, for Settings' "Key not accepted" state.

  integrations-standin.py down | up
      Every MyBluray request gets a 503 until up (failed Details sections).

  integrations-standin.py send <phone-setup-url> [--mybluray] [--flixpatrol] [--sa]
      Enters the generated keys through the Apple TV's Phone Setup form.

The app reaches /v2 and /v4 through its DEBUG host override: set the defaults
key stage.debug.integrationsHost to http://localhost:<port> in the app's
container plist. The FlixPatrol URL is entered as http://localhost:<port>/fp/v2.
"""
import argparse, hashlib, json, os, secrets, shutil, subprocess, sys, time, urllib.parse, urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

STATE = os.path.join(os.environ.get("TMPDIR", "/tmp"), "flixor-integrations-standin")
TMDB_IMG = "https://image.tmdb.org/t/p/"

# Real TMDB/IMDb ids so Details opens on real metadata; everything else is generated.
TITLES = [
    {"imdb": "tt0468569", "tmdb": 155, "type": "movie", "title": "The Dark Knight", "year": 2008, "poster": "/qJ2tW6WMUDux911r6m7haRef0WH.jpg", "backdrop": "/nMKdUUepR0i5zn0y1T4CsSB5chy.jpg"},
    {"imdb": "tt1375666", "tmdb": 27205, "type": "movie", "title": "Inception", "year": 2010, "poster": "/oYuLEt3zVCKq57qu2F8dT7NIa6f.jpg", "backdrop": "/8ZTVqvKDQ8emSGUEMjsS4yHAwrp.jpg"},
    {"imdb": "tt15398776", "tmdb": 872585, "type": "movie", "title": "Oppenheimer", "year": 2023, "poster": "/8Gxv8gSFCU0XGDykEGv7zR1n2ua.jpg", "backdrop": "/rLb2cwF3Pazuxaj0sRXQ037tGI1.jpg"},
    {"imdb": "tt0903747", "tmdb": 1396, "type": "series", "title": "Breaking Bad", "year": 2008, "poster": "/ggFHVNu6YYI5L9pCfOacjizRGt.jpg", "backdrop": "/tsRy63Mu5cu8etL1X7ZLyf7UP1M.jpg"},
    {"imdb": "tt4574334", "tmdb": 66732, "type": "series", "title": "Stranger Things", "year": 2016, "poster": "/49WJfeN0moxb9IPfGn8AIqMGskD.jpg", "backdrop": "/56v2KjBlU4XaOv9rVYEQypROD7P.jpg"},
]
BY_IMDB = {t["imdb"]: t for t in TITLES}
SERVICES = ["netflix", "prime", "disney", "apple", "hbo", "paramount", "hulu"]
LONG = ("Brief but intense sequences show a character threatened at knifepoint in a dim warehouse while the camera lingers "
        "on the aftermath, and a later scene repeats it from another angle with more detail than the first time round.")


def keys():
    os.makedirs(STATE, exist_ok=True)
    path = os.path.join(STATE, "keys.json")
    if not os.path.exists(path):
        with open(path, "w") as f:
            json.dump({"mybluray": f"mbr_test{secrets.token_hex(3)}_{secrets.token_hex(12)}",
                       "flixpatrol": "fp-test-" + secrets.token_hex(10),
                       "sa": "sa-test-" + secrets.token_hex(10)}, f)
        os.chmod(path, 0o600)
    return json.load(open(path))


def make_media():
    ffmpeg = shutil.which("ffmpeg")
    if not ffmpeg:
        print("ffmpeg not found: no trailer video or images", flush=True)
        return
    quiet = [ffmpeg, "-hide_banner", "-loglevel", "error", "-y"]
    hls = os.path.join(STATE, "hls")
    if not os.path.exists(os.path.join(hls, "seg3.ts")):
        os.makedirs(hls, exist_ok=True)
        subprocess.run(quiet + ["-f", "lavfi", "-i", "testsrc2=size=1280x720:rate=30",
                                "-f", "lavfi", "-i", "sine=frequency=440:sample_rate=48000", "-t", "10",
                                "-c:v", "libx264", "-preset", "veryfast", "-g", "60", "-pix_fmt", "yuv420p", "-b:v", "1500k",
                                "-c:a", "aac", "-b:a", "64k", "-f", "hls", "-hls_time", "2", "-hls_list_size", "0",
                                "-hls_playlist_type", "vod", "-hls_segment_filename", os.path.join(hls, "seg%d.ts"),
                                os.path.join(hls, "trailer.m3u8")], check=False)
    img = os.path.join(STATE, "img")
    if not os.path.exists(os.path.join(img, "shot5.jpg")):
        os.makedirs(img, exist_ok=True)
        colors = ["1D3557", "6A040F", "2D6A4F", "7B2CBF", "B5651D", "264653"]
        for i, c in enumerate(colors):
            subprocess.run(quiet + ["-f", "lavfi", "-i", f"gradients=s=800x1000:c0=0x{c}:c1=0x0B0B0F:duration=1",
                                    "-frames:v", "1", os.path.join(img, f"cover{i}.jpg")], check=False)
            subprocess.run(quiet + ["-f", "lavfi", "-i", f"gradients=s=1280x720:c0=0x{c}:c1=0xE0E0E0:duration=1",
                                    "-frames:v", "1", os.path.join(img, f"shot{i}.jpg")], check=False)


def envelope(data, next_link=None):
    return {"data": data, "meta": {"requestId": secrets.token_hex(6)}, "links": {"next": next_link}}


# MARK: MyBluray data

def mb_title(base, t, all_videos):
    imdb = t["imdb"]
    videos = [{"providerId": f"{imdb}-tr1", "kind": "trailer", "title": "Trailer", "durationSeconds": 10.0, "host": "apple-tv",
               "playbackUrl": f"{base}/media/hls/trailer.m3u8", "playbackFormat": "hls", "playback": "direct-hls",
               "thumbnailUrl": f"{base}/media/img/shot0.jpg"},
              {"providerId": f"{imdb}-tz1", "kind": "teaser", "title": "Teaser", "durationSeconds": 9.0, "host": "apple-tv",
               "playbackUrl": f"{base}/media/hls/trailer.m3u8?teaser", "playbackFormat": "hls", "playback": "direct-hls",
               "thumbnailUrl": f"{base}/media/img/shot1.jpg"}]
    if all_videos:
        videos.append({"providerId": f"{imdb}-ft1", "kind": "featurette", "title": "Making the Film: a long featurette title that has to fit",
                       "durationSeconds": 8.0, "host": "apple-tv", "playbackUrl": f"{base}/media/hls/trailer.m3u8?bonus",
                       "playbackFormat": "hls", "playback": "direct-hls", "thumbnailUrl": f"{base}/media/img/shot2.jpg"})
    return {"id": f"title:{imdb}", "imdbId": imdb, "type": "movie" if t["type"] == "movie" else "tv-show", "title": t["title"],
            "year": t["year"], "status": "complete",
            "ratings": [{"provider": "imdb", "kind": "community", "value": 8.6, "scale": 10, "voteCount": 2900000},
                        {"provider": "rotten-tomatoes", "kind": "critics-percentage", "value": 94, "scale": 100, "certifiedFresh": True},
                        {"provider": "rotten-tomatoes", "kind": "audience-percentage", "value": 94, "scale": 100},
                        {"provider": "letterboxd", "kind": "community", "value": 4.4, "scale": 5}],
            "parentalGuidance": [{"provider": "common-sense", "recommendedAge": 13,
                                  "summary": "Intense action violence and menace throughout; a few scary moments for younger viewers.",
                                  "categories": [{"name": "Violence", "value": 4, "scale": 5}, {"name": "Language", "value": 2, "scale": 5},
                                                 {"name": "Sex", "value": 0, "scale": 5}, {"name": "Drinking", "value": 1, "scale": 5}]}],
            "certifications": [{"system": "mpaa", "value": "PG-13",
                                "explanation": "Rated PG-13 for intense sequences of violence and some menace",
                                "advisories": ["Violence", "Frightening scenes"]}],
            "videos": videos,
            "sources": [{"provider": "apple-tv", "status": "available"}, {"provider": "justwatch", "status": "available"},
                        {"provider": "letterboxd", "status": "available"}]}


def mb_guide(t):
    cats = [("violence-and-gore", "Violence & Gore", "moderate", [1, 10, 60, 29]),
            ("profanity", "Profanity", "mild", [20, 60, 15, 5]),
            ("frightening-and-intense-scenes", "Frightening & Intense Scenes", "severe", [2, 8, 30, 60]),
            ("sex-and-nudity", "Sex & Nudity", "none", [80, 15, 4, 1]),
            ("alcohol-drugs-and-smoking", "Alcohol, Drugs & Smoking", "mild", [30, 55, 10, 5])]
    out = []
    for i, (cat, label, sev, v) in enumerate(cats):
        descs = [{"id": f"{cat}-1", "text": f"A {label.lower()} note for {t['title']}: {LONG}", "isSpoiler": False},
                 {"id": f"{cat}-2", "text": "A short note.", "isSpoiler": False},
                 {"id": f"{cat}-3", "text": f"Spoiler for {t['title']}: a major character does not survive the ending.", "isSpoiler": True}]
        out.append({"category": cat, "label": label, "severity": sev, "severityLabel": sev.capitalize(), "totalVotes": sum(v) * 10,
                    "votes": {"none": v[0] * 10, "mild": v[1] * 10, "moderate": v[2] * 10, "severe": v[3] * 10},
                    "descriptions": descs})
    return {"titleId": t["imdb"], "title": t["title"], "status": "available", "certification": {"rating": "PG-13", "country": "US", "reason": "Intense violence"},
            "categories": out}


def mb_offers(t):
    def offer(pid, name, kind, price=None, quality="HD"):
        return {"provider": {"id": pid, "name": name, "images": []}, "type": kind,
                "price": {"amount": price, "currency": "USD"} if price else None,
                "priceText": f"${price}" if price else None, "quality": quality,
                "url": f"https://example.invalid/{pid}", "provenance": {"provider": "justwatch"}}
    return [offer("8", "Netflix", "subscription"), offer("1899", "Max", "subscription", quality="_4K"),
            offer("2", "Apple TV", "rent", "3.99", "_4K"), offer("10", "Amazon Video", "rent", "3.79"),
            offer("2", "Apple TV", "buy", "14.99", "_4K"), offer("10", "Amazon Video", "buy", "12.99"),
            offer("3", "Google Play Movies", "buy", "13.99"), offer("7", "Fandango At Home", "buy", "14.99", "_4K"),
            offer("68", "Microsoft Store", "buy", "14.99"), offer("192", "YouTube", "buy", "12.99")]


def mb_movie(t):
    return {"id": f"movie:{t['tmdb']}", "title": t["title"], "year": t["year"], "imdbId": t["imdb"],
            "websiteUrl": "https://example.invalid/movie", "runtimeMinutes": 152, "ageRating": "PG-13"}


def mb_editions(base, t, country, formats):
    names = ["", " (Steelbook)", " (Limited Edition | Includes a very long collector's booklet name)", " (Collector's Edition)", " (Best Buy Exclusive)", ""]
    out = []
    for i, suffix in enumerate(names):
        fmt = "4k" if i % 2 == 0 else "bluray"
        if fmt not in formats:
            continue
        code = (country or ["US", "GB", "DE"][i % 3])
        title = t["title"] + (" 4K" if fmt == "4k" else "") + suffix
        out.append({"id": f"bluray:{t['tmdb']}{i}", "title": title, "year": t["year"], "country": {"code": code, "name": code},
                    "coverImage": f"{base}/media/img/cover{i}.jpg", "releaseDate": f"20{10 + i}-0{1 + i}-1{i}",
                    "format": fmt, "bundle": i == 5})
    return out


def mb_edition(base, eid):
    tmdb = int(eid.split(":")[1][:-1]) if eid.startswith("bluray:") else 0
    t = next((x for x in TITLES if x["tmdb"] == tmdb), TITLES[0])
    i = int(eid[-1]) if eid[-1].isdigit() else 0
    return {"id": eid, "title": f"{t['title']} 4K (Steelbook)", "editionTitle": "Steelbook", "year": t["year"],
            "country": {"code": "US", "name": "United States"}, "coverImage": f"{base}/media/img/cover{i % 6}.jpg",
            "releaseDate": "2017-12-19", "format": "4k", "exclusive": "Best Buy", "region": ["A", "B", "C"],
            "video": {"codec": "HEVC / H.265", "resolution": "2160p", "hdr": "Dolby Vision, HDR10", "aspectRatio": "1.78:1"},
            "audio": ["English: Dolby Atmos", "French: DTS 5.1"], "subtitles": "English SDH, French, Spanish",
            "discs": ["4K Ultra HD", "Blu-ray"], "packaging": ["Steelbook", "Slipcover"],
            "screenshots": [{"url": f"{base}/media/img/shot{n}.jpg"} for n in range(4)],
            "reviewScores": {"critic": {"scale": 5, "scores": {"movie": 5, "video4k": 4.5, "audio": 5, "extras": 3.5, "overall": 4.5}}},
            "digitalCopy": {"included": True, "resolution": "4K", "platforms": [{"value": "ma", "label": "Movies Anywhere"}]},
            "artwork": [{"type": "front-cover", "url": f"{base}/media/img/cover{n}.jpg"} for n in range(3)],
            "metadata": {"studio": "Warner Bros.", "runtime": 152, "amazon": {"price": "$24.99", "availability": "In stock"}},
            "detailsStatus": "complete", "movieId": f"movie:{t['tmdb']}"}


COLLECTION = {}


def mb_collection(base):
    if not COLLECTION:
        for i, t in enumerate(TITLES[:3]):
            for j in range(2):
                eid = f"bluray:{t['tmdb']}{j}"
                COLLECTION[eid] = {"id": eid, "title": t["title"] + (" 4K" if j == 0 else ""), "year": t["year"],
                                   "country": {"code": "US", "name": "United States"}, "coverImage": f"{base}/media/img/cover{(i + j) % 6}.jpg",
                                   "releaseDate": f"201{i}-0{j + 1}-01", "format": "4k" if j == 0 else "bluray",
                                   "list": {"id": "bluray:1" if j == 0 else "bluray:2", "alias": "owned" if j == 0 else "wishlist",
                                            "name": "Owned" if j == 0 else "Wishlist"},
                                   "addedAt": f"2025-0{i + 1}-0{j + 1}T10:00:00Z"}
    return list(COLLECTION.values())


LISTS = [{"id": "bluray:1", "name": "Owned", "alias": "owned", "system": True, "displayOrder": 0},
         {"id": "bluray:2", "name": "Wishlist", "alias": "wishlist", "system": True, "displayOrder": 1},
         {"id": "bluray:3", "name": "Lent to friends", "alias": None, "system": False, "displayOrder": 2}]


# MARK: Streaming Availability / FlixPatrol data

def sa_show(t, rank=None, chart=None):
    poster = {"w480": TMDB_IMG + "w500" + t["poster"], "w500": TMDB_IMG + "w500" + t["poster"]}
    backdrop = {"w720": TMDB_IMG + "w780" + t["backdrop"], "w780": TMDB_IMG + "w780" + t["backdrop"]}
    show = {"id": str(t["tmdb"]), "showType": t["type"], "title": t["title"], "overview": f"Generated overview for {t['title']}.",
            "releaseYear": t["year"] if t["type"] == "movie" else None, "firstAirYear": t["year"] if t["type"] != "movie" else None,
            "imdbId": t["imdb"], "tmdbId": ("movie/" if t["type"] == "movie" else "tv/") + str(t["tmdb"]), "rating": 86,
            "imageSet": {"verticalPoster": poster, "horizontalBackdrop": backdrop}}
    if rank:
        show["rankings"] = [{"category": chart, "rank": rank}]
    return show


def top_list(service, show_type, flixpatrol):
    seed = int(hashlib.sha1(service.encode()).hexdigest(), 16)
    items = [t for t in TITLES if show_type is None or t["type"] == show_type]
    items = items[seed % len(items):] + items[:seed % len(items)]
    out = []
    for i, t in enumerate(items):
        chart = "movies" if t["type"] == "movie" else "tv-shows"
        out.append(sa_show(t, i + 1 if flixpatrol else None, chart if flixpatrol else None))
    return out


def country(services):
    return {"countryCode": "us", "name": "United States", "services": [{"id": s, "name": s.title()} for s in services]}


class Handler(BaseHTTPRequestHandler):
    def log_message(self, fmt, *args):
        sys.stderr.write("[standin] " + (fmt % args) + "\n")

    def send(self, status, body, ctype="application/json", headers=None):
        data = body if isinstance(body, bytes) else json.dumps(body).encode()
        self.send_response(status)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(data)))
        for k, v in (headers or {}).items():
            self.send_header(k, v)
        self.end_headers()
        self.wfile.write(data)

    def error(self, status, code, message="error"):
        self.send(status, {"error": {"code": code, "message": message}})

    @property
    def base(self):
        return f"http://localhost:{self.server.server_address[1]}"

    def do_GET(self):
        self.route("GET")

    def do_POST(self):
        self.route("POST")

    def do_DELETE(self):
        self.route("DELETE")

    def do_PATCH(self):
        self.route("PATCH")

    def route(self, method):
        url = urllib.parse.urlparse(self.path)
        path = urllib.parse.unquote(url.path)
        q = {k: v[0] for k, v in urllib.parse.parse_qs(url.query).items()}
        k = keys()
        if path.startswith("/media/"):
            return self.media(path[len("/media/"):])
        if path.startswith("/v2/"):
            return self.mybluray(method, path, q, k)
        if path.startswith("/v4/"):
            if self.headers.get("X-API-Key") != k["sa"]:
                return self.send(401, {"message": "Invalid API key"})
            return self.streaming_availability(path[len("/v4/"):], q)
        if path.startswith("/fp/v2/"):
            if self.headers.get("X-API-Key") != k["flixpatrol"]:
                return self.send(401, {"detail": "Invalid API key"})
            return self.flixpatrol(path[len("/fp/v2/"):], q)
        self.send(404, {"error": {"code": "NOT_FOUND"}})

    def media(self, rel):
        full = os.path.normpath(os.path.join(STATE, rel))
        if not full.startswith(STATE) or not os.path.isfile(full):
            return self.send(404, b"", "text/plain")
        ctype = {"m3u8": "application/vnd.apple.mpegurl", "ts": "video/mp2t", "jpg": "image/jpeg"}.get(full.rsplit(".", 1)[-1], "application/octet-stream")
        self.send(200, open(full, "rb").read(), ctype)

    def mybluray(self, method, path, q, k):
        key = self.headers.get("X-API-Key", "")
        if (key.endswith("_down") and key.startswith("mbr_test")) or os.path.exists(os.path.join(STATE, "down")):
            return self.send(503, b"<html>Bad gateway</html>", "text/html")
        if key == k["mybluray"] and os.path.exists(os.path.join(STATE, "revoked")):
            return self.error(401, "API_KEY_REVOKED", "This key was revoked")
        if key != k["mybluray"] and not (key.startswith(k["mybluray"]) and key[len(k["mybluray"]):] in ("_nocollection",)):
            return self.error(401, "API_KEY_INVALID", "Unknown key")
        connected = not key.endswith("_nocollection")
        parts = path.strip("/").split("/")[1:]
        if parts == ["titles", "providers"]:
            return self.send(200, envelope([{"id": p, "name": p} for p in ["imdb", "apple-tv", "justwatch", "letterboxd"]]))
        if parts and parts[0] == "titles" and len(parts) >= 2:
            imdb = parts[1].replace("imdb:", "")
            if imdb == "tt0000500":
                return self.send(500, b"oops", "text/plain")
            t = BY_IMDB.get(imdb)
            if not t:
                return self.error(404, "NOT_FOUND")
            if len(parts) == 2:
                return self.send(200, envelope(mb_title(self.base, t, q.get("videoSelection") == "all")))
            sub = parts[2]
            if sub == "parents-guide":
                return self.send(200, envelope(mb_guide(t)))
            if sub == "offers":
                return self.send(200, envelope(mb_offers(t)))
            if sub == "images":
                return self.send(200, envelope([]))
        if parts[:2] == ["movies", "resolve"]:
            t = BY_IMDB.get(q.get("imdbId", ""))
            if not t or t["type"] != "movie":
                return self.error(404, "NOT_FOUND")
            return self.send(200, envelope(mb_movie(t)))
        if parts and parts[0] == "movies" and len(parts) >= 2:
            tmdb = int(parts[1].split(":")[-1]) if parts[1].split(":")[-1].isdigit() else -1
            t = next((x for x in TITLES if x["tmdb"] == tmdb), None)
            if not t:
                return self.error(404, "NOT_FOUND")
            if len(parts) == 2:
                return self.send(200, envelope(mb_movie(t)))
            if parts[2] == "editions":
                category = q.get("category", "bluray")
                if category == "digital":
                    return self.send(200, envelope([{"id": f"digital:{tmdb}", "title": t["title"], "country": {"code": "US"}, "format": "digital", "bundle": False}]))
                if category == "movies-anywhere":
                    return self.send(200, envelope([{"id": f"ma:{tmdb}", "title": t["title"], "country": {"code": "US"}, "bundle": False}]))
                formats = q.get("formats", "bluray,4k").split(",")
                return self.send(200, envelope(mb_editions(self.base, t, q.get("country"), formats)))
        if parts and parts[0] == "editions" and len(parts) == 2:
            eid = parts[1]
            if eid.startswith("digital:"):
                return self.send(200, envelope({"id": eid, "title": "Digital", "country": {"code": "US"},
                                                "stores": [{"id": "itunes", "name": "iTunes", "url": "https://example.invalid/itunes"},
                                                           {"id": "vudu", "name": "Vudu", "url": "https://example.invalid/vudu"}],
                                                "prices": [{"storeName": "iTunes", "offer": "buy", "quality": "4K", "amount": "14.99", "text": "$14.99"}],
                                                "video": {"resolution": "4K", "resolutions": ["4K"], "hdrFormats": ["Dolby Vision", "HDR10"], "features": []},
                                                "audio": ["Dolby Atmos"]}))
            return self.send(200, envelope(mb_edition(self.base, eid)))
        if parts == ["account"]:
            return self.send(200, envelope({"username": "standin"})) if connected else self.error(401, "UNAUTHORIZED")
        if parts and parts[0] == "collection":
            if not connected:
                return self.error(401, "UNAUTHORIZED")
            if parts == ["collection", "lists"]:
                return self.send(200, envelope(LISTS))
            if parts == ["collection"]:
                return self.send(200, envelope(mb_collection(self.base)))
            if parts == ["collection", "items"] and method == "POST":
                body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", 0)) or 0) or b"{}")
                eid = body.get("productId")
                lst = next((l for l in LISTS if l["id"] == body.get("listId")), LISTS[0])
                COLLECTION[eid] = {"id": eid, "title": f"Added {eid}", "country": {"code": "US"}, "format": "4k",
                                   "coverImage": f"{self.base}/media/img/cover3.jpg",
                                   "list": {"id": lst["id"], "alias": lst["alias"], "name": lst["name"]},
                                   "addedAt": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())}
                return self.send(201, envelope(COLLECTION[eid]))
            if len(parts) == 3 and parts[1] == "items" and method == "DELETE":
                COLLECTION.pop(parts[2], None)
                return self.send(204, b"")
        self.error(404, "NOT_FOUND")

    def quota(self):
        return {"x-quota-used": "12", "x-quota-granted": "1000", "x-quota-reset": "2026-12-31T00:00:00Z"}

    def streaming_availability(self, path, q):
        if path.startswith("countries/"):
            return self.send(200, country(SERVICES[:5]), headers=self.quota())
        if path == "shows/top":
            st = q.get("show_type")
            return self.send(200, top_list(q.get("service", "netflix"), st, False), headers=self.quota())
        if path == "changes":
            service = q.get("catalogs", "netflix.subscription").split(".")[0]
            shows = {str(t["tmdb"]): sa_show(t) for t in TITLES}
            changes = [{"changeType": "new", "itemType": "show", "showId": str(t["tmdb"]), "showType": t["type"],
                        "service": {"id": service}, "streamingOptionType": "subscription", "timestamp": int(time.time()) - i * 3600}
                       for i, t in enumerate(TITLES)]
            return self.send(200, {"changes": changes, "shows": shows, "hasMore": False}, headers=self.quota())
        self.send(404, {"message": "not found"})

    def flixpatrol(self, path, q):
        if path.startswith("countries/"):
            return self.send(200, country(SERVICES))
        if path == "shows/top":
            return self.send(200, top_list(q.get("service", "netflix"), q.get("show_type"), True))
        self.send(404, {"detail": "not found"})


def serve(port):
    make_media()
    k = keys()
    print(f"MyBluray key: {k['mybluray']}\nFlixPatrol URL: http://localhost:{port}/fp/v2  key: {k['flixpatrol']}\n"
          f"Streaming Availability key: {k['sa']}\nServing on :{port}", flush=True)
    ThreadingHTTPServer(("127.0.0.1", port), Handler).serve_forever()


def send(url, port, mybluray, flixpatrol, sa, suffix=""):
    k = keys()
    parsed = urllib.parse.urlparse(url)
    code = urllib.parse.parse_qs(parsed.query)["code"][0]
    fields = {"code": code}
    if mybluray:
        fields["myblurayKey"] = k["mybluray"] + suffix
    if flixpatrol:
        fields["flixPatrolURL"] = f"http://localhost:{port}/fp/v2"
        fields["flixPatrolKey"] = k["flixpatrol"]
    if sa:
        fields["streamingAvailabilityKey"] = k["sa"]
    data = urllib.parse.urlencode(fields).encode()
    page = urllib.request.urlopen(urllib.request.Request(f"{parsed.scheme}://{parsed.netloc}/save", data=data), timeout=10).read().decode()
    print("sent" if "saved" in page.lower() else page[:300])


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    sub = parser.add_subparsers(dest="cmd", required=True)
    s = sub.add_parser("serve")
    s.add_argument("--port", type=int, default=8831)
    p = sub.add_parser("send")
    p.add_argument("url")
    p.add_argument("--port", type=int, default=8831)
    p.add_argument("--mybluray", action="store_true")
    p.add_argument("--flixpatrol", action="store_true")
    p.add_argument("--sa", action="store_true")
    p.add_argument("--mybluray-suffix", default="", help="appended to the MyBluray key: _down, _nocollection")
    for name in ("revoke", "unrevoke", "down", "up"):
        sub.add_parser(name)
    a = parser.parse_args()
    if a.cmd in ("revoke", "unrevoke", "down", "up"):
        keys()
        flag = os.path.join(STATE, "revoked" if a.cmd in ("revoke", "unrevoke") else "down")
        if a.cmd in ("revoke", "down"):
            open(flag, "w").close()
        elif os.path.exists(flag):
            os.remove(flag)
        print("ok:", a.cmd)
    elif a.cmd == "serve":
        serve(a.port)
    else:
        send(a.url, a.port, a.mybluray, a.flixpatrol, a.sa, a.mybluray_suffix)
