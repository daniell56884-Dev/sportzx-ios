import ipaddress
import pytest

from app.main import JobRequest, clean_url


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
