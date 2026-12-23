from __future__ import annotations

import asyncio
import ipaddress
import json
import os
import secrets
import socket
import sqlite3
import time
import uuid
from datetime import datetime, timezone
from typing import Any
from urllib.parse import urljoin, urlsplit, urlunsplit
from urllib.robotparser import RobotFileParser

import httpx
from dotenv import load_dotenv
from fastapi import Depends, FastAPI, Header, HTTPException, Request
from pydantic import BaseModel, Field, field_validator
from playwright.async_api import async_playwright

load_dotenv()

DB_PATH = os.getenv("DISCOVERY_DB_PATH", "./discovery.sqlite3")
TAVILY_API_KEY = os.getenv("TAVILY_API_KEY", "")
API_KEY = os.getenv("DISCOVERY_API_KEY", "")
MAX_PAGES = max(1, min(int(os.getenv("DISCOVERY_MAX_PAGES", "30")), 100))
PAGE_TIMEOUT_MS = max(3000, min(int(os.getenv("DISCOVERY_PAGE_TIMEOUT_MS", "15000")), 30000))
USER_AGENT = "SportzXDiscoveryResearch/1.0 (+authorized-public-page-inspection)"
MIN_HOST_INTERVAL = 1.0      # seconds between page visits to one host
MAX_CRAWL_DELAY = 60.0       # longer robots.txt delays skip the site instead of stalling a job
ROBOTS_TTL = 3600.0
MAX_REDIRECTS = 5
app = FastAPI(title="SportzX Discovery Service", version="0.1.0")
browser_slots = asyncio.Semaphore(2)


def now() -> str:
    return datetime.now(timezone.utc).isoformat()


def db() -> sqlite3.Connection:
    os.makedirs(os.path.dirname(os.path.abspath(DB_PATH)), exist_ok=True)
    conn = sqlite3.connect(DB_PATH)
    conn.row_factory = sqlite3.Row
    return conn


def init_db() -> None:
    with db() as conn:
        conn.executescript("""
        CREATE TABLE IF NOT EXISTS jobs (
          id TEXT PRIMARY KEY, query TEXT NOT NULL, status TEXT NOT NULL,
          approved_hosts TEXT NOT NULL, created_at TEXT NOT NULL,
          updated_at TEXT NOT NULL, error TEXT
        );
        -- Remove legacy provider-result storage; search responses are processed in memory only.
        DROP TABLE IF EXISTS candidates;
        CREATE TABLE IF NOT EXISTS findings (
          id INTEGER PRIMARY KEY AUTOINCREMENT, job_id TEXT NOT NULL,
          page_url TEXT NOT NULL, status_code INTEGER, title TEXT NOT NULL,
          player_hints TEXT NOT NULL, media_references TEXT NOT NULL,
          iframe_urls TEXT NOT NULL, request_hosts TEXT NOT NULL,
          inspected_at TEXT NOT NULL, error TEXT,
          UNIQUE(job_id, page_url)
        );
        CREATE INDEX IF NOT EXISTS findings_job_idx ON findings(job_id);
        """)
init_db()


async def require_api_key(request: Request, x_api_key: str | None = Header(default=None)) -> None:
    if not API_KEY:
        # Without a key, only this computer may use the service.
        client = request.client.host if request.client else ""
        try:
            local = ipaddress.ip_address(client).is_loopback
        except ValueError:
            local = False
        if not local:
            raise HTTPException(status_code=401,
                                detail="Set DISCOVERY_API_KEY on the backend to allow other devices")
        return
    if API_KEY and (not x_api_key or not secrets.compare_digest(x_api_key, API_KEY)):
        raise HTTPException(status_code=401, detail="Invalid or missing API key")


class JobRequest(BaseModel):
    query: str = Field(min_length=2, max_length=200)
    approved_hosts: list[str] = Field(min_length=1, max_length=20)
    limit: int = Field(default=10, ge=1, le=20)

    @field_validator("approved_hosts")
    @classmethod
    def normalize_hosts(cls, hosts: list[str]) -> list[str]:
        normalized: list[str] = []
        for raw in hosts:
            host = raw.strip().lower().rstrip(".")
            if not host or "/" in host or ":" in host or "@" in host:
                raise ValueError("Provide exact hostnames only, without scheme, path, or port")
            if host not in normalized:
                normalized.append(host)
        return normalized


class SuggestionRequest(BaseModel):
    category: str = Field(min_length=2, max_length=60, pattern=r"^[\w &/+-]+$")
    limit: int = Field(default=20, ge=1, le=20)


def clean_url(raw: str) -> str | None:
    try:
        parts = urlsplit(raw)
        if (parts.scheme not in ("http", "https") or not parts.hostname
                or parts.username is not None or parts.password is not None):
            return None
        # Never retain query strings or fragments: they can contain session tokens.
        return urlunsplit((parts.scheme, parts.netloc, parts.path or "/", "", ""))
    except ValueError:
        return None


async def assert_public_host(host: str) -> None:
    if host == "localhost" or host.endswith((".localhost", ".local", ".internal")):
        raise ValueError("Local and internal hosts are not crawlable")
    try:
        records = await asyncio.get_running_loop().getaddrinfo(host, None, type=socket.SOCK_STREAM)
    except socket.gaierror as exc:
        raise ValueError("Hostname could not be resolved") from exc
    addresses = {record[4][0].split("%", 1)[0] for record in records}
    if not addresses:
        raise ValueError("Hostname has no address")
    for value in addresses:
        address = ipaddress.ip_address(value)
        if not address.is_global:
            raise ValueError("Private, loopback, link-local, and reserved addresses are blocked")


def http_client() -> httpx.AsyncClient:
    return httpx.AsyncClient(timeout=5, follow_redirects=False, headers={"User-Agent": USER_AGENT})


# origin -> (expiry, rules); None means the site must not be crawled.
robots_cache: dict[str, tuple[float, RobotFileParser | None]] = {}


async def fetch_robots(origin: str) -> RobotFileParser | None:
    """Rules for an origin, or None when they forbid crawling or can't be checked."""
    parser = RobotFileParser()
    url = f"{origin}/robots.txt"
    try:
        async with http_client() as client:
            for _ in range(MAX_REDIRECTS + 1):
                await assert_public_host((urlsplit(url).hostname or "").lower())
                response = await client.get(url)
                if response.is_redirect:
                    url = urljoin(url, response.headers["location"])
                    if clean_url(url) is None:
                        return None
                    continue
                if response.status_code == 200:
                    parser.parse(response.text.splitlines())
                    return parser
                # A missing file means no rules. Refusals, throttling, and server errors mean stop.
                if response.status_code in (401, 403, 429) or response.status_code >= 500:
                    return None
                parser.parse([])
                return parser
    except (httpx.HTTPError, ValueError):
        return None
    return None


async def robots_rules(url: str) -> RobotFileParser | None:
    parts = urlsplit(url)
    origin = f"{parts.scheme}://{parts.netloc}"
    cached = robots_cache.get(origin)
    if cached and cached[0] > time.monotonic():
        return cached[1]
    rules = await fetch_robots(origin)
    robots_cache[origin] = (time.monotonic() + ROBOTS_TTL, rules)
    return rules


async def robots_allows(url: str) -> bool:
    rules = await robots_rules(url)
    return rules is not None and rules.can_fetch(USER_AGENT, url)


next_visit: dict[str, float] = {}


async def wait_for_turn(url: str) -> None:
    """Space out visits to one host, honoring its robots.txt Crawl-delay."""
    rules = await robots_rules(url)
    delay = max(MIN_HOST_INTERVAL, float((rules and rules.crawl_delay(USER_AGENT)) or 0))
    if delay > MAX_CRAWL_DELAY:
        raise ValueError("robots.txt asks for a longer crawl delay than this service supports")
    host = (urlsplit(url).hostname or "").lower()
    current = time.monotonic()
    turn = max(current, next_visit.get(host, 0.0))
    next_visit[host] = turn + delay      # reserve before sleeping, so parallel jobs queue up
    await asyncio.sleep(turn - current)


async def assert_crawlable(url: str, approved_hosts: set[str]) -> None:
    host = (urlsplit(url).hostname or "").lower()
    if host not in approved_hosts:
        raise ValueError(f"{host or 'This address'} is not on the approved list")
    await assert_public_host(host)
    if not await robots_allows(url):
        raise ValueError("robots.txt disallows inspection or could not be checked")


async def resolve_redirects(url: str, approved_hosts: set[str]) -> str:
    """Follow redirects one hop at a time, so none can leave the approved hosts."""
    async with http_client() as client:
        for _ in range(MAX_REDIRECTS + 1):
            await assert_crawlable(url, approved_hosts)
            await wait_for_turn(url)
            async with client.stream("GET", url) as response:   # headers only; body is not read
                if not response.is_redirect:
                    return url
                target = urljoin(url, response.headers["location"])
            if clean_url(target) is None:
                raise ValueError("Page redirects to an unsupported address")
            url = target
    raise ValueError("Too many redirects")


def extract_search_urls(payload: dict[str, Any], limit: int) -> list[str]:
    """Extract only clean URLs from Tavily; never retain titles or snippets."""
    urls: list[str] = []
    for item in payload.get("results", []):
        if not isinstance(item, dict):
            continue
        url = clean_url(str(item.get("url", "")))
        if url and url not in urls:
            urls.append(url)
        if len(urls) >= limit:
            break
    return urls


async def tavily_search(query: str, limit: int) -> list[str]:
    if not TAVILY_API_KEY:
        raise RuntimeError("TAVILY_API_KEY is not configured on the backend")
    async with httpx.AsyncClient(timeout=15, follow_redirects=False) as client:
        response = await client.post(
            "https://api.tavily.com/search",
            json={
                "query": query,
                "max_results": limit,
                "search_depth": "basic",
                "include_answer": False,
                "include_raw_content": False,
            },
            headers={
                "Authorization": f"Bearer {TAVILY_API_KEY}",
                "Accept": "application/json",
                "Content-Type": "application/json",
            },
        )
    response.raise_for_status()
    return extract_search_urls(response.json(), limit)


def suggest_hosts(urls: list[str]) -> list[dict[str, str]]:
    """One suggestion per hostname, in search order."""
    found: dict[str, str] = {}
    for url in urls:
        host = (urlsplit(url).hostname or "").lower()
        if host:
            found.setdefault(host, url)
    return [{"host": host, "url": url} for host, url in found.items()]


def failed_finding(url: str, error: str, status: int | None = None, blocked: int = 0) -> dict[str, Any]:
    return {"page_url": clean_url(url), "status_code": status, "title": "",
            "player_hints": [], "media_references": [], "iframe_urls": [],
            "request_hosts": [], "blocked_external_requests": blocked,
            "video_count": 0, "error": error[:500]}


async def inspect_page(browser: Any, url: str, approved_hosts: set[str]) -> dict[str, Any]:
    requested = url
    try:
        url = await resolve_redirects(url, approved_hosts)
        await wait_for_turn(url)
    except (ValueError, httpx.HTTPError) as exc:
        # Report this page and let the job carry on with the others.
        return failed_finding(requested, str(exc) or type(exc).__name__)

    context = await browser.new_context(
        user_agent=USER_AGENT, java_script_enabled=True,
        ignore_https_errors=False, service_workers="block",
    )
    page = await context.new_page()
    request_urls: set[str] = set()
    blocked: list[str] = []

    async def guard_request(route: Any) -> None:
        request_url = route.request.url
        safe = clean_url(request_url)
        req_host = (urlsplit(request_url).hostname or "").lower()
        if not safe or req_host not in approved_hosts:
            if safe:
                blocked.append(safe)
            await route.abort()
            return
        try:
            await assert_public_host(req_host)
        except ValueError:
            blocked.append(safe)
            await route.abort()
            return
        request_urls.add(safe)
        await route.continue_()

    await context.route("**/*", guard_request)
    status: int | None = None
    try:
        response = await page.goto(url, wait_until="domcontentloaded", timeout=PAGE_TIMEOUT_MS)
        status = response.status if response else None
        await page.wait_for_timeout(1200)
        # Scripts can navigate too: keep nothing from a page that left the approved hosts.
        if (urlsplit(page.url).hostname or "").lower() not in approved_hosts:
            raise ValueError("Page navigated outside the approved hosts")
        data = await page.evaluate("""() => {
          const unique = values => [...new Set(values.filter(Boolean))];
          const media = unique([
            ...[...document.querySelectorAll('video, audio, source')].map(x => x.currentSrc || x.src),
            ...performance.getEntriesByType('resource').map(x => x.name)
              .filter(x => /\\.(m3u8|mpd|mp4|m4v|webm)(?:[?#]|$)/i.test(x))
          ]);
          const players = ['video.js','videojs','jwplayer','shaka-player','dash.js','hls.js','plyr','clappr'];
          const text = document.documentElement ? document.documentElement.innerHTML.toLowerCase() : '';
          return {
            title: document.title || '',
            media,
            iframes: unique([...document.querySelectorAll('iframe')].map(x => x.src)),
            video_count: document.querySelectorAll('video').length,
            player_hints: players.filter(x => text.includes(x)),
          };
        }""")
        media = []
        for raw in data.get("media", []):
            safe = clean_url(str(raw))
            if not safe:
                continue
            path = urlsplit(safe).path.lower()
            fmt = ("hls" if path.endswith(".m3u8") else
                   "dash" if path.endswith(".mpd") else
                   "progressive" if path.endswith((".mp4", ".m4v", ".webm", ".mov")) else None)
            if fmt:
                media.append({"url": safe, "format": fmt})
        iframe_urls = [safe for raw in data.get("iframes", [])
                       if (safe := clean_url(str(raw))) is not None]
        return {
            "page_url": clean_url(requested), "status_code": status,
            "title": str(data.get("title", ""))[:300],
            "player_hints": sorted(set(data.get("player_hints", []))),
            "media_references": media,
            "iframe_urls": iframe_urls,
            "request_hosts": sorted({urlsplit(x).hostname or "" for x in request_urls}),
            "blocked_external_requests": len(blocked),
            "video_count": int(data.get("video_count", 0)),
            "error": None,
        }
    except Exception as exc:
        return failed_finding(requested, str(exc), status, len(blocked))
    finally:
        await context.close()


async def run_job(job_id: str, query: str, approved_hosts: list[str], limit: int) -> None:
    hosts = set(approved_hosts)
    with db() as conn:
        conn.execute("UPDATE jobs SET status='running', updated_at=? WHERE id=?", (now(), job_id))
    try:
        # Keep Tavily's response in memory only. Persist approved page inspections,
        # not provider titles, snippets, scores, or raw search payloads.
        search_urls = await tavily_search(query, limit)
        queue = [
            url for url in search_urls
            if (urlsplit(url).hostname or "").lower() in hosts
        ]

        async with async_playwright() as p:
            browser = await p.chromium.launch(headless=True, args=["--no-sandbox"])
            try:
                visited: set[str] = set()
                while queue and len(visited) < MAX_PAGES:
                    url = queue.pop(0)
                    if url in visited:
                        continue
                    visited.add(url)
                    async with browser_slots:
                        finding = await inspect_page(browser, url, hosts)
                    with db() as conn:
                        conn.execute("""INSERT OR REPLACE INTO findings
                          (job_id,page_url,status_code,title,player_hints,media_references,
                           iframe_urls,request_hosts,inspected_at,error)
                          VALUES(?,?,?,?,?,?,?,?,?,?)""",
                          (job_id, finding["page_url"], finding["status_code"], finding["title"],
                           json.dumps(finding["player_hints"]), json.dumps(finding["media_references"]),
                           json.dumps(finding["iframe_urls"]), json.dumps(finding["request_hosts"]),
                           now(), finding["error"]))
                    # Only same-approved-host links can be added in later iterations.
                    # The browser's DOM is not used as an unrestricted recursive URL source.
                with db() as conn:
                    conn.execute("UPDATE jobs SET status='completed', updated_at=? WHERE id=?",
                                 (now(), job_id))
            finally:
                await browser.close()
    except Exception as exc:
        with db() as conn:
            conn.execute("UPDATE jobs SET status='failed', error=?, updated_at=? WHERE id=?",
                         (str(exc)[:1000], now(), job_id))


@app.get("/health")
async def health() -> dict[str, str]:
    return {"status": "ok", "service": "sportzx-discovery"}


@app.post("/suggestions", dependencies=[Depends(require_api_key)])
async def suggest_sites(request: SuggestionRequest) -> list[dict[str, str]]:
    """Search the web for sites in a category. Nothing is visited or trusted here:
    the operator reviews the hostnames and approves the ones to inspect."""
    query = f"official broadcaster website free live stream {request.category} channels"
    try:
        return suggest_hosts(await tavily_search(query, request.limit))
    except RuntimeError as exc:
        raise HTTPException(status_code=503, detail=str(exc)) from exc
    except httpx.HTTPError as exc:
        raise HTTPException(status_code=502, detail="Web search failed") from exc


@app.post("/jobs", dependencies=[Depends(require_api_key)], status_code=202)
async def create_job(request: JobRequest) -> dict[str, str]:
    job_id = str(uuid.uuid4())
    timestamp = now()
    with db() as conn:
        conn.execute("INSERT INTO jobs VALUES(?,?,?,?,?,?,NULL)",
                     (job_id, request.query, "queued", json.dumps(request.approved_hosts),
                      timestamp, timestamp))
    asyncio.create_task(run_job(job_id, request.query, request.approved_hosts, request.limit))
    return {"id": job_id, "status": "queued"}


@app.get("/jobs", dependencies=[Depends(require_api_key)])
async def list_jobs() -> list[dict[str, Any]]:
    with db() as conn:
        rows = conn.execute("SELECT * FROM jobs ORDER BY created_at DESC LIMIT 100").fetchall()
    return [{**dict(row), "approved_hosts": json.loads(row["approved_hosts"])} for row in rows]


@app.get("/jobs/{job_id}", dependencies=[Depends(require_api_key)])
async def get_job(job_id: str) -> dict[str, Any]:
    with db() as conn:
        row = conn.execute("SELECT * FROM jobs WHERE id=?", (job_id,)).fetchone()
    if not row:
        raise HTTPException(status_code=404, detail="Job not found")
    result = dict(row)
    result["approved_hosts"] = json.loads(result["approved_hosts"])
    return result


@app.get("/jobs/{job_id}/findings", dependencies=[Depends(require_api_key)])
async def get_findings(job_id: str) -> list[dict[str, Any]]:
    with db() as conn:
        exists = conn.execute("SELECT 1 FROM jobs WHERE id=?", (job_id,)).fetchone()
        if not exists:
            raise HTTPException(status_code=404, detail="Job not found")
        rows = conn.execute("SELECT * FROM findings WHERE job_id=? ORDER BY inspected_at", (job_id,)).fetchall()
    output = []
    for row in rows:
        item = dict(row)
        for field in ("player_hints", "media_references", "iframe_urls", "request_hosts"):
            item[field] = json.loads(item[field])
        output.append(item)
    return output
