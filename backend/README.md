# SportzX Discovery Backend

A separately runnable FastAPI + Playwright service for search-backed inspection of
public pages on exact hostnames explicitly approved by the operator.

## Run locally

```bash
cd backend
python -m venv .venv
# Windows: .venv\\Scripts\\activate
# macOS/Linux: source .venv/bin/activate
pip install -r requirements.txt
playwright install chromium
cp .env.example .env
# Set BRAVE_SEARCH_API_KEY before submitting discovery jobs.
uvicorn app.main:app --reload --port 8080
```

The API is available at `http://127.0.0.1:8080`; interactive docs are at
`/docs`. Set `DISCOVERY_API_KEY` and send it as `X-API-Key` before exposing
the service beyond localhost. Keep the service behind a private network or
authenticated reverse proxy in production.

## Docker

```bash
docker build -t sportzx-discovery .
docker run --rm -p 8080:8080 --env-file .env -v sportzx-data:/data sportzx-discovery
```

## API

- `GET /health` — liveness check.
- `POST /jobs` — queue a search and inspect approved results.
- `GET /jobs` — recent jobs.
- `GET /jobs/{id}` — job state.
- `GET /jobs/{id}/findings` — persisted findings.

Example request:

```json
{"query":"public sports broadcast player technology","approved_hosts":["example.org"],"limit":10}
```

The Brave key is held by the backend and is never sent to the iOS app. Search
results outside the exact approved-host list are stored as candidates only and
are not crawled. Browser requests to other hosts are blocked. Query strings and
fragments are stripped before URLs are persisted to avoid storing session tokens.

## Safety boundary

The service does not attempt to bypass authentication, DRM, paywalls, CAPTCHA,
geo-restrictions, or other access controls. It respects `robots.txt`, rejects
non-public DNS destinations, limits page counts and timeouts, and only inspects
the approved exact hostname. Media references are technical observations, not
claims of authorization or playback compatibility. It does not download media
segments or expose a stream relay.

The browser worker is intentionally a first vertical slice: it inspects search
result pages but does not yet recursively follow page links, run recurring
schedules, or perform device-side AVPlayer compatibility tests. Those remain
separate integration tasks.
