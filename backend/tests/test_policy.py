import ipaddress
import pytest

from app.main import JobRequest, clean_url, extract_search_urls


def test_clean_url_removes_query_and_fragment():
    assert clean_url("https://example.org/live.m3u8?token=secret#part") == "https://example.org/live.m3u8"
    assert clean_url("file:///etc/passwd") is None
    assert clean_url("https://user:pass@example.org/private") is None


def test_job_requires_exact_hostnames():
    request = JobRequest(query="sports broadcast technology", approved_hosts=["Example.org", "example.org"])
    assert request.approved_hosts == ["example.org"]


@pytest.mark.parametrize("host", ["https://example.org/path", "example.org:443", "user@example.org"])
def test_rejects_host_values_that_are_not_hostnames(host):
    with pytest.raises(ValueError):
        JobRequest(query="valid query", approved_hosts=[host])


def test_private_address_is_not_global():
    assert not ipaddress.ip_address("127.0.0.1").is_global
    assert not ipaddress.ip_address("10.0.0.1").is_global


def test_tavily_results_are_reduced_to_clean_urls_only():
    payload = {
        "results": [
            {"url": "https://example.org/watch?token=secret", "title": "Sensitive title", "content": "snippet"},
            {"url": "https://example.org/watch", "title": "Duplicate"},
            {"url": "javascript:alert(1)", "title": "Invalid"},
            {"url": "https://second.example/live"},
        ]
    }
    assert extract_search_urls(payload, 10) == [
        "https://example.org/watch",
        "https://second.example/live",
    ]


def test_tavily_results_respect_requested_limit():
    payload = {"results": [
        {"url": "https://one.example/"}, {"url": "https://two.example/"},
    ]}
    assert extract_search_urls(payload, 1) == ["https://one.example/"]
