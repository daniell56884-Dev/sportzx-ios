"""Algorithm verification for StreamKit (runs on any machine).

Mirrors the EXACT parse / normalize / dedup rules in the Swift sources and
asserts them against the SAME fixtures the XCTest suite uses. This proves the
algorithms here; the Swift XCTest suite is the authoritative test on CI.
"""
import json, re, sys
from pathlib import Path
from urllib.parse import urlsplit

FIX = Path(__file__).resolve().parents[1] / "Packages/StreamKit/Tests/StreamKitTests/Fixtures"

# ---- mirror of Normalizer ----
QUALITY = [" fhd", " uhd", " hd", " sd", " 4k", " 1080p", " 720p", " 480p", " \u1d34\u1d30"]

def channel_name(raw):
    s = raw.lower()
    for tag in QUALITY:
        if s.endswith(tag):
            s = s[: -len(tag)]
    s = "".join(c if c.isalnum() else " " for c in s)
    return " ".join(s.split())

def stream_key(url):
    p = urlsplit(url)
    return f"{p.netloc.lower()}{p.path.lower()}"

def make_id(name, url):
    return channel_name(name) or (stream_key(url) if url else "")

def proto_for(url):
    path = urlsplit(url).path.lower()
    if path.endswith(".m3u8") or ".m3u8" in path: return "hls"
    if path.endswith(".mpd"): return "dash"
    if path.endswith((".mp4", ".ts", ".mkv")): return "progressive"
    return "unknown"

# ---- mirror of M3UParser ----
ATTR_RE = re.compile(r'([A-Za-z0-9\-_]+)="([^"]*)"')

def split_name(s):
    in_q = False; last = None
    for i, c in enumerate(s):
        if c == '"': in_q = not in_q
        elif c == "," and not in_q:
            last = i
            break
    if last is None: return s, ""
    return s[:last], s[last + 1:].strip()

def parse_m3u(text, source_id="s"):
    chans = []; pending = None; group = None
    for raw in text.splitlines():
        line = raw.strip()
        if not line: continue
        if line.startswith("#EXTM3U"): continue
        if line.startswith("#EXTINF:"):
            attr_part, name = split_name(line[len("#EXTINF:"):])
            attrs = {k.lower(): v for k, v in ATTR_RE.findall(attr_part)}
            nm = name if name else attrs.get("tvg-name", "Unknown")
            pending = {"name": nm, "logo": attrs.get("tvg-logo"),
                       "group": attrs.get("group-title"), "attrs": attrs}
        elif line.startswith("#EXTGRP:"):
            group = line[len("#EXTGRP:"):].strip()
        elif line.startswith("#"):
            continue
        else:
            url = line
            e = pending or {"name": urlsplit(url).path.rsplit("/", 1)[-1].rsplit(".", 1)[0],
                            "logo": None, "group": None, "attrs": {}}
            g = e["group"] or group
            chans.append({"id": make_id(e["name"], url), "name": e["name"], "category": g,
                          "logo": e["logo"], "proto": proto_for(url), "streams": [url],
                          "attrs": e["attrs"]})
            pending = None
    return chans

# ---- mirror of Deduplicator ----
def dedupe(chans):
    order = []; by = {}
    for ch in chans:
        k = ch["id"]
        if k in by:
            ex = by[k]
            ex["logo"] = ex["logo"] or ch["logo"]
            ex["category"] = ex["category"] or ch["category"]
            seen = {stream_key(u) for u in ex["streams"]}
            for u in ch["streams"]:
                if stream_key(u) not in seen:
                    ex["streams"].append(u); seen.add(stream_key(u))
        else:
            seen = set(); uniq = []
            for u in ch["streams"]:
                if stream_key(u) not in seen:
                    uniq.append(u); seen.add(stream_key(u))
            ch = {**ch, "streams": uniq}
            by[k] = ch; order.append(k)
    return [by[k] for k in order]

# ---- mirror of JSONPlaylistParser (generic array) ----
ALIASES = {"name": ["name", "title", "channel"], "category": ["category", "group", "group-title", "genre"],
           "logo": ["logo", "tvg-logo", "icon", "image"], "url": ["url", "stream", "stream_url", "src", "playback_url"]}

def first(obj, keys):
    for k in keys:
        v = obj.get(k)
        if isinstance(v, str) and v: return v
    return None

def parse_json(data, source_id="j"):
    root = json.loads(data)
    arr = root if isinstance(root, list) else None
    if arr is None:
        for k in ("channels", "data", "items", "results"):
            if isinstance(root.get(k), list): arr = root[k]; break
    if arr is None: return []
    out = []
    for o in arr:
        u = first(o, ALIASES["url"])
        if not u: continue
        nm = first(o, ALIASES["name"]) or u
        out.append({"name": nm, "category": first(o, ALIASES["category"]),
                    "logo": first(o, ALIASES["logo"]), "proto": proto_for(u), "streams": [u]})
    return out


def main():
    checks = []
    def ok(name, cond, detail=""):
        checks.append(cond)
        print(("PASS " if cond else "FAIL ") + name + ((" :: " + str(detail)) if detail else ""))

    m3u = (FIX / "sample.m3u").read_text(encoding="utf-8")
    parsed = parse_m3u(m3u)
    ok("M3U parses 4 entries", len(parsed) == 4, len(parsed))
    ok("names in order", [c["name"] for c in parsed] == ["ESPN HD", "BBC News", "ESPN", "Cinema One"],
       [c["name"] for c in parsed])
    ok("ESPN HD logo parsed", parsed[0]["logo"] == "https://logos.example.com/espn.png")
    ok("ESPN HD proto hls", parsed[0]["proto"] == "hls")
    ok("Cinema One proto dash", parsed[3]["proto"] == "dash")
    ok("tvg-id attribute captured", parsed[0]["attrs"].get("tvg-id") == "espn.us")

    dd = dedupe(parsed)
    ok("dedup collapses ESPN HD + ESPN", len(dd) == 3, len(dd))
    espn = next(c for c in dd if channel_name(c["name"]) == "espn")
    ok("merged ESPN keeps logo", espn["logo"] == "https://logos.example.com/espn.png")
    ok("merged ESPN has one stream", len(espn["streams"]) == 1, len(espn["streams"]))

    # query-token refs are duplicates
    tok = dedupe([
        {"id": make_id("ESPN", "https://h/e/master.m3u8?token=1"), "name": "ESPN", "category": None,
         "logo": None, "proto": "hls", "streams": ["https://h/e/master.m3u8?token=1"], "attrs": {}},
        {"id": make_id("ESPN", "https://h/e/master.m3u8?token=2"), "name": "ESPN", "category": None,
         "logo": None, "proto": "hls", "streams": ["https://h/e/master.m3u8?token=2"], "attrs": {}},
    ])
    ok("query tokens ignored for identity", len(tok) == 1, len(tok))

    js = (FIX / "sample_channels.json").read_text(encoding="utf-8")
    jp = parse_json(js)
    ok("JSON drops entry without url", len(jp) == 2, len(jp))
    ok("JSON name/title aliases", [c["name"] for c in jp] == ["Sky Sports", "Fox Sports"], [c["name"] for c in jp])
    ok("JSON genre->category alias", jp[1]["category"] == "Sports", jp[1]["category"])

    passed = sum(checks)
    print(f"\n{passed}/{len(checks)} algorithm checks passed")
    sys.exit(0 if passed == len(checks) else 1)


if __name__ == "__main__":
    main()
