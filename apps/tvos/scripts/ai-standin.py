#!/usr/bin/env python3
"""A local stand-in for the OpenAI and Anthropic APIs, for driving Flixor's AI
features (Ask Flixor, Search by description, mood picks, recaps, "why") in the
Apple TV simulator without a real key. Nothing leaves this Mac: the prompts the
app sends (which can name titles from the Plex library) are only read here.

    ai-standin.py serve [--port 8841]
    ai-standin.py mode normal|slow|error|quota|badkey [--port 8841]
    ai-standin.py send PHONE_SETUP_URL [--engine anthropic|openai] [--bad]
                                         enters a made-up key through the app's
                                         Phone Setup form (never a real one)

Launch the Debug app with  -stageAIStandin http://localhost:8841  and it sends
the requests meant for api.openai.com and api.anthropic.com here instead. Enter
any made-up key in Settings > AI; a key containing "bad" is refused (401).

It answers in exactly the shapes AIEngine sends and parses:
  OpenAI     GET /v1/models, POST /v1/chat/completions (json_schema),
             POST /v1/responses (streamed, with function calls)
  Anthropic  GET /v1/models, POST /v1/messages (json_schema output, or
             streamed with tool_use blocks)
Chat answers use the app's own tools: the first rounds call search_titles,
titles_from, search_collections, title_details... and the final round names
titles and refs taken from the tool results the app sent back, so every card
resolves to a real TMDB title.

Modes: normal; slow (seconds before the answer and slow streaming); error (500
on every request); quota (429); badkey (401 for every key).
Ask Flixor keywords: "light"/"tonight" (two searches), "shortest" (follow-up),
"A24"/"studio" (studio chip + titles), "who"/"cast" (people chips), "Dune"/
"series"/"order" (ordered film series), "long" (a long answer), "watchlist",
"library", "history", "upcoming"; anything else searches TMDB for the question.
"""
import argparse, json, re, sys, threading, time, urllib.parse, urllib.request, uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

PORT = 8841
STATE = {"mode": "normal"}
LOCK = threading.Lock()


def mode():
    with LOCK:
        return STATE["mode"]


# ---------------------------------------------------------------- structured

def last_user_text(messages):
    for m in reversed(messages or []):
        if m.get("role") == "user":
            c = m.get("content")
            if isinstance(c, str):
                return c
            if isinstance(c, list):
                return " ".join(p.get("text", "") for p in c if isinstance(p, dict))
    return ""


def structured(schema, prompt, system):
    props = (schema or {}).get("properties", {})
    keys = set(props)
    low = prompt.lower()
    if keys == {"title", "year"}:
        return {"title": "Heat", "year": 1995}
    if "mediaType" in keys and "genres" in keys:
        return described(props, low)
    if keys == {"picks"}:
        return mood(prompt)
    if keys == {"bullets"}:
        return recap(prompt)
    if keys == {"line"}:
        return why(prompt)
    return generic(schema)


def enum_of(prop):
    items = prop.get("items", prop)
    return items.get("enum") or []


def described(props, low):
    genres = enum_of(props.get("genres", {}))
    want = [g for g in genres if g.lower() in low]
    if "heist" in low and "Crime" in genres and "Crime" not in want:
        want.insert(0, "Crime")
    if ("funny" in low or "comed" in low) and "Comedy" in genres and "Comedy" not in want:
        want.append("Comedy")
    tv = any(w in low for w in ("show", "series", "tv"))
    out = {"mediaType": "tv" if tv else "movie", "genres": want[:2], "excludedGenres": [], "keywords": [],
           "yearFrom": None, "yearTo": None, "minRuntime": None, "maxRuntime": None, "originalLanguage": None,
           "maxCertification": None, "minimumRating": None, "sort": "popular"}
    if "gory" in low or "scary" in low:
        out["excludedGenres"] = ["Horror"] if "Horror" in genres else []
    for kw in ("heist", "time loop", "serial killer", "space", "robot"):
        if kw in low:
            out["keywords"].append(kw)
    m = re.search(r"(?:19|20)?(\d0)s", low)
    if m:
        d = int(m.group(1))
        start = (1900 if d >= 30 else 2000) + d
        out["yearFrom"], out["yearTo"] = start, start + 9
    if "under 2 hours" in low or "under two hours" in low:
        out["maxRuntime"] = 120
    m = re.search(r"under (\d+) min", low)
    if m:
        out["maxRuntime"] = int(m.group(1))
    if "best" in low or "acclaimed" in low:
        out["sort"], out["minimumRating"] = "topRated", 7
    return out


def mood(prompt):
    picks = []
    for line in prompt.splitlines():
        m = re.match(r"(\d+)\. (.*)", line.strip())
        if not m:
            continue
        parts = [p.strip() for p in m.group(2).split("·")]
        reason = next((p for p in parts if "min" in p), None) or (parts[3] if len(parts) > 3 else parts[-1])
        if len(picks) == 1:
            # Small models run past the 6-word limit; the app must not cut this mid-word.
            reason = "Warm, funny and short enough to finish before bedtime tonight"
        picks.append({"index": int(m.group(1)), "reason": reason[:80]})
        if len(picks) == 6:
            break
    return {"picks": picks}


def recap(prompt):
    bullets = []
    for line in prompt.splitlines():
        m = re.match(r'(S\d+ E\d+)(?: "[^"]*")?: (.*)', line.strip()) or re.match(r"(Season \d+): (.*)", line.strip())
        if m:
            sentence = re.split(r"(?<=[.!?]) ", m.group(2))[0]
            bullets.append({"label": m.group(1), "text": sentence[:200]})
    if not bullets:
        bullets = [{"label": "So far", "text": "The story is just getting started."}]
    return {"bullets": bullets[-4:]}


def why(prompt):
    facts = [l[2:] for l in prompt.splitlines() if l.startswith("- ")]
    if not facts:
        return {"line": "It fits what you usually watch."}
    f = facts[0]
    m = re.search(r"also (?:directed|in) (.+?) \((you [^)]*)\)", f)
    if m and "rated" in m.group(2):
        return {"line": f"You {m.group(2)[4:]} for {m.group(1)}, from the same people."}
    if m:
        return {"line": f"Same people as {m.group(1)}, which {m.group(2)}."}
    return {"line": f.split("(")[0].strip().rstrip(",") + "."}


def generic(schema):
    t = (schema or {}).get("type")
    if "anyOf" in (schema or {}):
        return None
    if t == "object":
        return {k: generic(v) for k, v in schema.get("properties", {}).items()}
    if t == "array":
        return []
    if t == "integer":
        return 1
    if t == "number":
        return 1.0
    if schema.get("enum"):
        return schema["enum"][0]
    return "ok"


# ---------------------------------------------------------------- chat

def tool_results(items):
    """Tool outputs the app sent back this turn, as parsed JSON (or text)."""
    out = []
    for raw in items:
        try:
            out.append(json.loads(raw))
        except Exception:
            out.append(raw)
    return out


def rows(results):
    flat = []
    for r in results:
        if isinstance(r, list):
            for x in r:
                if isinstance(x, dict):
                    if "films_in_release_order" in x:
                        if not any("films_in_release_order" in y for y in r[:r.index(x)] if isinstance(y, dict)):
                            flat += x["films_in_release_order"]  # the first series only
                    else:
                        flat.append(x)
        elif isinstance(r, dict):
            flat += r.get("acted_in", []) + r.get("directed", [])
            if "ref" in r and "title" in r:
                flat.append(r)
    return [x for x in flat if isinstance(x, dict) and "ref" in x]


def plan(question, round_no, results):
    """Either ("tools", [(name, args)]) or ("answer", text)."""
    looking = re.search(r"\(ref (tmdb:(?:movie|tv):\d+)\)", question)
    question = clean_question(question)
    q = question.lower()
    titles = rows(results)

    def picks(rows_, ordered=False, notes=None):
        lines = ["PICKS (ordered):" if ordered else "PICKS:"]
        for i, r in enumerate(rows_[:8]):
            note = (notes or {}).get(i)
            lines.append(f"{r['ref']} | {note}" if note else r["ref"])
        return "\n".join(lines)

    follow = "FOLLOWUPS:\nWhich one is shortest?\nSomething for the whole family\nWho's in the first one?"

    if "shortest" in q:
        if round_no == 0:
            return "tools", [("search_titles", {"query": "Paddington 2", "type": "movie"})]
        t = titles[:1]
        name = t[0]["title"] if t else "Paddington 2"
        return "answer", f"{name} is the shorter of the two, at about an hour and three quarters.\n" + picks(t, notes={0: "About 104 minutes"}) + "\n" + follow

    if "a24" in q or "studio" in q:
        if round_no == 0:
            return "tools", [("search_studios_networks", {"query": "A24"})]
        if round_no == 1:
            found = [r["ref"] for r in (results[0] if results and isinstance(results[0], list) else []) if isinstance(r, dict) and r.get("ref", "").startswith("tmdb:company")]
            # TMDB lists several "A24"s; the film studio is 41077.
            ref = "tmdb:company:41077" if "tmdb:company:41077" in found or not found else found[0]
            return "tools", [("titles_from", {"ref": ref, "type": "movie", "sort": "popular"})]
        t = titles[:6]
        names = ", ".join(r["title"] for r in t[:2])
        return "answer", f"A24 has plenty you haven't seen yet; {names} are a good place to start.\n" + picks(t) + "\n" + follow

    if re.search(r"\bwho\b|\bcast\b|\bactor", q):
        if looking and round_no == 0:
            # A question about the title on screen ("Looking at").
            return "tools", [("title_details", {"ref": looking.group(1)})]
        if looking:
            round_no = 2
        if round_no == 0:
            return "tools", [("search_titles", {"query": "Inception", "type": "movie"})]
        if round_no == 1:
            ref = titles[0]["ref"] if titles else "tmdb:movie:27205"
            return "tools", [("title_details", {"ref": ref})]
        details = next((r for r in results if isinstance(r, dict) and "cast" in r), {})
        cast = [c["name"] for c in details.get("cast", [])[:3]]
        director = [d["name"] for d in details.get("director", [])[:1]]
        film = details.get("title", "Inception")
        text = f"{film} stars {', '.join(cast) or 'a big ensemble'}"
        if director:
            text += f", directed by {director[0]}"
        ref = details.get("ref")
        p = f"PICKS:\n{ref}" if ref else "PICKS:"
        return "answer", text + ".\n" + p + "\nFOLLOWUPS:\nWhat else has the lead been in?\nIs it on my Plex?"

    if "dune" in q or "series" in q or "order" in q:
        if round_no == 0:
            return "tools", [("search_collections", {"query": "Dune"})]
        t = titles[:8]
        return "answer", "Watch the Dune films in release order, starting with the first.\n" + picks(t, ordered=True, notes={0: "Start here"}) + "\nFOLLOWUPS:\nHow long are they together?\nIs Part Three out yet?"

    if "watchlist" in q:
        if round_no == 0:
            return "tools", [("my_watchlist", {})]
        t = titles[:4]
        if not t:
            return "answer", "Your watchlist is empty, so there's nothing to pick from yet.\nFOLLOWUPS:\nSomething light for tonight\nBest A24 films I haven't seen"
        return "answer", f"From your watchlist, {t[0]['title']} is a good pick for tonight.\n" + picks(t) + "\n" + follow

    if "library" in q or "plex" in q:
        if round_no == 0:
            # Real models pass the viewer's words ("funny and short"), not a title.
            return "tools", [("search_my_library", {"query": question[:60]})]
        t = titles[:6]
        return "answer", ("Here is some of what's on your Plex." if t else "I couldn't find anything matching on your Plex.") + "\n" + picks(t) + "\n" + follow

    if "history" in q or "watched" in q:
        if round_no == 0:
            return "tools", [("my_recent_history", {})]
        t = titles[:4]
        return "answer", ("You've been watching these lately." if t else "There's no watch history yet.") + "\n" + picks(t) + "\n" + follow

    if "new from my shows" in q or "upcoming" in q:
        if round_no == 0:
            return "tools", [("upcoming_episodes", {})]
        t = titles[:4]
        return "answer", ("These shows have new or upcoming episodes." if t else "None of your shows has a new episode in the next 30 days.") + "\n" + picks(t) + "\n" + follow

    if "long" in q:
        para = ("This is a deliberately long answer, so the panel has to scroll. It talks about pacing, tone, "
                "and how each film handles its second act, then circles back to why it might suit tonight. ")
        text = "\n\n".join(f"Part {i}. " + para * 2 for i in range(1, 9))
        if round_no == 0:
            return "tools", [("search_titles", {"query": "Heat", "type": "movie"})]
        return "answer", text + "\n" + picks(titles[:3]) + "\n" + follow

    if any(w in q for w in ("light", "tonight", "mood", "funny")) or round_no == 0 and not q.strip():
        if round_no == 0:
            return "tools", [("search_titles", {"query": "Paddington 2", "type": "movie"}),
                             ("search_titles", {"query": "Chef", "type": "movie"})]
        firsts = []
        seen = set()
        for r in results:
            if isinstance(r, list):
                for x in r:
                    if isinstance(x, dict) and "ref" in x and x["ref"] not in seen:
                        firsts.append(x); seen.add(x["ref"]); break
        names = " and ".join(r["title"] for r in firsts) or "Paddington 2 and Chef"
        return "answer", f"For something light tonight, {names} are both warm, funny and under two hours.\n" + picks(firsts, notes={0: "Pure comfort", 1: "Food and road trip"}) + "\n" + follow

    # Anything else: search TMDB for the question itself.
    if round_no == 0:
        return "tools", [("search_titles", {"query": question[:60], "type": "any"})]
    t = titles[:5]
    if not t:
        return "answer", "I couldn't find titles for that. Try naming a film, a person or a studio.\nFOLLOWUPS:\nSomething light for tonight\nBest A24 films I haven't seen"
    return "answer", f"Here's what I found for that; {t[0]['title']} is the closest match.\n" + picks(t) + "\n" + follow


def clean_question(text):
    # Ask Flixor prefixes "[The viewer is looking at X (ref ...).] question"
    return re.sub(r"^\[The viewer is looking at [^\]]*\]\s*", "", text or "")


# ---------------------------------------------------------------- server

class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.0"

    def log_message(self, fmt, *args):
        sys.stderr.write("[ai-standin] %s %s (mode %s)\n" % (self.command, self.path.split("?")[0], mode()))

    def body(self):
        n = int(self.headers.get("content-length") or 0)
        return json.loads(self.rfile.read(n) or b"{}") if n else {}

    def send_json(self, code, obj):
        data = json.dumps(obj).encode()
        self.send_response(code)
        self.send_header("content-type", "application/json")
        self.send_header("content-length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def fail_if_mode(self):
        m = mode()
        key = self.headers.get("x-api-key") or self.headers.get("authorization") or ""
        if m == "badkey" or "bad" in key.lower():
            self.send_json(401, {"error": {"type": "authentication_error", "message": "invalid x-api-key"}})
            return True
        if m == "error":
            self.send_json(500, {"error": {"type": "api_error", "message": "The server had an error while processing your request."}})
            return True
        if m == "quota":
            self.send_json(429, {"error": {"type": "rate_limit_error", "message": "Rate limit reached."}})
            return True
        if m == "slow":
            time.sleep(4)
        return False

    def is_anthropic(self):
        return "x-api-key" in self.headers

    def do_GET(self):
        if self.path.startswith("/_mode/"):
            with LOCK:
                STATE["mode"] = self.path.split("/")[-1]
            return self.send_json(200, {"mode": mode()})
        if self.path.startswith("/v1/models"):
            if self.fail_if_mode():
                return
            if self.is_anthropic():
                return self.send_json(200, {"data": [
                    {"id": "claude-opus-5-5", "display_name": "Claude Opus 5.5"},
                    {"id": "claude-sonnet-5-5", "display_name": "Claude Sonnet 5.5"},
                    {"id": "claude-haiku-5-5", "display_name": "Claude Haiku 5.5"}]})
            return self.send_json(200, {"data": [
                {"id": "gpt-6.1-sol", "created": 1790000000}, {"id": "gpt-6.1-mini", "created": 1789000000},
                {"id": "text-embedding-4", "created": 1788000000}, {"id": "o5", "created": 1780000000}]})
        self.send_json(404, {"error": {"message": "not found"}})

    def do_POST(self):
        path = self.path.split("?")[0]
        req = self.body()
        if self.fail_if_mode():
            return
        if path == "/v1/chat/completions":
            schema = req.get("response_format", {}).get("json_schema", {}).get("schema", {})
            system = next((m["content"] for m in req.get("messages", []) if m.get("role") == "system"), "")
            out = structured(schema, last_user_text(req.get("messages")), system)
            return self.send_json(200, {"id": "chatcmpl-standin", "object": "chat.completion", "choices": [
                {"index": 0, "message": {"role": "assistant", "content": json.dumps(out), "refusal": None}, "finish_reason": "stop"}]})
        if path == "/v1/messages" and not req.get("stream"):
            schema = req.get("output_config", {}).get("format", {}).get("schema", {})
            out = structured(schema, last_user_text(req.get("messages")), req.get("system", ""))
            return self.send_json(200, {"id": "msg_standin", "type": "message", "role": "assistant", "stop_reason": "end_turn",
                                        "content": [{"type": "text", "text": json.dumps(out)}]})
        if path == "/v1/messages":
            return self.anthropic_stream(req)
        if path == "/v1/responses":
            return self.openai_stream(req)
        self.send_json(404, {"error": {"message": "not found"}})

    # -- streaming helpers

    def start_stream(self):
        self.send_response(200)
        self.send_header("content-type", "text/event-stream")
        self.send_header("cache-control", "no-cache")
        self.end_headers()

    def event(self, name, obj):
        self.wfile.write(f"event: {name}\ndata: {json.dumps(obj)}\n\n".encode())
        self.wfile.flush()

    def pieces(self, text):
        delay = 0.25 if mode() == "slow" else 0.02
        for piece in re.findall(r"\S+\s*|\s+", text):
            yield piece
            time.sleep(delay)

    # -- Anthropic

    def anthropic_stream(self, req):
        messages = req.get("messages", [])
        question = ""
        # The question of this turn: the last plain user message.
        for m in messages:
            if m.get("role") == "user" and isinstance(m.get("content"), str):
                question = m["content"]
        # Rounds since that question: assistant messages after it with tool_use.
        last_q = max(i for i, m in enumerate(messages) if m.get("role") == "user" and isinstance(m.get("content"), str))
        round_no = sum(1 for m in messages[last_q:] if m.get("role") == "assistant")
        results = []
        if messages and isinstance(messages[-1].get("content"), list):
            results = tool_results([p.get("content", "") for p in messages[-1]["content"] if p.get("type") == "tool_result"])
        kind, payload = plan(question, round_no, results)
        self.start_stream()
        self.event("message_start", {"type": "message_start", "message": {"id": "msg_" + uuid.uuid4().hex[:12], "type": "message", "role": "assistant", "content": []}})
        if kind == "tools":
            for i, (name, args) in enumerate(payload):
                self.event("content_block_start", {"type": "content_block_start", "index": i, "content_block": {"type": "tool_use", "id": "toolu_" + uuid.uuid4().hex[:12], "name": name, "input": {}}})
                raw = json.dumps(args)
                for j in range(0, len(raw), 12):
                    self.event("content_block_delta", {"type": "content_block_delta", "index": i, "delta": {"type": "input_json_delta", "partial_json": raw[j:j + 12]}})
                self.event("content_block_stop", {"type": "content_block_stop", "index": i})
            self.event("message_delta", {"type": "message_delta", "delta": {"stop_reason": "tool_use"}})
        else:
            self.event("content_block_start", {"type": "content_block_start", "index": 0, "content_block": {"type": "text", "text": ""}})
            for piece in self.pieces(payload):
                self.event("content_block_delta", {"type": "content_block_delta", "index": 0, "delta": {"type": "text_delta", "text": piece}})
            self.event("content_block_stop", {"type": "content_block_stop", "index": 0})
            self.event("message_delta", {"type": "message_delta", "delta": {"stop_reason": "end_turn"}})
        self.event("message_stop", {"type": "message_stop"})

    # -- OpenAI (Responses API; later rounds chain with previous_response_id)

    RESPONSES = {}

    def openai_stream(self, req):
        items = req.get("input", [])
        prev = req.get("previous_response_id")
        if prev and prev in self.RESPONSES:
            question, round_no = self.RESPONSES[prev]
            round_no += 1
            results = tool_results([i.get("output", "") for i in items if i.get("type") == "function_call_output"])
        else:
            question = next((i["content"] for i in reversed(items) if i.get("role") == "user"), "")
            round_no, results = 0, []
        kind, payload = plan(question, round_no, results)
        rid = "resp_" + uuid.uuid4().hex[:12]
        self.RESPONSES[rid] = (question, round_no)
        self.start_stream()
        self.event("response.created", {"type": "response.created", "response": {"id": rid}})
        if kind == "tools":
            output = [{"type": "function_call", "id": "fc_" + uuid.uuid4().hex[:8], "call_id": "call_" + uuid.uuid4().hex[:8],
                       "name": name, "arguments": json.dumps(args)} for name, args in payload]
        else:
            text = ""
            for piece in self.pieces(payload):
                text += piece
                self.event("response.output_text.delta", {"type": "response.output_text.delta", "delta": piece})
            output = [{"type": "message", "role": "assistant", "content": [{"type": "output_text", "text": text}]}]
        self.event("response.completed", {"type": "response.completed", "response": {"id": rid, "status": "completed", "output": output}})


def main():
    p = argparse.ArgumentParser()
    sub = p.add_subparsers(dest="cmd", required=True)
    s = sub.add_parser("serve"); s.add_argument("--port", type=int, default=PORT)
    m = sub.add_parser("mode"); m.add_argument("name", choices=["normal", "slow", "error", "quota", "badkey"]); m.add_argument("--port", type=int, default=PORT)
    d = sub.add_parser("send"); d.add_argument("url"); d.add_argument("--engine", choices=["anthropic", "openai"], default="anthropic"); d.add_argument("--bad", action="store_true")
    a = p.parse_args()
    if a.cmd == "send":
        parsed = urllib.parse.urlparse(a.url)
        code = urllib.parse.parse_qs(parsed.query)["code"][0]
        prefix = "sk-ant-api03-" if a.engine == "anthropic" else "sk-proj-"
        key = prefix + ("bad" if a.bad else "standin") + uuid.uuid4().hex
        field = "aiAnthropicKey" if a.engine == "anthropic" else "aiOpenAIKey"
        data = urllib.parse.urlencode({"code": code, field: key}).encode()
        page = urllib.request.urlopen(urllib.request.Request(f"{parsed.scheme}://{parsed.netloc}/save", data=data), timeout=10).read().decode()
        print("saved:", re.findall(r"<li>(.*?)</li>", page))
        return
    if a.cmd == "mode":
        print(urllib.request.urlopen(f"http://localhost:{a.port}/_mode/{a.name}").read().decode())
        return
    print(f"AI stand-in on http://localhost:{a.port} (launch the app with -stageAIStandin http://localhost:{a.port})", flush=True)
    ThreadingHTTPServer(("127.0.0.1", a.port), Handler).serve_forever()


if __name__ == "__main__":
    main()
