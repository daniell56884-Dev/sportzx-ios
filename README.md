# SportzX — native iOS streaming app + StreamKit aggregation engine

A clean SwiftUI app (iOS 17+) for `com.sportzx.live`, built from the ground up,
backed by **StreamKit** — an extensible IPTV/HLS aggregation engine. Channels come
from sources **you add, opt into, or configure** (your own playlists, a provider
API you run, or opt-in public directories). The iOS app exposes a Tavily-backed web-discovery workspace under Sources > Discover sites on the web. Search runs on a separately hosted backend; only exact hostnames the operator explicitly approves are inspected. The Tavily API key remains server-side. It never bypasses auth, DRM, paywalls, or other access controls.

> This is your own app against sources you are authorized to use. You are
> responsible for the licensing/legality of any source you add; the engine
> enforces the technical guardrails (robots.txt, per-host rate limiting, and
> probe-only verification that never downloads or redistributes media).

## What works

- **Aggregation engine (StreamKit, pure Swift, unit-tested):** adapters for M3U/
  M3U8 playlists and JSON channel APIs; metadata extraction (name, logo, category,
  language, country); global de-duplication; probe-based validation that classifies
  HLS/DASH/progressive and marks availability (available / offline / expired /
  not-checked) **without downloading media**; persistent source store with
  provenance, confidence, last-verified, and error history; opt-in public directory
  registry; refresh.
- **Scoped web discovery backend:** Tavily Search integration, exact-host allowlisting,
  bounded public-page inspection in Playwright/Chromium, video/iframe detection,
  common player hints, and HLS/DASH/progressive reference detection. Raw Tavily
  search payloads, titles, snippets, and scores are not persisted. Only approved
  hostnames are inspected; media references are observations and are not fetched.
- **App UI:** Home (search + category chips + recently-watched + grid), Live TV,
  Categories, Favorites, and a **Sources** tab to add playlists, enable opt-in
  directories, see per-source health, toggle, refresh, and remove. Channel detail
  with availability + protocol, alternate streams, and favorite/recently-watched.
- **Playback:** native `AVPlayerViewController` — HLS + progressive, system
  controls, fullscreen, landscape, Picture-in-Picture, AirPlay, and a visible error
  message on failure (never a silent dead player). DASH is flagged as unsupported by
  AVPlayer (needs a licensed DASH player).

## iPhone Duo

- CI builds with **Xcode 27.3 / iOS 27.3 SDK**. Apple gives an app the Duo's entire
  screen only when it is built with the iOS 27.1 SDK or later.
- Card grids split evenly around the fold, and channel detail puts artwork and
  controls on opposite sides of it (`SportzX/FoldLayout.swift`).
- Layout follows size classes and the system's reserved regions, not hard-coded
  screen sizes, so it adapts to both displays and Split View.
- CI launches the app on the iPhone Duo simulator and uploads `duo-screenshots`.

## Layout

```
project.yml                         XcodeGen project (app + local package)
.github/workflows/ios.yml           CI: tests, unsigned IPA, iPhone Duo check (macOS)
.github/workflows/engine-linux.yml  CI: engine tests and app syntax check (Linux)
tools/make_icon.py                  Regenerate the app icon (optional)
tools/verify_streamkit.py           Portable algorithm check (parsers/dedup) — runs anywhere
Packages/StreamKit/                 The engine (Swift package)
  Sources/StreamKit/                Models, Parsing, Adapters, Discovery, Validation, Store, Engine
  Tests/StreamKitTests/             XCTest suite + fixtures
SportzX/                            The iOS app
  SportzXApp.swift, ContentView.swift, Screens.swift, AppModel.swift,
  PlayerView.swift, Theme.swift, Assets.xcassets/
```

## Testing — where it actually happens

- **Engine algorithms** are verified portably here: `python tools/verify_streamkit.py`
  mirrors the exact parse/normalize/dedup rules against the test fixtures (13/13).
- **Swift unit tests** run on Linux and Mac CI: `cd Packages/StreamKit && swift test`
  (parser metadata, dedup/merge, validator availability + no-false-positives, and an
  end-to-end engine test with a mock HTTP client).
- **The app** compiles on CI with Xcode 26. The Xcode 27.3 build, which includes the
  iPhone Duo layout code, runs in the `ipa` and `duo-simulator` jobs; check the latest
  run for their status.
- Playback on a real device has to be tested by hand.

## Build it on GitHub (no Mac needed)

The workflow runs the tests and builds an **unsigned IPA** on a macOS runner;
your sideloader signs it with your Apple ID at install.

1. Push **the contents of this `ios-app` folder as the repo root** (so `project.yml`
   and `.github/` are top-level).
2. The **Build SportzX iOS** workflow runs on push to `main` (or run it manually).
3. Open the run → **Artifacts** → download `SportzX-unsigned-ipa`.
4. Sideload (Sideloadly / SideStore), enable Developer Mode; free Apple ID signatures
   last 7 days.

## Build locally (Mac)

```bash
brew install xcodegen
cd Packages/StreamKit && swift test   # engine tests
cd ../.. && xcodegen generate && open SportzX.xcodeproj
```

## Add your sources

Open the **Sources** tab:
- Paste an M3U/M3U8 or JSON playlist URL you own/are authorized to use → **Add &
  verify**. The engine fetches, parses, de-dupes, probes a sample, and stores it.
- Or **enable** an opt-in public directory (off by default).
- **Refresh all** re-fetches and re-validates; per-source health shows availability,
  confidence, last-verified, and recent errors.

## Extending the engine

Add a `SourceAdapter` (see `Adapters/SourceAdapter.swift`) for a new authorized
source type — the app isn't rewritten. Adapters must use the provided `HTTPClient`
(robots + rate limits) and must never bypass authentication, DRM, or paywalls.


## Tavily discovery backend

The repository includes a separately runnable FastAPI + Playwright service under
`backend/`. It searches with Tavily, inspects only explicitly approved exact
hostnames in Chromium, records player hints and observable media references,
and exposes job/findings API endpoints. The Tavily API key is configured only
on the backend as `TAVILY_API_KEY`; it is never stored in the iOS app.

See [backend/README.md](backend/README.md) for setup, Docker usage, API examples,
and the security boundary. In Sources > Discover sites on the web, configure the backend URL and
its `DISCOVERY_API_KEY`. Pick a category to get site suggestions, then approve
exact hostnames before running a search. Backend tests run in the dedicated Discovery backend tests GitHub
Actions workflow.
