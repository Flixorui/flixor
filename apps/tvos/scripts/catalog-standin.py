#!/usr/bin/env python3
"""A local stand-in Stremio catalog addon, for driving Flixor's addon catalog
rows on Home (and the Stremio-only Home) in the Apple TV simulator without real
addons or accounts.

    catalog-standin.py serve [--port N]      serves the addon (default port 8821)
    catalog-standin.py send URL [--port N]   sends the addon link to the app's
                                             Phone Setup form (URL with its code)

http://localhost:8821/manifest.json advertises two browsable catalogs, "Stand-in
Picks" (movies) and "Stand-in Series" (shown as "Stand-in Shows"), and one that needs a genre (so it
must not become a row). The catalog pages list well-known titles by their real
IMDb ids, so the app maps them to TMDB and Details opens. No posters or
backgrounds are served: the app uses TMDB artwork. Nothing leaves this Mac.

Remove the addon in Settings > Stremio when you are done.
"""
import argparse, json, re, sys
import urllib.parse, urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

PORT = 8821

MOVIES = [
    ("tt0111161", "The Shawshank Redemption", "1994", "9.3"),
    ("tt0068646", "The Godfather", "1972", "9.2"),
    ("tt0468569", "The Dark Knight", "2008", "9.0"),
    ("tt1375666", "Inception", "2010", "8.8"),
    ("tt0816692", "Interstellar", "2014", "8.7"),
    ("tt0133093", "The Matrix", "1999", "8.7"),
    ("tt0110912", "Pulp Fiction", "1994", "8.9"),
    ("tt0120737", "The Lord of the Rings: The Fellowship of the Ring", "2001", "8.9"),
]

SHOWS = [
    ("tt0903747", "Breaking Bad", "2008-2013", "9.5"),
    ("tt0944947", "Game of Thrones", "2011-2019", "9.2"),
    ("tt0386676", "The Office", "2005-2013", "9.0"),
    ("tt2861424", "Rick and Morty", "2013-", "9.1"),
    ("tt0475784", "Westworld", "2016-2022", "8.5"),
    ("tt4574334", "Stranger Things", "2016-2025", "8.7"),
]


def manifest():
    return {
        "id": "org.flixor.standin.catalog", "version": "1.0.0", "name": "Stand-in Catalogs",
        "description": "Generated test catalogs for Flixor.", "resources": ["catalog"],
        "types": ["movie", "series"], "idPrefixes": ["tt"],
        "catalogs": [
            {"type": "movie", "id": "standin-picks", "name": "Stand-in Picks"},
            {"type": "series", "id": "standin-shows", "name": "Stand-in Series"},
            {"type": "movie", "id": "standin-genre", "name": "Stand-in By Genre",
             "extra": [{"name": "genre", "isRequired": True, "options": ["Drama"]}]},
            # Search only (Search Addon Catalogs): not a Home row.
            {"type": "movie", "id": "standin-search", "name": "Stand-in Search",
             "extra": [{"name": "search", "isRequired": True}]},
            {"type": "series", "id": "standin-search", "name": "Stand-in Search",
             "extra": [{"name": "search", "isRequired": True}]},
        ],
    }


def metas(kind):
    rows = MOVIES if kind == "movie" else SHOWS
    return [{"id": imdb, "type": kind, "name": name, "releaseInfo": year, "imdbRating": rating,
             "description": f"Stand-in catalog entry for {name}."} for imdb, name, year, rating in rows]


class Handler(BaseHTTPRequestHandler):
    def send(self, status, body):
        data = json.dumps(body).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Access-Control-Allow-Origin", "*")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        path = urllib.parse.urlparse(self.path).path
        if path == "/manifest.json":
            return self.send(200, manifest())
        match = re.fullmatch(r"/catalog/(movie|series)/([^/]+?)(/.*)?\.json", path)
        if match:
            kind, catalog = match.group(1), match.group(2)
            if catalog == "standin-picks" and kind == "movie":
                return self.send(200, {"metas": metas("movie")})
            if catalog == "standin-shows" and kind == "series":
                return self.send(200, {"metas": metas("series")})
            if catalog == "standin-search":
                # /catalog/movie/standin-search/search=matrix.json: titles containing the words.
                extra = urllib.parse.parse_qs((match.group(3) or "").lstrip("/"))
                words = urllib.parse.unquote(extra.get("search", [""])[0]).lower().split()
                return self.send(200, {"metas": [m for m in metas(kind) if words and all(w in m["name"].lower() for w in words)]})
            return self.send(200, {"metas": []})
        self.send(404, {"error": "not found"})

    def log_message(self, fmt, *args):
        sys.stderr.write("catalog-standin: " + (fmt % args) + "\n")


def serve():
    print(f"Catalog addon: http://localhost:{PORT}/manifest.json", flush=True)
    ThreadingHTTPServer(("127.0.0.1", PORT), Handler).serve_forever()


def send(url):
    parsed = urllib.parse.urlparse(url)
    code = urllib.parse.parse_qs(parsed.query)["code"][0]
    data = urllib.parse.urlencode({"code": code, "stremioAddon": f"http://localhost:{PORT}/manifest.json"}).encode()
    page = urllib.request.urlopen(urllib.request.Request(f"{parsed.scheme}://{parsed.netloc}/save", data=data), timeout=10).read().decode()
    print("answer:", re.findall(r"<li>(.*?)</li>", page))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("command", choices=["serve", "send"])
    parser.add_argument("url", nargs="?")
    parser.add_argument("--port", type=int, default=PORT)
    args = parser.parse_args()
    PORT = args.port
    if args.command == "serve":
        serve()
    elif not args.url:
        parser.error("send needs the Phone Setup URL")
    else:
        send(args.url)
