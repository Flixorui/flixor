#!/usr/bin/env python3
"""Two local stand-in Plex Media Servers in one process, for testing Flixor's
Apple TV app against several Plex servers at once without real servers,
accounts or library items.

    plex-standin.py serve [--port-a 8811] [--port-b 8812] [--media URL]
    plex-standin.py resources [--port-a 8811] [--port-b 8812]
                        prints the two servers as plex.tv's resources list
                        describes them (it prints the stand-in access tokens:
                        that is what the list is for)
    plex-standin.py check
                        starts both on free ports, calls every path below and
                        prints one line per check; exits 1 on any failure

Both servers listen on 127.0.0.1 only and always answer JSON.
  A  "Stand-in Alpha"  machineIdentifier standin-alpha  token standin-token-alpha  owned
  B  "Stand-in Beta"   machineIdentifier standin-beta   token standin-token-beta   shared
The tokens are made-up values, not secrets. Every request except /identity and
the /_ control paths must carry its server's token (query X-Plex-Token or the
header of that name), else 401. Every token a request carries must be right, so
a request built for one server and sent to the other is refused.

Fixture. Rating keys overlap between the servers on purpose (A's 101 is not
B's 101), to prove the app never mixes them up. Every file is 150 s long.
  Libraries on both: "1" Movies (movie), "2" TV Shows (show).
  A movies  101 Shared Feature (2021)  tmdb://900001 imdb://tt9000001
                plex://movie/standinshared   1080p 1920x1080 SDR  8000 kbps
            102 Alpha Only (2019)      tmdb://900002  plex://movie/standinalpha
  B movies  101 Beta Only (2020)       tmdb://900003  plex://movie/standinbeta
            102 Shared Feature (2021)  same guids as A's
                4k 3840x2160 "4K HDR10 (HEVC Main 10)"  40000 kbps
  Shared Show (tmdb://900010 tvdb://900010, plex://show/standinshared)
    A  show 201, season 1 = 211, S1E1 = 221 "Pilot", S1E2 = 222 "Second"
    B  show 301, season 1 = 311, S1E2 = 322 "Second", S1E3 = 323 "Third"
    Episode guids tvdb://9000101 / 9000102 / 9000103 (E1 / E2 / E3), the same
    on both servers, with grandparentGuid = the show's plex guid. S1E2 is the
    same quality on both (1080p, 5000 kbps): a tie for the copy ranker.
  Watch state at start
    A  101 viewOffset 30000, lastViewedAt 1790000000; 221 watched
       (viewCount 1, lastViewedAt 1790000100)
    B  102 viewOffset 60000, lastViewedAt 1790000500 (newer than A's)
    Continue Watching and On Deck follow from the state:
    A = episode 222 and Shared Feature, B = Shared Feature.
  Collections (Movies library)
    A  501 Favorites = Shared Feature + Alpha Only, 502 Alpha Picks = Alpha Only
    B  501 Favorites = Shared Feature + Beta Only
  Genres: Drama (11), Comedy (12), Action (13). Markers (with includeMarkers=1):
  episodes have an intro and credits, films have credits.
As on a real server, a list answer has Media and Part but no Stream, and has
the Guid array only when asked with includeGuids=1; /library/metadata/<key> has
both. The top-level guid (plex://…) is always there. The streams describe the
default --media file (h264, English and Spanish audio, English and French
subtitles).

Paths (GET unless noted; HEAD is answered like GET without a body)
  /identity                                   no token; the endpoint probe
  /library/sections
  /library/sections/<k>/all                   type, sort, genre, year, guid,
                                              title, includeGuids,
                                              X-Plex-Container-Start/-Size
  /library/sections/<k>/search?query=         substring of the title, any case
  /library/sections/<k>/recentlyAdded, /library/recentlyAdded
  /library/sections/<k>/genre | year | collections
  /library/collections/<key>/children
  /library/metadata/<key>                     includeMarkers=1 adds Marker
  /library/metadata/<key>/children | related  (related is always empty)
  /hubs/continueWatching/items, /library/onDeck
  /:/timeline?ratingKey=&state=&time=&duration=
  /:/scrobble?key=, /:/unscrobble?key=        a show or season key covers its episodes
  /:/progress?key=&time=&state=
  PUT /actions/removeFromContinueWatching?ratingKey=
  /library/metadata/<key>/thumb/… art/…, /library/collections/<key>/composite/…,
  /photo/:/transcode, /services/ultrablur/image
                                              a small PNG in one flat colour:
                                              blue on A, orange on B
  /services/ultrablur/colors
  /library/parts/<key>/file.mp4               302 to --media (default
                                              http://localhost:8801/media/multi.mp4,
                                              player-standin.py's file)
  /video/:/transcode/universal/decision       says "direct play"; with
                                              directPlay=0 it says "transcode",
                                              but there is no transcoder:
                                              start.m3u8 and the session
                                              playlist answer 404
  /video/:/transcode/universal/stop
Anything else answers 404 and is logged as UNKNOWN PATH, so a path the app
needs and the stand-in lacks shows up at once.

Watch state is real, in memory. A timeline or progress report sets viewOffset
and lastViewedAt (now); a position at or past 90% of the item's duration counts
as watched (viewCount + 1, viewOffset 0), as on Plex. Scrobble and unscrobble
set and clear it. A report for a rating key the server does not have answers
404 (a real server answers 200): a key sent to the wrong server stands out.

Control paths, per server, no token, not logged:
  GET  /_state        {ratingKey: {title, viewOffset, viewCount, lastViewedAt}}
                      for every film and episode (plus
                      removedFromContinueWatching: true where that was asked)
  GET  /_log          requests received, newest last:
                      {method, path (token removed), time, status[, note]}
  POST /_log/clear
  POST /_control      JSON, any subset of {"delay": seconds, "refuse": bool,
                      "down": bool}. delay sleeps before every answer except
                      control paths and /identity; refuse answers 401 wherever a
                      token is checked; down answers 503 to every non-control
                      path, /identity included. GET /_control shows them.
  POST /_guids        JSON {ratingKey: ["tmdb://603"]}: other external ids for a title, so that
                      the app finds a real film behind it
  POST /_reset        fixture state and controls back to the start

Tokens are never printed or logged by the servers. Nothing leaves this Mac.
"""
import argparse, json, re, struct, sys, threading, time, urllib.error, urllib.parse, urllib.request, zlib
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

PORT_A, PORT_B = 8811, 8812
MEDIA = "http://localhost:8801/media/multi.mp4"
DURATION_MS = 150_000
WATCHED_AT = 0.9  # of the duration, as on Plex

SERVERS = {
    "alpha": {"name": "Stand-in Alpha", "machine": "standin-alpha", "token": "standin-token-alpha",
              "owned": True, "colour": (47, 111, 237)},
    "beta": {"name": "Stand-in Beta", "machine": "standin-beta", "token": "standin-token-beta",
             "owned": False, "colour": (240, 138, 36)},
}
TOKENS = [s["token"] for s in SERVERS.values()]

SDR_1080 = {"videoResolution": "1080", "width": 1920, "height": 1080, "videoCodec": "h264", "videoProfile": "high",
            "display": "1080p (H.264)"}
SDR_720 = {"videoResolution": "720", "width": 1280, "height": 720, "videoCodec": "h264", "videoProfile": "high",
           "display": "720p (H.264)"}
UHD_HDR10 = {"videoResolution": "4k", "width": 3840, "height": 2160, "videoCodec": "hevc", "videoProfile": "main 10",
             "display": "4K HDR10 (HEVC Main 10)", "hdr": True}
GENRES = {"Drama": "11", "Comedy": "12", "Action": "13"}
LIBRARIES = [{"key": "1", "title": "Movies", "type": "movie", "agent": "tv.plex.agents.movie", "scanner": "Plex Movie"},
             {"key": "2", "title": "TV Shows", "type": "show", "agent": "tv.plex.agents.series", "scanner": "Plex TV Series"}]
TYPE_NUMBERS = {"1": "movie", "2": "show", "3": "season", "4": "episode"}
EPISODES = {1: ("Pilot", "tvdb://9000101"), 2: ("Second", "tvdb://9000102"), 3: ("Third", "tvdb://9000103")}


# MARK: fixture

def fixture(which):
    """(items by rating key, collections by rating key, starting watch state)."""
    items, collections, start = {}, {}, {}

    def movie(key, title, year, plex, guids, added, genre, video, bitrate, watch=(0, 0, None), more=()):
        # `more`: further files of the same entry (Plex's versions), as (video, bitrate).
        items[key] = {"ratingKey": key, "type": "movie", "section": "1", "title": title, "year": year,
                      "guid": f"plex://movie/{plex}", "guids": guids, "addedAt": added, "genres": [genre],
                      "video": video, "bitrate": bitrate, "more": list(more), "collections": []}
        start[key] = watch

    def show(key, season, episodes, added):
        items[key] = {"ratingKey": key, "type": "show", "section": "2", "title": "Shared Show", "year": 2022,
                      "guid": "plex://show/standinshared", "guids": ["tmdb://900010", "tvdb://900010"],
                      "addedAt": added, "genres": ["Drama"], "children": [season], "collections": []}
        items[season] = {"ratingKey": season, "type": "season", "section": "2", "title": "Season 1", "index": 1,
                         "guid": "plex://season/standinshared-s1", "guids": [], "addedAt": added + 1,
                         "parent": key, "children": [e[0] for e in episodes], "genres": [], "collections": []}
        for ep_key, number, watch in episodes:
            title, tvdb = EPISODES[number]
            items[ep_key] = {"ratingKey": ep_key, "type": "episode", "section": "2", "title": title, "year": 2022,
                             "index": number, "guid": f"plex://episode/standinshared-s1e{number}", "guids": [tvdb],
                             "addedAt": added + 1 + number, "parent": season, "grandparent": key, "genres": [],
                             "video": SDR_1080, "bitrate": 5000, "collections": []}
            start[ep_key] = watch

    def collection(key, title, children, added):
        collections[key] = {"ratingKey": key, "title": title, "section": "1", "children": children, "addedAt": added}
        for child in children:
            items[child]["collections"].append(title)

    shared = ["tmdb://900001", "imdb://tt9000001"]
    if which == "alpha":
        movie("101", "Shared Feature", 2021, "standinshared", shared, 1789000100, "Drama", SDR_1080, 8000,
              watch=(30000, 0, 1790000000))
        movie("102", "Alpha Only", 2019, "standinalpha", ["tmdb://900002"], 1789000200, "Comedy", SDR_1080, 6000)
        show("201", "211", [("221", 1, (0, 1, 1790000100)), ("222", 2, (0, 0, None))], 1789000300)
        collection("501", "Favorites", ["101", "102"], 1789000400)
        collection("502", "Alpha Picks", ["102"], 1789000410)
    else:
        # Two files in one entry, the better one second.
        movie("101", "Beta Only", 2020, "standinbeta", ["tmdb://900003"], 1789000150, "Action", SDR_720, 4000,
              more=[(SDR_1080, 9000)])
        movie("102", "Shared Feature", 2021, "standinshared", shared, 1789000250, "Drama", UHD_HDR10, 40000,
              watch=(60000, 0, 1790000500))
        show("301", "311", [("322", 2, (0, 0, None)), ("323", 3, (0, 0, None))], 1789000350)
        collection("501", "Favorites", ["102", "101"], 1789000450)
    return items, collections, start


def png(width, height, rgb):
    def chunk(tag, data):
        return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", zlib.crc32(tag + data) & 0xFFFFFFFF)
    rows = (b"\x00" + bytes(rgb) * width) * height
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(rows, 9)) + chunk(b"IEND", b""))


def without_tokens(text):
    """A request path that is safe to log or print."""
    parts = urllib.parse.urlsplit(text)
    kept = [p for p in parts.query.split("&") if p and not p.lower().startswith("x-plex-token=")]
    text = parts.path + ("?" + "&".join(kept) if kept else "")
    # A token inside another parameter (an image address handed to the transcoder).
    text = re.sub(r"(?i)(x-plex-token(?:=|%3D))[^&%\s]+", "\\1…", text)
    for token in TOKENS:
        text = text.replace(token, "…")
    return text


# MARK: one server

class StandIn:
    def __init__(self, which, port, media=MEDIA, quiet=False):
        self.which = which
        self.cfg = SERVERS[which]
        self.media_url = media
        self.quiet = quiet
        self.items, self.collections, self.start = fixture(which)
        self.lock = threading.RLock()
        self.log = []
        self.images = {}
        self.reset()
        self.httpd = ThreadingHTTPServer(("127.0.0.1", port), handler_for(self))
        self.port = self.httpd.server_address[1]
        self.base = f"http://127.0.0.1:{self.port}"

    def serve_in_background(self):
        threading.Thread(target=self.httpd.serve_forever, daemon=True).start()

    def stop(self):
        self.httpd.shutdown()
        self.httpd.server_close()

    def reset(self):
        with self.lock:
            self.watch = {key: {"viewOffset": offset, "viewCount": count, "lastViewedAt": seen, "past": False}
                          for key, (offset, count, seen) in self.start.items()}
            self.hidden = set()
            self.controls = {"delay": 0, "refuse": False, "down": False}
            self.renamed = {}

    # Watch state

    def leaves(self, key):
        """The films and episodes at or below a rating key."""
        item = self.items.get(key)
        if not item:
            return []
        if item["type"] in ("movie", "episode"):
            return [key]
        if item["type"] == "season":
            return list(item["children"])
        return [episode for season in item["children"] for episode in self.items[season]["children"]]

    def report(self, key, ms):
        """A timeline or progress report: the position, and watched past 90%."""
        state = self.watch[key]
        state["lastViewedAt"] = int(time.time())
        self.hidden.discard(key)
        if ms >= WATCHED_AT * DURATION_MS:
            if not state["past"]:
                state["viewCount"] += 1
            state["past"] = True
            state["viewOffset"] = 0
        else:
            state["past"] = False
            state["viewOffset"] = max(0, ms)

    def scrobble(self, key):
        for leaf in self.leaves(key):
            state = self.watch[leaf]
            state.update(viewCount=state["viewCount"] + 1, viewOffset=0, lastViewedAt=int(time.time()), past=False)
            self.hidden.discard(leaf)

    def unscrobble(self, key):
        for leaf in self.leaves(key):
            self.watch[leaf].update(viewCount=0, viewOffset=0, lastViewedAt=None, past=False)
            self.hidden.discard(leaf)

    def next_up(self, show):
        """(time of the activity, episode key) for a show's On Deck episode, or None:
        the episode in progress, else the first unwatched one after the last watched."""
        episodes = self.leaves(show)
        started = [e for e in episodes if self.watch[e]["viewOffset"] > 0]
        if started:
            best = max(started, key=lambda e: self.watch[e]["lastViewedAt"] or 0)
            return (self.watch[best]["lastViewedAt"] or 0, best)
        watched = [e for e in episodes if self.watch[e]["viewCount"] > 0]
        if not watched:
            return None
        last = max(watched, key=lambda e: (self.watch[e]["lastViewedAt"] or 0, episodes.index(e)))
        for episode in episodes[episodes.index(last) + 1:]:
            if self.watch[episode]["viewCount"] == 0:
                return (self.watch[last]["lastViewedAt"] or 0, episode)
        return None

    def continue_watching(self):
        """Films in progress and each show's next episode, most recent activity first."""
        rows = []
        for key, item in self.items.items():
            if item["type"] == "movie" and self.watch[key]["viewOffset"] > 0:
                rows.append((self.watch[key]["lastViewedAt"] or 0, key))
            elif item["type"] == "show":
                row = self.next_up(key)
                if row:
                    rows.append(row)
        rows.sort(key=lambda row: -row[0])
        return [self.items[key] for _, key in rows if key not in self.hidden]

    def state_summary(self):
        out = {}
        for key, state in self.watch.items():
            out[key] = {"title": self.items[key]["title"], "viewOffset": state["viewOffset"],
                        "viewCount": state["viewCount"], "lastViewedAt": state["lastViewedAt"]}
            if key in self.hidden:
                out[key]["removedFromContinueWatching"] = True
        return out

    # JSON

    def media_json(self, item, streams):
        """One Media per file of the entry. A further file's part id is <rating key><two-digit place>."""
        files = [(item["video"], item["bitrate"])] + list(item.get("more") or [])
        rating_key = int(item["ratingKey"])
        return [self.file_json(item, video, bitrate, rating_key if place == 0 else rating_key * 100 + place, streams)
                for place, (video, bitrate) in enumerate(files)]

    def part_exists(self, part):
        """A part id this server serves: a rating key, or a further file of one."""
        if part in self.watch:
            return True
        owner, place = part[:-2], int(part[-2:] or 0) if len(part) > 2 else 0
        return owner in self.watch and 0 < place <= len(self.items[owner].get("more") or [])

    def file_json(self, item, video, bitrate, key, streams):
        part = {"id": key, "key": f"/library/parts/{key}/file.mp4", "duration": DURATION_MS,
                "file": f"/standin/{self.which}/{item['title']}.mp4", "size": bitrate * 125 * (DURATION_MS // 1000),
                "container": "mp4", "videoProfile": video["videoProfile"], "audioProfile": "lc"}
        if streams:
            picture = {"id": key * 10 + 1, "streamType": 1, "default": True, "codec": video["videoCodec"], "index": 0,
                       "bitrate": bitrate - 128, "width": video["width"], "height": video["height"],
                       "frameRate": 24.0, "profile": video["videoProfile"], "displayTitle": video["display"],
                       "extendedDisplayTitle": video["display"]}
            if video.get("hdr"):
                picture.update(bitDepth=10, colorPrimaries="bt2020", colorTrc="smpte2084", colorSpace="bt2020nc")
            part["Stream"] = [
                picture,
                {"id": key * 10 + 2, "streamType": 2, "selected": True, "default": True, "codec": "aac", "index": 1,
                 "channels": 2, "bitrate": 64, "language": "English", "languageTag": "en", "languageCode": "eng",
                 "title": "English", "displayTitle": "English (AAC Stereo)"},
                {"id": key * 10 + 3, "streamType": 2, "codec": "aac", "index": 2, "channels": 2, "bitrate": 64,
                 "language": "Spanish", "languageTag": "es", "languageCode": "spa", "title": "Spanish",
                 "displayTitle": "Spanish (AAC Stereo)"},
                {"id": key * 10 + 4, "streamType": 3, "codec": "mov_text", "index": 3, "language": "English",
                 "languageTag": "en", "languageCode": "eng", "title": "English", "displayTitle": "English (MOV_TEXT)"},
                {"id": key * 10 + 5, "streamType": 3, "codec": "mov_text", "index": 4, "language": "French",
                 "languageTag": "fr", "languageCode": "fra", "title": "French", "displayTitle": "French (MOV_TEXT)"},
            ]
        return {"id": 1000 + key, "duration": DURATION_MS, "bitrate": bitrate, "width": video["width"],
                "height": video["height"], "aspectRatio": 1.78, "audioChannels": 2, "audioCodec": "aac",
                "videoCodec": video["videoCodec"], "videoResolution": video["videoResolution"], "container": "mp4",
                "videoFrameRate": "24p", "audioProfile": "lc", "videoProfile": video["videoProfile"], "Part": [part]}

    def render(self, item, detail=False, guids=False, markers=False):
        """One item as Plex's JSON. `detail`: the answer of /library/metadata/<key>."""
        key, kind = item["ratingKey"], item["type"]
        section = next(lib for lib in LIBRARIES if lib["key"] == item["section"])
        path = f"/library/metadata/{key}"
        out = {"ratingKey": key, "key": path if kind in ("movie", "episode") else path + "/children",
               "guid": item["guid"], "type": kind, "title": item["title"],
               "librarySectionID": int(section["key"]), "librarySectionTitle": section["title"],
               "librarySectionKey": f"/library/sections/{section['key']}",
               "summary": f"{item['title']} on {self.cfg['name']} (a stand-in title for testing).",
               "thumb": f"{path}/thumb/1", "art": f"{path}/art/1", "addedAt": item["addedAt"],
               "updatedAt": item["addedAt"]}
        if "year" in item:
            out.update(year=item["year"], originallyAvailableAt=f"{item['year']}-03-01")
        if "index" in item:
            out["index"] = item["index"]
        if kind in ("movie", "show"):
            out.update(contentRating="PG", studio="Stand-in Pictures", rating=7.4, audienceRating=8.1)
        if kind in ("movie", "episode"):
            state = self.watch[key]
            out["duration"] = DURATION_MS
            out["Media"] = self.media_json(item, streams=detail)
            for field in ("viewOffset", "viewCount", "lastViewedAt"):
                if state[field]:
                    out[field] = state[field]
            if markers:
                credits = {"id": int(key) * 10 + 2, "type": "credits", "final": True,
                           "startTimeOffset": 135000, "endTimeOffset": DURATION_MS}
                intro = {"id": int(key) * 10 + 1, "type": "intro", "startTimeOffset": 5000, "endTimeOffset": 20000}
                out["Marker"] = [intro, credits] if kind == "episode" else [credits]
        else:
            leaves = self.leaves(key)
            seen = [self.watch[e]["lastViewedAt"] for e in leaves if self.watch[e]["lastViewedAt"]]
            out.update(leafCount=len(leaves), viewedLeafCount=sum(1 for e in leaves if self.watch[e]["viewCount"] > 0))
            if kind == "show":
                out["childCount"] = len(item["children"])
            if seen:
                out["lastViewedAt"] = max(seen)
        if kind == "season":
            show = self.items[item["parent"]]
            out.update(parentRatingKey=show["ratingKey"], parentKey=f"/library/metadata/{show['ratingKey']}",
                       parentGuid=show["guid"], parentTitle=show["title"], parentIndex=1,
                       parentThumb=f"/library/metadata/{show['ratingKey']}/thumb/1",
                       art=f"/library/metadata/{show['ratingKey']}/art/1")
        if kind == "episode":
            season, show = self.items[item["parent"]], self.items[item["grandparent"]]
            out.update(parentRatingKey=season["ratingKey"], grandparentRatingKey=show["ratingKey"],
                       parentKey=f"/library/metadata/{season['ratingKey']}",
                       grandparentKey=f"/library/metadata/{show['ratingKey']}",
                       parentGuid=season["guid"], grandparentGuid=show["guid"],
                       parentTitle=season["title"], grandparentTitle=show["title"],
                       parentIndex=season["index"], contentRating="PG",
                       parentThumb=f"/library/metadata/{season['ratingKey']}/thumb/1",
                       grandparentThumb=f"/library/metadata/{show['ratingKey']}/thumb/1",
                       grandparentArt=f"/library/metadata/{show['ratingKey']}/art/1",
                       art=f"/library/metadata/{show['ratingKey']}/art/1")
        if item["genres"]:
            out["Genre"] = [{"tag": genre} for genre in item["genres"]]
        if item["collections"]:
            out["Collection"] = [{"tag": title} for title in item["collections"]]
        if (detail or guids) and item["guids"]:
            out["Guid"] = [{"id": guid} for guid in self.renamed.get(item["ratingKey"], item["guids"])]
        if detail and kind in ("movie", "show"):
            out["Rating"] = [{"image": "imdb://image.rating", "value": 7.4, "type": "audience"}]
            out["Role"] = [{"tag": "Stand-in Actor"}, {"tag": "Another Stand-in"}]
        return out

    def render_collection(self, collection):
        key = collection["ratingKey"]
        years = [str(self.items[child]["year"]) for child in collection["children"]]
        # minYear / maxYear as strings: the app's decoder takes a string or a number.
        return {"ratingKey": key, "key": f"/library/collections/{key}/children",
                "guid": f"collection://standin-{self.which}-{key}", "type": "collection", "subtype": "movie",
                "title": collection["title"], "summary": "", "thumb": f"/library/collections/{key}/composite/1",
                "childCount": len(collection["children"]), "minYear": min(years), "maxYear": max(years),
                "addedAt": collection["addedAt"], "librarySectionID": int(collection["section"])}

    def image(self, width, height):
        size = (max(1, width), max(1, height))
        if size not in self.images:
            self.images[size] = png(size[0], size[1], self.cfg["colour"])
        return self.images[size]

    def blur_colours(self):
        r, g, b = self.cfg["colour"]
        shade = lambda f: "%02x%02x%02x" % (int(r * f), int(g * f), int(b * f))
        return {"topLeft": shade(0.5), "topRight": shade(0.35), "bottomRight": shade(0.2), "bottomLeft": shade(0.3)}


# MARK: HTTP

def matches_guid(item, wanted):
    """`guid=` as the app sends it: an external id (tmdb://…, also the legacy agent
    form with ?lang=) or the plex:// guid."""
    wanted = wanted.strip().split("?")[0].lower()
    for old, new in (("com.plexapp.agents.themoviedb://", "tmdb://"), ("com.plexapp.agents.imdb://", "imdb://"),
                     ("com.plexapp.agents.thetvdb://", "tvdb://")):
        if wanted.startswith(old):
            wanted = new + wanted[len(old):]
    return wanted in [g.lower() for g in item["guids"] + [item["guid"]]]


def handler_for(server):
    items, collections = server.items, server.collections

    def page(rows, start=0, size=None, **extra):
        total = len(rows)
        rows = rows[start:] if size is None else rows[start:start + size]
        return {"MediaContainer": {"size": len(rows), "totalSize": total, "offset": start, **extra, "Metadata": rows}}

    def section_items(section, kind):
        return [item for item in items.values() if item["section"] == section and item["type"] == kind]

    class Handler(BaseHTTPRequestHandler):
        protocol_version = "HTTP/1.1"
        server_version = "PlexStandIn/1.0"

        def log_message(self, fmt, *args):
            pass

        # Answers: (status, body, content type, extra headers, note for the log)

        def json(self, value, status=200):
            return (status, json.dumps(value).encode(), "application/json", {}, None)

        def error(self, status, text, note=None):
            body = f"<html><head><title>{text}</title></head><body><h1>{status} {text}</h1></body></html>".encode()
            return (status, body, "text/html", {}, note)

        def picture(self, width, height):
            return (200, server.image(width, height), "image/png", {"Cache-Control": "no-cache"}, None)

        def number(self, name, default=None):
            value = self.query.get(name, [None])[0] or self.headers.get(name)
            try:
                return int(float(value))
            except (TypeError, ValueError):
                return default

        def param(self, name, default=None):
            return self.query.get(name, [default])[0]

        def listing(self, rows, guids=None):
            guids = self.param("includeGuids") == "1" if guids is None else guids
            return self.json(page([server.render(item, guids=guids) for item in rows],
                                  start=self.number("X-Plex-Container-Start", 0) or 0,
                                  size=self.number("X-Plex-Container-Size")))

        def token_ok(self):
            sent = list(self.query.get("X-Plex-Token", []))
            if self.headers.get("X-Plex-Token") is not None:
                sent.append(self.headers.get("X-Plex-Token"))
            return bool(sent) and all(token == server.cfg["token"] for token in sent)

        # Entry

        def handle_request(self):
            length = int(self.headers.get("Content-Length") or 0)
            body = self.rfile.read(length) if length else b""
            parsed = urllib.parse.urlsplit(self.path)
            self.route = urllib.parse.unquote(parsed.path)
            self.query = urllib.parse.parse_qs(parsed.query, keep_blank_values=True)
            method = "GET" if self.command == "HEAD" else self.command
            if self.route.startswith("/_"):
                return self.respond(self.control(method, body))
            try:
                answer = self.answer(method)
            except Exception as problem:  # a fault in the stand-in itself: say so instead of dropping the connection
                answer = self.error(500, "Internal Server Error", f"STAND-IN FAULT {type(problem).__name__}: {problem}")
            status, note = answer[0], answer[4]
            path = without_tokens(self.path)
            with server.lock:
                entry = {"method": self.command, "path": path, "time": round(time.time(), 3), "status": status}
                if note:
                    entry["note"] = note
                server.log.append(entry)
                del server.log[:-5000]
            if not server.quiet:
                print(f"{time.strftime('%H:%M:%S')} [{server.which}] {status} {self.command} {path}"
                      + (f"   <-- {note}" if note else ""), flush=True)
            self.respond(answer)

        do_GET = do_HEAD = do_POST = do_PUT = do_DELETE = handle_request

        def respond(self, answer):
            status, body, ctype, extra, _ = answer
            self.send_response(status)
            self.send_header("Content-Type", ctype)
            self.send_header("Content-Length", str(len(body)))
            self.send_header("X-Plex-Protocol", "1.0")
            for name, value in extra.items():
                self.send_header(name, value)
            self.end_headers()
            if self.command != "HEAD":
                try:
                    self.wfile.write(body)
                except (BrokenPipeError, ConnectionResetError):
                    pass

        def control(self, method, body):
            route = self.route
            with server.lock:
                if (method, route) == ("GET", "/_state"):
                    return self.json(server.state_summary())
                if (method, route) == ("GET", "/_log"):
                    return self.json(list(server.log))
                if (method, route) == ("POST", "/_log/clear"):
                    count = len(server.log)
                    server.log.clear()
                    return self.json({"cleared": count})
                if (method, route) == ("GET", "/_control"):
                    return self.json(server.controls)
                if (method, route) == ("POST", "/_guids"):
                    server.renamed.update(json.loads(body or b"{}"))
                    return self.json(server.renamed)
                if (method, route) == ("POST", "/_reset"):
                    server.reset()
                    return self.json({"reset": True, "controls": server.controls})
                if (method, route) == ("POST", "/_control"):
                    try:
                        wanted = json.loads(body or b"{}")
                        assert isinstance(wanted, dict), "the body must be a JSON object"
                        for name, value in wanted.items():
                            assert name in server.controls, f"unknown control {name!r} (delay, refuse, down)"
                            if name == "delay":
                                assert isinstance(value, (int, float)) and not isinstance(value, bool) \
                                    and 0 <= value <= 300, "delay is seconds, 0 to 300"
                            else:
                                assert isinstance(value, bool), f"{name} is true or false"
                    except (ValueError, AssertionError) as problem:
                        return self.json({"error": str(problem)}, status=400)
                    server.controls.update(wanted)
                    return self.json(server.controls)
            return self.error(404, "Not Found")

        def answer(self, method):
            route = self.route
            controls = dict(server.controls)
            if controls["delay"] and route != "/identity":
                time.sleep(controls["delay"])
            if controls["down"]:
                return self.error(503, "Service Unavailable", "down")
            if route == "/identity":
                if method != "GET":
                    return self.unknown()
                return self.json({"MediaContainer": {"size": 0, "claimed": True, "version": "1.41.0.0000-standin",
                                                     "machineIdentifier": server.cfg["machine"]}})
            if controls["refuse"]:
                return self.error(401, "Unauthorized", "refuse")
            if not self.token_ok():
                return self.error(401, "Unauthorized", "wrong or missing token")
            with server.lock:
                return self.plex(method, route)

        def unknown(self):
            return self.error(404, "Not Found", "UNKNOWN PATH (not served by the stand-in)")

        def missing(self, what):
            return self.error(404, "Not Found", f"{what} is not on this server")

        def plex(self, method, route):
            # Watch state: Plex takes these with any method; the app sends GET.
            if route in ("/:/timeline", "/:/scrobble", "/:/unscrobble", "/:/progress"):
                key = self.param("ratingKey") if route == "/:/timeline" else self.param("key")
                key = (key or "").rsplit("/", 1)[-1]
                if key not in items:
                    return self.missing(f"rating key {key or '(none)'}")
                if route == "/:/scrobble":
                    server.scrobble(key)
                elif route == "/:/unscrobble":
                    server.unscrobble(key)
                else:
                    if key not in server.watch:
                        return self.error(400, "Bad Request", "a position needs a film or an episode")
                    ms = self.number("time")
                    if ms is None:
                        return self.error(400, "Bad Request", "time is missing")
                    server.report(key, ms)
                return self.json({"MediaContainer": {"size": 0}})

            if route == "/actions/removeFromContinueWatching":
                if method != "PUT":
                    return self.unknown()
                key = self.param("ratingKey") or ""
                if key not in server.watch:
                    return self.missing(f"rating key {key or '(none)'}")
                server.hidden.add(key)
                return self.json({"MediaContainer": {"size": 0}})

            if method != "GET":
                return self.unknown()

            if route == "/library/sections":
                rows = [{**lib, "uuid": f"{server.cfg['machine']}-library-{lib['key']}", "language": "en-US",
                         "art": "/:/resources/movie-fanart.jpg", "thumb": "/:/resources/movie.png"}
                        for lib in LIBRARIES]
                return self.json({"MediaContainer": {"size": len(rows), "title1": "Plex Library", "Directory": rows}})

            found = re.fullmatch(r"/library/sections/([^/]+)/(all|search|recentlyAdded|genre|year|collections)", route)
            if found:
                library = next((lib for lib in LIBRARIES if lib["key"] == found.group(1)), None)
                if not library:
                    return self.missing(f"library {found.group(1)}")
                return self.section(library, found.group(2))

            if route == "/library/recentlyAdded":
                rows = [item for item in items.values() if item["type"] in ("movie", "show")]
                return self.listing(sorted(rows, key=lambda item: -item["addedAt"]))
            if route in ("/library/onDeck", "/hubs/continueWatching/items"):
                return self.listing(server.continue_watching())

            found = re.fullmatch(r"/library/collections/(\d+)/children", route)
            if found:
                collection = collections.get(found.group(1))
                if not collection:
                    return self.missing(f"collection {found.group(1)}")
                return self.listing([items[key] for key in collection["children"]])

            found = re.fullmatch(r"/library/(metadata|collections)/(\d+)/(thumb|art|poster|banner|composite|clearLogo|squareArt)(/[^/]*)?", route)
            if found:
                item = items.get(found.group(2)) if found.group(1) == "metadata" else None
                wide = found.group(3) in ("art", "banner") or (item and item["type"] == "episode")
                return self.picture(160, 90) if wide else self.picture(60, 90)
            if route in ("/photo/:/transcode", "/services/ultrablur/image"):
                width, height = self.number("width", 160) or 160, self.number("height", 90) or 90
                scale = min(1, 160 / max(width, height))
                return self.picture(int(width * scale), int(height * scale))
            if route == "/services/ultrablur/colors":
                return self.json({"MediaContainer": {"size": 1, "UltraBlurColors": [server.blur_colours()]}})

            found = re.fullmatch(r"/library/metadata/(\d+)(/children|/related)?", route)
            if found:
                item = items.get(found.group(1))
                if not item:
                    return self.missing(f"rating key {found.group(1)}")
                if found.group(2) == "/related":
                    return self.json({"MediaContainer": {"size": 0, "Hub": [], "Metadata": []}})
                if found.group(2) == "/children":
                    if "children" not in item:
                        return self.listing([])
                    return self.listing([items[key] for key in item["children"]])
                row = server.render(item, detail=True, markers=self.param("includeMarkers") == "1")
                return self.json({"MediaContainer": {"size": 1, "librarySectionID": int(item["section"]),
                                                     "Metadata": [row]}})

            found = re.fullmatch(r"/library/parts/(\d+)/(?:\d+/)?file\.\w+", route)
            if found:
                if not server.part_exists(found.group(1)):
                    return self.missing(f"part {found.group(1)}")
                return (302, b"", "text/plain", {"Location": server.media_url}, "to --media")

            if route == "/video/:/transcode/universal/decision":
                key = (self.param("path") or "").rsplit("/", 1)[-1]
                if key not in server.watch:
                    return self.missing(f"rating key {key or '(none)'}")
                row = server.render(items[key], detail=True)
                # As on a real server: the answer holds the file that was asked for, marked selected.
                place = self.number("mediaIndex", 0)
                if not 0 <= place < len(row["Media"]):
                    return self.error(400, "mediaIndex out of range")
                row["Media"] = [dict(row["Media"][place], selected=True)]
                part = row["Media"][0]["Part"][0]
                if self.param("directPlay") == "0":
                    part["decision"] = "transcode"
                    row["Media"][0]["protocol"] = self.param("protocol") or "hls"
                    for stream in part["Stream"][:2]:
                        stream.update(decision="copy" if self.param("directStream") != "0" else "transcode",
                                      location="direct")
                    codes = {"generalDecisionCode": 1001, "generalDecisionText": "Direct play not available; Conversion OK.",
                             "directPlayDecisionCode": 3000, "directPlayDecisionText": "App cannot direct play this item. Direct play is disabled.",
                             "transcodeDecisionCode": 1001, "transcodeDecisionText": "Direct play not available; Conversion OK."}
                    note = "transcode asked: the stand-in has no transcoder"
                else:
                    part["decision"] = "directplay"
                    codes = {"generalDecisionCode": 1000, "generalDecisionText": "Direct play OK.",
                             "directPlayDecisionCode": 1000, "directPlayDecisionText": "Direct play OK."}
                    note = None
                answer = self.json({"MediaContainer": {"size": 1, **codes, "Metadata": [row]}})
                return answer[:4] + (note,)
            if route == "/video/:/transcode/universal/stop":
                return (200, b"", "text/plain", {}, None)
            if route.startswith("/video/:/transcode/universal/"):
                return self.error(404, "Not Found", "the stand-in has no transcoder: direct play only")

            return self.unknown()

        def section(self, library, what):
            section = library["key"]
            if what == "collections":
                rows = [server.render_collection(c) for c in collections.values() if c["section"] == section]
                return self.json({"MediaContainer": {"size": len(rows), "Metadata": rows}})
            if what in ("genre", "year"):
                own = section_items(section, library["type"])
                if what == "genre":
                    names = sorted({genre for item in own for genre in item["genres"]})
                    rows = [{"key": GENRES[name], "title": name,
                             "fastKey": f"/library/sections/{section}/all?genre={GENRES[name]}"} for name in names]
                else:
                    years = sorted({item["year"] for item in own}, reverse=True)
                    rows = [{"key": str(year), "title": str(year),
                             "fastKey": f"/library/sections/{section}/all?year={year}"} for year in years]
                return self.json({"MediaContainer": {"size": len(rows), "Directory": rows}})
            if what == "recentlyAdded":
                return self.listing(sorted(section_items(section, library["type"]), key=lambda item: -item["addedAt"]))

            kind = TYPE_NUMBERS.get(self.param("type") or "", library["type"])
            rows = section_items(section, kind)
            if what == "search":
                wanted = (self.param("query") or "").strip().lower()
                return self.listing([item for item in rows if wanted and wanted in item["title"].lower()])
            # all
            if self.param("guid") is not None:
                rows = [item for item in rows if matches_guid(item, self.param("guid"))]
            if self.param("title") is not None:
                rows = [item for item in rows if self.param("title").strip().lower() in item["title"].lower()]
            if self.param("genre") is not None:
                names = [name for name, key in GENRES.items() if key in self.param("genre").split(",")]
                rows = [item for item in rows if set(names) & set(item["genres"])]
            if self.param("year") is not None:
                rows = [item for item in rows if str(item.get("year")) in self.param("year").split(",")]
            field, _, direction = (self.param("sort") or "titleSort").partition(":")

            def order(item):
                if field in ("addedAt", "updatedAt"):
                    return item["addedAt"]
                if field in ("year", "originallyAvailableAt"):
                    return item.get("year", 0)
                if field == "lastViewedAt":
                    return max([server.watch[e]["lastViewedAt"] or 0 for e in server.leaves(item["ratingKey"])] or [0])
                if field == "index":
                    return item.get("index", 0)
                return item["title"].lower()
            return self.listing(sorted(rows, key=order, reverse=direction == "desc"))

    return Handler


# MARK: commands

def resources(port_a, port_b):
    """The two servers as plex.tv's /api/v2/resources lists them. `id` repeats
    clientIdentifier so one entry decodes as PlexResource and as PlexServerResource."""
    out = []
    for which, port in (("alpha", port_a), ("beta", port_b)):
        cfg = SERVERS[which]
        out.append({
            "name": cfg["name"], "product": "Plex Media Server", "productVersion": "1.41.0.0000-standin",
            "platform": "MacOSX", "platformVersion": "15.0", "device": "Mac",
            "id": cfg["machine"], "clientIdentifier": cfg["machine"],
            "createdAt": "2026-01-01T00:00:00Z", "lastSeenAt": "2026-12-01T00:00:00Z",
            "provides": "server", "owned": cfg["owned"], "accessToken": cfg["token"],
            "publicAddress": "127.0.0.1", "httpsRequired": False, "synced": False, "relay": False,
            "dnsRebindingProtection": False, "natLoopbackSupported": False, "publicAddressMatches": True,
            "presence": True,
            "connections": [{"protocol": "http", "address": "127.0.0.1", "port": port,
                             "uri": f"http://127.0.0.1:{port}", "local": True, "relay": False, "IPv6": False}],
        })
    return out


def serve(port_a, port_b, media):
    servers = []
    for which, port in (("alpha", port_a), ("beta", port_b)):
        try:
            servers.append(StandIn(which, port, media))
        except OSError as problem:
            print(f"port {port} is taken ({problem.strerror}): {SERVERS[which]['name']} not started; "
                  "stop what is using it or pass another port", flush=True)
            for started in servers:
                started.httpd.server_close()
            return 1
    for server in servers:
        print(f"{server.cfg['name']} on {server.base}  machineIdentifier {server.cfg['machine']}", flush=True)
        server.serve_in_background()
    print(f"parts redirect to {media}; state at /_state, requests at /_log", flush=True)
    try:
        while True:
            time.sleep(3600)
    except KeyboardInterrupt:
        pass
    for server in servers:
        server.stop()
    return 0


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *args, **kwargs):
        return None


def check():
    a, b = StandIn("alpha", 0, quiet=True), StandIn("beta", 0, quiet=True)
    for server in (a, b):
        server.serve_in_background()
    opener = urllib.request.build_opener(NoRedirect)
    failures = []

    class Reply:
        def __init__(self, status, body, headers):
            self.status, self.body, self.headers = status, body, headers
            try:
                self.data = json.loads(body)
            except ValueError:
                self.data = None

        @property
        def container(self):
            return (self.data or {}).get("MediaContainer", {})

        @property
        def rows(self):
            return self.container.get("Metadata") or []

        @property
        def keys(self):
            return [row.get("ratingKey") for row in self.rows]

    def call(server, path, token="own", method="GET", body=None, header=False):
        """`token`: "own", None (send none) or a literal one; `header`: send it as a header."""
        token = server.cfg["token"] if token == "own" else token
        headers = {"Accept": "application/json"}
        url = server.base + path
        if token and header:
            headers["X-Plex-Token"] = token
        elif token:
            url += ("&" if "?" in path else "?") + "X-Plex-Token=" + urllib.parse.quote(token)
        data = json.dumps(body).encode() if isinstance(body, (dict, list)) else body
        if data is None and method in ("POST", "PUT"):
            data = b""
        request = urllib.request.Request(url, data=data, method=method, headers=headers)
        try:
            with opener.open(request, timeout=20) as response:
                return Reply(response.status, response.read(), response.headers)
        except urllib.error.HTTPError as response:
            return Reply(response.code, response.read(), response.headers)
        except (urllib.error.URLError, OSError) as problem:
            return Reply(0, str(problem).encode(), {})

    def expect(name, ok, detail=""):
        if not ok:
            failures.append(name)
        print(f"{'ok  ' if ok else 'FAIL'}  {name}" + (f"  [{detail}]" if detail and not ok else ""), flush=True)

    def has(rows, *fields):
        return bool(rows) and all(field in row for row in rows for field in fields)

    def state(server):
        return call(server, "/_state", token=None).data

    A, B = "A", "B"
    is_png = lambda reply: reply.status == 200 and reply.body[:8] == b"\x89PNG\r\n\x1a\n" \
        and reply.headers.get("Content-Type") == "image/png"

    # Identity and tokens
    for label, server in ((A, a), (B, b)):
        r = call(server, "/identity", token=None)
        expect(f"{label} GET /identity (no token) 200 with machineIdentifier",
               r.status == 200 and r.container.get("machineIdentifier") == server.cfg["machine"], r.status)
    expect("A no token -> 401", call(a, "/library/sections", token=None).status == 401)
    expect("A wrong token -> 401", call(a, "/library/sections", token="nope").status == 401)
    expect("A with B's token -> 401", call(a, "/library/sections", token=b.cfg["token"]).status == 401)
    expect("B with A's token (header) -> 401", call(b, "/library/sections", token=a.cfg["token"], header=True).status == 401)
    expect("A token in the header -> 200", call(a, "/library/sections", header=True).status == 200)
    expect("A wrong token on artwork -> 401", call(a, "/library/metadata/101/thumb/1", token="nope").status == 401)

    # Libraries
    for label, server in ((A, a), (B, b)):
        r = call(server, "/library/sections")
        rows = r.container.get("Directory") or []
        expect(f"{label} GET /library/sections: Directory of 2 with key/title/type/uuid/agent/scanner",
               r.status == 200 and [(d["key"], d["type"]) for d in rows] == [("1", "movie"), ("2", "show")]
               and has(rows, "key", "title", "type", "uuid", "agent", "scanner"), r.status)

    r = call(a, "/library/sections/1/all")
    expect("A GET /library/sections/1/all: size/totalSize/offset, films by title",
           r.status == 200 and r.container.get("size") == 2 and r.container.get("totalSize") == 2
           and r.container.get("offset") == 0 and [row["title"] for row in r.rows] == ["Alpha Only", "Shared Feature"], r.body[:200])
    expect("A list items: ratingKey/key/type/title/guid/year/thumb/art/duration/addedAt, Media.Part.key, no Guid, no Stream",
           has(r.rows, "ratingKey", "key", "type", "title", "guid", "year", "thumb", "art", "duration", "addedAt", "Media")
           and all(isinstance(row["ratingKey"], str) and "Guid" not in row
                   and row["Media"][0]["Part"][0]["key"] == f"/library/parts/{row['ratingKey']}/file.mp4"
                   and "Stream" not in row["Media"][0]["Part"][0] for row in r.rows))
    r = call(a, "/library/sections/1/all?includeGuids=1&includeEditions=1")
    expect("A /all?includeGuids=1: Guid [{id}]",
           {g["id"] for row in r.rows if row["ratingKey"] == "101" for g in row.get("Guid", [])} == {"tmdb://900001", "imdb://tt9000001"})
    r = call(a, "/library/sections/1/all?X-Plex-Container-Start=1&X-Plex-Container-Size=1")
    expect("A /all paged (start 1, size 1): size 1, totalSize 2, offset 1",
           (r.container.get("size"), r.container.get("totalSize"), r.container.get("offset")) == (1, 2, 1) and r.keys == ["101"])
    expect("A /all?sort=addedAt:desc", call(a, "/library/sections/1/all?sort=addedAt:desc").keys == ["102", "101"])
    expect("A /all?type=1&genre=12 (Comedy) -> Alpha Only", call(a, "/library/sections/1/all?type=1&genre=12").keys == ["102"])
    expect("A /all?title=shared (search fallback) -> 101", call(a, "/library/sections/1/all?title=shared").keys == ["101"])
    r = call(a, "/library/sections/2/all")
    expect("A GET /library/sections/2/all: the show with leafCount/viewedLeafCount",
           r.keys == ["201"] and r.rows[0]["type"] == "show" and r.rows[0].get("leafCount") == 2
           and r.rows[0].get("viewedLeafCount") == 1 and r.rows[0]["guid"] == "plex://show/standinshared")
    r = call(b, "/library/sections/2/all?type=4")
    expect("B /library/sections/2/all?type=4: episodes 322, 323", r.keys == ["322", "323"])
    expect("A GET /library/sections/9/all -> 404", call(a, "/library/sections/9/all").status == 404)

    # Find by guid
    expect("A /all?guid=tmdb://900001 -> 101", call(a, "/library/sections/1/all?guid=tmdb://900001").keys == ["101"])
    expect("B /all?guid=tmdb://900001 -> 102", call(b, "/library/sections/1/all?guid=tmdb://900001").keys == ["102"])
    expect("B /all?guid=imdb://tt9000001 -> 102", call(b, "/library/sections/1/all?guid=imdb://tt9000001").keys == ["102"])
    expect("A /all?guid=tmdb://900003 (Beta Only) -> none", call(a, "/library/sections/1/all?guid=tmdb://900003").keys == [])
    expect("A /all?guid=com.plexapp.agents.themoviedb://900002?lang=en -> 102",
           call(a, "/library/sections/1/all?guid=" + urllib.parse.quote("com.plexapp.agents.themoviedb://900002?lang=en", safe="")).keys == ["102"])
    expect("A section 2 /all?guid=tvdb://900010 -> 201", call(a, "/library/sections/2/all?guid=tvdb://900010").keys == ["201"])
    expect("B section 2 /all?guid=tmdb://900010 -> 301", call(b, "/library/sections/2/all?guid=tmdb://900010").keys == ["301"])
    expect("B section 2 /all?guid=plex://show/standinshared -> 301",
           call(b, "/library/sections/2/all?guid=plex://show/standinshared").keys == ["301"])

    # Search
    expect("A /library/sections/1/search?query=SHARED -> 101",
           call(a, "/library/sections/1/search?query=SHARED&includeGuids=1&includeEditions=1").keys == ["101"])
    expect("A /library/sections/1/search?query=only&type=1 -> 102", call(a, "/library/sections/1/search?query=only&type=1").keys == ["102"])
    expect("B /library/sections/2/search?query=shar&type=2 -> 301", call(b, "/library/sections/2/search?query=shar&type=2").keys == ["301"])
    r = call(b, "/library/sections/1/search?query=zzz")
    expect("B search with no match: 200, empty Metadata", r.status == 200 and r.rows == [] and r.container.get("size") == 0)

    # Filters
    for label, server, genres, years in ((A, a, ["Comedy", "Drama"], ["2021", "2019"]), (B, b, ["Action", "Drama"], ["2021", "2020"])):
        r = call(server, "/library/sections/1/genre")
        rows = r.container.get("Directory") or []
        expect(f"{label} GET /library/sections/1/genre: Directory key/title/fastKey", has(rows, "key", "title", "fastKey")
               and [d["title"] for d in rows] == genres and all(isinstance(d["key"], str) for d in rows))
        rows = call(server, "/library/sections/1/year").container.get("Directory") or []
        expect(f"{label} GET /library/sections/1/year: Directory key/title", has(rows, "key", "title") and [d["key"] for d in rows] == years)

    # Metadata
    r = call(a, "/library/metadata/101")
    row = (r.rows or [{}])[0]
    media = (row.get("Media") or [{}])[0]
    streams = ((media.get("Part") or [{}])[0]).get("Stream") or []
    expect("A GET /library/metadata/101: Shared Feature, viewOffset 30000, lastViewedAt 1790000000, Guid, guid",
           r.status == 200 and row.get("title") == "Shared Feature" and row.get("viewOffset") == 30000
           and row.get("lastViewedAt") == 1790000000 and "viewCount" not in row and row.get("duration") == 150000
           and row.get("year") == 2021 and row.get("guid") == "plex://movie/standinshared"
           and [g["id"] for g in row.get("Guid", [])] == ["tmdb://900001", "imdb://tt9000001"], r.body[:200])
    expect("A 101 Media: 1080 1920x1080 bitrate 8000, Part id/key/size, video Stream '1080p (H.264)'",
           (media.get("videoResolution"), media.get("width"), media.get("height"), media.get("bitrate")) == ("1080", 1920, 1080, 8000)
           and isinstance(media.get("id"), int) and isinstance(media.get("aspectRatio"), float)
           and media["Part"][0]["key"] == "/library/parts/101/file.mp4" and isinstance(media["Part"][0]["size"], int)
           and [s["displayTitle"] for s in streams if s["streamType"] == 1] == ["1080p (H.264)"]
           and all(isinstance(s["id"], int) and isinstance(s.get("default", False), bool) for s in streams))
    r = call(b, "/library/metadata/101")
    expect("B GET /library/metadata/101 is Beta Only (same key, another title)",
           r.rows[0]["title"] == "Beta Only" and r.rows[0]["guid"] == "plex://movie/standinbeta" and "viewOffset" not in r.rows[0])
    r = call(b, "/library/metadata/102")
    row = r.rows[0]
    media = row["Media"][0]
    expect("B GET /library/metadata/102: Shared Feature, 4k 3840x2160, 40000, '4K HDR10 (HEVC Main 10)', viewOffset 60000",
           row["title"] == "Shared Feature" and row["guid"] == "plex://movie/standinshared"
           and {g["id"] for g in row["Guid"]} == {"tmdb://900001", "imdb://tt9000001"}
           and (media["videoResolution"], media["width"], media["height"], media["bitrate"]) == ("4k", 3840, 2160, 40000)
           and [s["displayTitle"] for s in media["Part"][0]["Stream"] if s["streamType"] == 1] == ["4K HDR10 (HEVC Main 10)"]
           and row.get("viewOffset") == 60000 and row.get("lastViewedAt") == 1790000500)
    expect("A GET /library/metadata/999 -> 404", call(a, "/library/metadata/999").status == 404)
    expect("A GET /library/metadata/322 (B's episode) -> 404", call(a, "/library/metadata/322").status == 404)
    r = call(a, "/library/metadata/221?includeMarkers=1")
    markers = r.rows[0].get("Marker") or []
    expect("A GET /library/metadata/221?includeMarkers=1: Marker id(int)/type/startTimeOffset/endTimeOffset",
           [m["type"] for m in markers] == ["intro", "credits"]
           and all(isinstance(m["id"], int) and isinstance(m["startTimeOffset"], int) and isinstance(m["endTimeOffset"], int) for m in markers))
    expect("A GET /library/metadata/221 without includeMarkers: no Marker", "Marker" not in call(a, "/library/metadata/221").rows[0])
    r = call(a, "/library/metadata/221")
    row = r.rows[0]
    expect("A episode 221: parents, indexes, guids, watched",
           (row["type"], row["title"], row["grandparentRatingKey"], row["parentRatingKey"], row["grandparentTitle"],
            row["parentIndex"], row["index"]) == ("episode", "Pilot", "201", "211", "Shared Show", 1, 1)
           and row["grandparentGuid"] == "plex://show/standinshared" and [g["id"] for g in row["Guid"]] == ["tvdb://9000101"]
           and row.get("viewCount") == 1 and row.get("lastViewedAt") == 1790000100
           and has([row], "grandparentThumb", "grandparentArt", "parentTitle", "parentGuid"))
    ra, rb = call(a, "/library/metadata/222").rows[0], call(b, "/library/metadata/322").rows[0]
    expect("S1E2 is 222 on A and 322 on B with the same guids",
           ra["Guid"] == rb["Guid"] == [{"id": "tvdb://9000102"}] and ra["guid"] == rb["guid"]
           and ra["grandparentGuid"] == rb["grandparentGuid"] and (ra["parentIndex"], ra["index"]) == (rb["parentIndex"], rb["index"]) == (1, 2)
           and rb["grandparentRatingKey"] == "301" and rb["parentRatingKey"] == "311")

    # Children, related
    r = call(a, "/library/metadata/201/children")
    expect("A GET /library/metadata/201/children: season 211", r.keys == ["211"] and r.rows[0]["type"] == "season"
           and r.rows[0]["index"] == 1 and r.rows[0]["parentRatingKey"] == "201" and r.rows[0]["leafCount"] == 2)
    r = call(a, "/library/metadata/211/children")
    expect("A GET /library/metadata/211/children: episodes 221, 222", r.keys == ["221", "222"]
           and [row["index"] for row in r.rows] == [1, 2] and has(r.rows, "grandparentRatingKey", "parentRatingKey", "grandparentGuid", "Media"))
    expect("B GET /library/metadata/301/children: season 311", call(b, "/library/metadata/301/children").keys == ["311"])
    r = call(b, "/library/metadata/311/children")
    expect("B GET /library/metadata/311/children: episodes 322, 323 (S1E2, S1E3)", r.keys == ["322", "323"] and [row["index"] for row in r.rows] == [2, 3])
    r = call(a, "/library/metadata/101/related")
    expect("A GET /library/metadata/101/related: 200, MediaContainer, no items", r.status == 200 and r.data and "MediaContainer" in r.data and r.rows == [])

    # Hubs
    r = call(a, "/hubs/continueWatching/items?includeGuids=1")
    expect("A GET /hubs/continueWatching/items?includeGuids=1: episode 222 then film 101, with Guid",
           r.keys == ["222", "101"] and has(r.rows, "Guid", "guid", "Media") and r.rows[1]["viewOffset"] == 30000)
    expect("A GET /library/onDeck: 222, 101", call(a, "/library/onDeck").keys == ["222", "101"])
    r = call(b, "/hubs/continueWatching/items?includeGuids=1")
    expect("B GET /hubs/continueWatching/items: film 102 only", r.keys == ["102"] and r.rows[0]["viewOffset"] == 60000)
    expect("B GET /library/onDeck: 102", call(b, "/library/onDeck").keys == ["102"])
    for label, server, expected in ((A, a, ["201", "102", "101"]), (B, b, ["301", "102", "101"])):
        r = call(server, "/library/recentlyAdded")
        added = [row["addedAt"] for row in r.rows]
        expect(f"{label} GET /library/recentlyAdded: films and show, distinct addedAt, newest first",
               r.keys == expected and len(set(added)) == 3 and added == sorted(added, reverse=True))
    expect("A GET /library/sections/1/recentlyAdded: 102, 101", call(a, "/library/sections/1/recentlyAdded").keys == ["102", "101"])
    expect("B GET /library/sections/2/recentlyAdded: 301", call(b, "/library/sections/2/recentlyAdded").keys == ["301"])
    both = [row["addedAt"] for server in (a, b) for row in call(server, "/library/recentlyAdded").rows]
    expect("addedAt is distinct across both servers", len(set(both)) == 6)

    # Collections
    r = call(a, "/library/sections/1/collections")
    expect("A GET /library/sections/1/collections: 501 Favorites (2), 502 Alpha Picks (1)",
           [(row["ratingKey"], row["title"], row["childCount"]) for row in r.rows] == [("501", "Favorites", 2), ("502", "Alpha Picks", 1)]
           and has(r.rows, "key", "thumb", "minYear", "maxYear") and all(isinstance(row["childCount"], int) for row in r.rows))
    r = call(b, "/library/sections/1/collections")
    expect("B GET /library/sections/1/collections: 501 Favorites (2) only", [(row["ratingKey"], row["title"], row["childCount"]) for row in r.rows] == [("501", "Favorites", 2)])
    r = call(a, "/library/sections/2/collections")
    expect("A GET /library/sections/2/collections: none", r.status == 200 and r.rows == [])
    expect("A GET /library/collections/501/children: 101, 102", call(a, "/library/collections/501/children").keys == ["101", "102"])
    expect("A GET /library/collections/502/children: 102", call(a, "/library/collections/502/children").keys == ["102"])
    r = call(b, "/library/collections/501/children")
    expect("B GET /library/collections/501/children: Shared Feature, Beta Only", [row["title"] for row in r.rows] == ["Shared Feature", "Beta Only"])
    expect("A /library/collections/501/children?X-Plex-Container-Size=1: one item", len(call(a, "/library/collections/501/children?X-Plex-Container-Size=1").rows) == 1)
    expect("B GET /library/collections/502/children -> 404", call(b, "/library/collections/502/children").status == 404)

    # Artwork
    pa, pb = call(a, "/library/metadata/101/thumb/1"), call(b, "/library/metadata/101/thumb/1")
    expect("thumb is a PNG on both, a different picture per server", is_png(pa) and is_png(pb) and pa.body != pb.body)
    expect("A art, collection composite and artwork of an unknown key are PNGs",
           is_png(call(a, "/library/metadata/101/art/1")) and is_png(call(a, "/library/collections/501/composite/1"))
           and is_png(call(a, "/library/metadata/777/thumb/5")))
    encoded = urllib.parse.quote("/library/metadata/101/thumb/1", safe="")
    expect("A GET /photo/:/transcode?width=&height=&minSize=1&upscale=1&url=: PNG",
           is_png(call(a, f"/photo/:/transcode?width=300&height=450&minSize=1&upscale=1&url={encoded}")))
    r = call(a, "/services/ultrablur/colors?url=" + urllib.parse.quote(a.base + "/library/metadata/101/art/1"))
    colours = (r.container.get("UltraBlurColors") or [{}])[0]
    expect("A GET /services/ultrablur/colors: UltraBlurColors [{topLeft, topRight, bottomRight, bottomLeft}] as strings",
           r.status == 200 and all(isinstance(colours.get(k), str) for k in ("topLeft", "topRight", "bottomRight", "bottomLeft")))
    expect("A GET /services/ultrablur/image: PNG",
           is_png(call(a, "/services/ultrablur/image?topLeft={topLeft}&topRight={topRight}&bottomRight={bottomRight}&bottomLeft={bottomLeft}&noise=1".format(**colours))) if colours else False)

    # Playback
    r = call(a, "/library/parts/101/file.mp4")
    expect("A GET /library/parts/101/file.mp4: 302 to the media address", r.status == 302 and r.headers.get("Location") == MEDIA, r.status)
    expect("A part with the token in the header: 302", call(a, "/library/parts/101/file.mp4", header=True).status == 302)
    expect("A part without a token -> 401", call(a, "/library/parts/101/file.mp4", token=None).status == 401)
    expect("A part with B's token -> 401", call(a, "/library/parts/101/file.mp4", token=b.cfg["token"]).status == 401)
    expect("A part of a key it does not have -> 404", call(a, "/library/parts/322/file.mp4").status == 404)
    r = call(a, "/video/:/transcode/universal/decision?path=%2Flibrary%2Fmetadata%2F101&mediaIndex=0&partIndex=0&protocol=hls&directPlay=1&directStream=1&session=check")
    part = (((r.rows or [{}])[0].get("Media") or [{}])[0].get("Part") or [{}])[0]
    expect("A GET /video/:/transcode/universal/decision: Part.decision directplay, code 1000",
           r.status == 200 and part.get("decision") == "directplay" and r.container.get("directPlayDecisionCode") == 1000
           and any(s["streamType"] == 1 for s in part.get("Stream", [])), r.body[:200])
    expect("A GET /video/:/transcode/universal/stop: 200", call(a, "/video/:/transcode/universal/stop?session=check").status == 200)
    expect("A GET /video/:/transcode/universal/start.m3u8 -> 404 (no transcoder)", call(a, "/video/:/transcode/universal/start.m3u8?session=check").status == 404)

    # Watch state
    initial = {A: state(a), B: state(b)}
    expect("A GET /_state (no token): films and episodes with title/viewOffset/viewCount/lastViewedAt",
           set(initial[A]) == {"101", "102", "221", "222"} and all(set(v) == {"title", "viewOffset", "viewCount", "lastViewedAt"} for v in initial[A].values())
           and initial[A]["101"] == {"title": "Shared Feature", "viewOffset": 30000, "viewCount": 0, "lastViewedAt": 1790000000}
           and initial[A]["221"] == {"title": "Pilot", "viewOffset": 0, "viewCount": 1, "lastViewedAt": 1790000100}
           and initial[A]["222"]["lastViewedAt"] is None, initial[A])
    expect("B GET /_state: 102 Shared Feature at 60000, newer than A's",
           set(initial[B]) == {"101", "102", "322", "323"}
           and initial[B]["102"] == {"title": "Shared Feature", "viewOffset": 60000, "viewCount": 0, "lastViewedAt": 1790000500})

    before = int(time.time())
    r = call(a, "/:/timeline?ratingKey=102&key=%2Flibrary%2Fmetadata%2F102&state=playing&time=45000&duration=150000&X-Plex-Client-Identifier=check", header=True)
    now = state(a)["102"]
    expect("A GET /:/timeline (102 at 45000) moves /_state: viewOffset 45000, lastViewedAt now",
           r.status == 200 and now["viewOffset"] == 45000 and now["viewCount"] == 0 and (now["lastViewedAt"] or 0) >= before, now)
    expect("B's 102 did not move", state(b) == initial[B])
    expect("A metadata 102 shows viewOffset 45000", call(a, "/library/metadata/102").rows[0].get("viewOffset") == 45000)
    expect("A Continue Watching now starts with 102", call(a, "/hubs/continueWatching/items?includeGuids=1").keys == ["102", "222", "101"])
    call(a, "/:/timeline?ratingKey=102&key=%2Flibrary%2Fmetadata%2F102&state=playing&time=140000&duration=150000")
    call(a, "/:/timeline?ratingKey=102&key=%2Flibrary%2Fmetadata%2F102&state=stopped&time=149000&duration=150000")
    now = state(a)["102"]
    expect("A timeline past 90% (140000, then 149000) counts as watched once: viewCount 1, viewOffset 0",
           now["viewCount"] == 1 and now["viewOffset"] == 0, now)
    expect("A Continue Watching no longer has 102", call(a, "/hubs/continueWatching/items?includeGuids=1").keys == ["222", "101"])
    expect("A timeline for a key it does not have -> 404", call(a, "/:/timeline?ratingKey=322&state=playing&time=1000&duration=150000").status == 404)
    expect("A timeline with B's token -> 401, nothing moves",
           call(a, "/:/timeline?ratingKey=101&state=playing&time=99000&duration=150000", token=b.cfg["token"]).status == 401
           and state(a)["101"]["viewOffset"] == 30000)

    r = call(b, "/:/scrobble?identifier=com.plexapp.plugins.library&key=322", header=True)
    now = state(b)["322"]
    expect("B GET /:/scrobble (322) marks watched: viewCount 1, lastViewedAt now",
           r.status == 200 and now["viewCount"] == 1 and now["viewOffset"] == 0 and (now["lastViewedAt"] or 0) >= before, now)
    expect("B On Deck now has episode 323 first", call(b, "/library/onDeck").keys == ["323", "102"])
    expect("B metadata 322 shows viewCount 1; show 301 viewedLeafCount 1",
           call(b, "/library/metadata/322").rows[0].get("viewCount") == 1 and call(b, "/library/metadata/301").rows[0].get("viewedLeafCount") == 1)
    r = call(b, "/:/unscrobble?identifier=com.plexapp.plugins.library&key=322", header=True)
    now = state(b)["322"]
    expect("B GET /:/unscrobble (322): viewCount 0, no lastViewedAt; On Deck back to 102",
           r.status == 200 and now["viewCount"] == 0 and now["lastViewedAt"] is None and call(b, "/library/onDeck").keys == ["102"], now)
    call(a, "/:/scrobble?identifier=com.plexapp.plugins.library&key=201")
    now = state(a)
    expect("A scrobble of show 201 marks both episodes", now["221"]["viewCount"] == 2 and now["222"]["viewCount"] == 1)
    call(a, "/:/unscrobble?identifier=com.plexapp.plugins.library&key=211")
    now = state(a)
    expect("A unscrobble of season 211 clears both episodes; nothing of the show on deck",
           now["221"]["viewCount"] == 0 and now["222"]["viewCount"] == 0 and call(a, "/library/onDeck").keys == ["101"])
    r = call(a, "/:/progress?identifier=com.plexapp.plugins.library&key=101&state=stopped&time=0", header=True)
    now = state(a)["101"]
    expect("A GET /:/progress (101, time 0) resets the resume point, watched state unchanged",
           r.status == 200 and now["viewOffset"] == 0 and now["viewCount"] == 0, now)
    r = call(b, "/actions/removeFromContinueWatching?ratingKey=102", method="PUT", header=True)
    now = state(b)["102"]
    expect("B PUT /actions/removeFromContinueWatching (102): gone from Continue Watching, offset kept",
           r.status == 200 and call(b, "/hubs/continueWatching/items?includeGuids=1").keys == []
           and now["viewOffset"] == 60000 and now.get("removedFromContinueWatching") is True, now)
    call(b, "/:/timeline?ratingKey=102&state=playing&time=61000&duration=150000")
    expect("B a new report brings 102 back", call(b, "/hubs/continueWatching/items?includeGuids=1").keys == ["102"])
    expect("A GET /actions/removeFromContinueWatching (not PUT) -> 404", call(a, "/actions/removeFromContinueWatching?ratingKey=101").status == 404)

    # Unknown paths and the log
    expect("A unknown path -> 404", call(a, "/library/nothing/here?x=1").status == 404)
    expect("A POST to a GET path -> 404", call(a, "/library/sections", method="POST").status == 404)
    r = call(a, "/_log", token=None)
    log = r.data or []
    expect("A GET /_log: entries with method/path/time/status, oldest first",
           r.status == 200 and has(log, "method", "path", "time", "status") and [e["time"] for e in log] == sorted(e["time"] for e in log)
           and log[-1]["path"] == "/library/sections" and log[-1]["method"] == "POST")
    expect("A log marks the unknown path", any(e["path"] == "/library/nothing/here?x=1" and "UNKNOWN PATH" in e.get("note", "") for e in log))
    expect("no token in either log", all(token.encode() not in call(server, "/_log", token=None).body
                                         and b"X-Plex-Token=" not in call(server, "/_log", token=None).body
                                         for server in (a, b) for token in TOKENS))
    expect("control paths are not in the log", not any(e["path"].startswith("/_") for e in log))
    r = call(a, "/_log/clear", token=None, method="POST")
    expect("A POST /_log/clear empties the log", r.status == 200 and call(a, "/_log", token=None).data == [])

    # Controls
    r = call(a, "/_control", token=None, method="POST", body={"delay": 0.4})
    expect("A POST /_control {delay: 0.4} -> 200 with the controls", r.status == 200 and r.data == {"delay": 0.4, "refuse": False, "down": False}, r.body)
    started = time.time(); status = call(a, "/library/sections").status; slow = time.time() - started
    expect("A delayed answer takes at least 0.4 s", status == 200 and slow >= 0.4, f"{slow:.2f}s")
    started = time.time(); call(a, "/identity", token=None); call(a, "/_state", token=None); fast = time.time() - started
    expect("A /identity and /_state are not delayed", fast < 0.3, f"{fast:.2f}s")
    started = time.time(); call(b, "/library/sections"); fast = time.time() - started
    expect("B is not delayed by A's control", fast < 0.3, f"{fast:.2f}s")
    call(a, "/_control", token=None, method="POST", body={"delay": 0, "refuse": True})
    expect("A refuse: right token -> 401 (data, artwork, part)",
           [call(a, p).status for p in ("/library/sections", "/library/metadata/101/thumb/1", "/library/parts/101/file.mp4")] == [401, 401, 401])
    expect("A refuse: /identity still 200, B still 200",
           call(a, "/identity", token=None).status == 200 and call(b, "/library/sections").status == 200)
    call(a, "/_control", token=None, method="POST", body={"refuse": False, "down": True})
    expect("A down: /identity and data -> 503", [call(a, "/identity", token=None).status, call(a, "/library/sections").status] == [503, 503])
    expect("A down: control paths still answer", call(a, "/_state", token=None).status == 200 and call(a, "/_control", token=None).data["down"] is True)
    expect("A POST /_control with a wrong value -> 400, nothing changed",
           call(a, "/_control", token=None, method="POST", body={"delay": "soon"}).status == 400
           and call(a, "/_control", token=None, method="POST", body={"up": True}).status == 400
           and call(a, "/_control", token=None).data == {"delay": 0, "refuse": False, "down": True})
    for label, server in ((A, a), (B, b)):
        r = call(server, "/_reset", token=None, method="POST")
        expect(f"{label} POST /_reset: controls and watch state back to the start",
               r.status == 200 and call(server, "/_control", token=None).data == {"delay": 0, "refuse": False, "down": False}
               and state(server) == initial[label] and call(server, "/library/sections").status == 200)
    expect("A after reset: Continue Watching is 222, 101 again", call(a, "/hubs/continueWatching/items?includeGuids=1").keys == ["222", "101"])

    # Resources
    listed = resources(a.port, b.port)
    expect("resources: two servers, owned A / shared B, keys of PlexResource and PlexServerResource",
           [(s["name"], s["clientIdentifier"], s["id"], s["owned"], s["provides"]) for s in listed]
           == [("Stand-in Alpha", "standin-alpha", "standin-alpha", True, "server"), ("Stand-in Beta", "standin-beta", "standin-beta", False, "server")]
           and [s["accessToken"] for s in listed] == TOKENS
           and all(c == {"protocol": "http", "address": "127.0.0.1", "port": p, "uri": f"http://127.0.0.1:{p}", "local": True, "relay": False, "IPv6": False}
                   for s, p in zip(listed, (a.port, b.port)) for c in s["connections"]))
    for s, server in zip(listed, (a, b)):
        expect(f"resources: {s['name']} answers on its uri with its accessToken",
               call(server, "/library/sections", token=s["accessToken"]).status == 200 and s["connections"][0]["uri"] == server.base)

    for server in (a, b):
        server.stop()
    print(f"\n{'all checks passed' if not failures else str(len(failures)) + ' check(s) FAILED'}", flush=True)
    return 1 if failures else 0


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("command", choices=["serve", "resources", "check"])
    parser.add_argument("--port-a", type=int, default=PORT_A)
    parser.add_argument("--port-b", type=int, default=PORT_B)
    parser.add_argument("--media", default=MEDIA, help="where a part's file is (parts answer 302 to it)")
    args = parser.parse_args()
    if args.command == "serve":
        sys.exit(serve(args.port_a, args.port_b, args.media))
    elif args.command == "resources":
        print(json.dumps(resources(args.port_a, args.port_b), indent=2))
    else:
        sys.exit(check())
