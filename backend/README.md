# SportzX Discovery Backend

A separately runnable FastAPI + Playwright service. It uses Tavily Search to
find candidate pages, then inspects only exact hostnames explicitly approved
by the operator.

## Configure and run locally

```bash
cd backend
python -m venv .venv
# Windows: .venv\\Scripts\\activate
# macOS/Linux: source .venv/bin/activate
pip install -r requirements.txt
playwright install chromium
cp .env.example .env
# Edit .env with TAVILY_API_KEY and a long random DISCOVERY_API_KEY.
uvicorn app.main:app --reload --port 8080
```

Get a Tavily API key at https://app.tavily.com/. Tavily currently offers
1,000 free API credits each month without requiring a credit card. The key
belongs only in the backend environment; never put it in the iOS app or commit
it to Git.

The API is available at `http://127.0.0.1:8080`; interactive docs are at
`/docs`. To use it from a phone on the same network, set `DISCOVERY_API_KEY`, add
`--host 0.0.0.0` to the `uvicorn` command, and enter this computer's network
address in the app. Without a key, only requests from this computer are accepted,
so Docker needs a key too. Keep the service behind a private network or
authenticated reverse proxy in production.

## Docker

```bash
docker build -t sportzx-discovery .
docker run --rm -p 8080:8080 --env-file .env -v sportzx-data:/data sportzx-discovery
```

## API

- `GET /health` — liveness check.
- `POST /suggestions` — search a category and return hostnames to review. Visits none of them.
- `POST /jobs` — submit a Tavily search and inspect approved results.
- `GET /jobs` — recent jobs.
- `GET /jobs/{id}` — job state.
- `GET /jobs/{id}/findings` — persisted inspection findings.

Example request:

```json
{"query":"public sports broadcast player technology","approved_hosts":["example.org"],"limit":10}
```

Tavily is called from the backend using its Search REST API. The full search
response is processed in memory; raw provider payloads, titles, snippets, and
scores are not written to SQLite. Only URLs whose exact hostname is on the
approved list are sent to the browser inspector. The approved page URL and
derived inspection findings are stored so the app can show the results.
Query strings and fragments are stripped before URLs are persisted to avoid
retaining session tokens. Existing legacy candidate-result rows are dropped
during database initialization.

## Safety boundary and limitations

The service does not attempt to bypass authentication, DRM, paywalls, CAPTCHA,
geo-restrictions, or other access controls. It respects `robots.txt`
(including `Crawl-delay`, with at least one second between visits to a host), keeps
page redirects on approved hosts, rejects
non-public DNS destinations, limits page counts and timeouts, and only inspects
the approved exact hostname. Media references are technical observations, not
claims of authorization or playback compatibility. It does not download media
segments or expose a stream relay.

The browser worker is a first vertical slice: it inspects Tavily search-result
pages but does not yet recursively follow page links, run recurring schedules,
or perform device-side AVPlayer compatibility tests. Those remain separate
engineering tasks. The browser request policy currently blocks third-party
hosts, which can prevent some pages from loading all of their scripts or player
assets; findings should be treated as best-effort observations.
