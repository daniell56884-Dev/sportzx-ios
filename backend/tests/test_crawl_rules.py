import asyncio

import httpx
import pytest
from fastapi.testclient import TestClient

from app import main

HOSTS = {"example.org", "www.example.org"}


@pytest.fixture
def site(monkeypatch):
    """Serve fake pages, skip DNS and waiting, and record what is requested."""
    pages: dict[str, httpx.Response] = {}
    requested: list[str] = []
    sleeps: list[float] = []

    def handler(request: httpx.Request) -> httpx.Response:
        requested.append(str(request.url))
        status, headers, text = pages.get(str(request.url), (404, {}, ""))
        return httpx.Response(status, headers=headers, text=text)

    async def public(host: str) -> None:
        if host.startswith("internal"):
            raise ValueError("blocked")

    async def sleep(seconds: float) -> None:
        sleeps.append(seconds)

    monkeypatch.setattr(main, "http_client", lambda: httpx.AsyncClient(
        transport=httpx.MockTransport(handler), follow_redirects=False))
    monkeypatch.setattr(main, "assert_public_host", public)
    monkeypatch.setattr(main.asyncio, "sleep", sleep)
    main.robots_cache.clear()
    main.next_visit.clear()
    return pages, requested, sleeps


def allowed(url: str) -> bool:
    return asyncio.run(main.robots_allows(url))


def test_robots_rules_are_obeyed_and_fetched_once(site):
    pages, requested, _ = site
    pages["https://example.org/robots.txt"] = (200, {}, "User-agent: *\nDisallow: /private")
    assert allowed("https://example.org/live")
    assert not allowed("https://example.org/private/live")
    assert requested == ["https://example.org/robots.txt"]


@pytest.mark.parametrize("status,expected", [(404, True), (401, False), (403, False), (429, False), (503, False)])
def test_robots_status_handling(site, status, expected):
    site[0]["https://example.org/robots.txt"] = (status, {}, "")
    assert allowed("https://example.org/live") is expected


def test_redirected_robots_file_is_read(site):
    pages, _, _ = site
    pages["https://example.org/robots.txt"] = (301, {"location": "https://www.example.org/robots.txt"}, "")
    pages["https://www.example.org/robots.txt"] = (200, {}, "User-agent: *\nDisallow: /")
    assert not allowed("https://example.org/live")


def test_robots_redirect_cannot_reach_internal_hosts(site):
    pages, requested, _ = site
    pages["https://example.org/robots.txt"] = (302, {"location": "http://internal.test/"}, "")
    assert not allowed("https://example.org/live")
    assert requested == ["https://example.org/robots.txt"]


def test_visits_to_one_host_are_spaced_by_crawl_delay(site, monkeypatch):
    pages, _, sleeps = site
    pages["https://example.org/robots.txt"] = (200, {}, "User-agent: *\nCrawl-delay: 7")
    monkeypatch.setattr(main.time, "monotonic", lambda: 100.0)

    async def visits():
        for _ in range(3):
            await main.wait_for_turn("https://example.org/a")
        await main.wait_for_turn("https://www.example.org/a")
    asyncio.run(visits())
    assert sleeps == [0, 7, 14, 0]


def test_excessive_crawl_delay_skips_the_site(site):
    site[0]["https://example.org/robots.txt"] = (200, {}, "User-agent: *\nCrawl-delay: 600")
    with pytest.raises(ValueError):
        asyncio.run(main.wait_for_turn("https://example.org/a"))


def test_redirects_stay_on_approved_hosts(site):
    pages, requested, _ = site
    pages["https://example.org/a"] = (302, {"location": "https://www.example.org/b"}, "")
    pages["https://www.example.org/b"] = (200, {}, "ok")
    assert asyncio.run(main.resolve_redirects("https://example.org/a", HOSTS)) == "https://www.example.org/b"

    pages["https://example.org/c"] = (302, {"location": "https://other.example/"}, "")
    with pytest.raises(ValueError, match="other.example is not on the approved list"):
        asyncio.run(main.resolve_redirects("https://example.org/c", HOSTS))
    assert not any("other.example" in url for url in requested)


def test_unapproved_page_becomes_a_finding_not_a_failed_job(site):
    finding = asyncio.run(main.inspect_page(None, "https://other.example/x", HOSTS))
    assert finding["page_url"] == "https://other.example/x"
    assert "approved list" in finding["error"]


def test_suggestions_list_each_host_once_without_visiting_it(site, monkeypatch):
    async def search(query: str, limit: int) -> list[str]:
        assert "Sports" in query
        return ["https://one.example/live", "https://one.example/other", "https://two.example/"]
    monkeypatch.setattr(main, "tavily_search", search)
    result = asyncio.run(main.suggest_sites(main.SuggestionRequest(category="Sports")))
    assert [item["host"] for item in result] == ["one.example", "two.example"]
    assert site[1] == []


def test_other_devices_need_an_api_key(monkeypatch):
    monkeypatch.setattr(main, "API_KEY", "")
    assert TestClient(main.app, client=("192.168.1.20", 5000)).get("/jobs").status_code == 401
    assert TestClient(main.app, client=("127.0.0.1", 5000)).get("/jobs").status_code == 200
    monkeypatch.setattr(main, "API_KEY", "secret")
    remote = TestClient(main.app, client=("192.168.1.20", 5000))
    assert remote.get("/jobs").status_code == 401
    assert remote.get("/jobs", headers={"X-API-Key": "secret"}).status_code == 200
