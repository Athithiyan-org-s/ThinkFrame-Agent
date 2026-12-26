"""Test the quota fixture guard without touching any database."""

import tomllib
from pathlib import Path

import pytest

from quota_integration_check import require_disposable_origin

CONFIG = Path(__file__).resolve().parents[3] / "supabase" / "config.toml"
with CONFIG.open("rb") as config_file:
    PORT = tomllib.load(config_file)["api"]["port"]
ORIGIN = f"http://127.0.0.1:{PORT}"


def test_accepts_configured_disposable_origin(monkeypatch):
    monkeypatch.setenv("GITHUB_ACTIONS", "true")
    monkeypatch.setenv("RUNNER_ENVIRONMENT", "github-hosted")
    require_disposable_origin(ORIGIN)


@pytest.mark.parametrize("origin", [
    "http://127.0.0.1",
    "http://127.0.0.1:1",
    f"http://localhost:{PORT}",
    f"https://127.0.0.1:{PORT}",
    f"https://example.test:{PORT}",
    f"http://127.0.0.1:{PORT}/",
    f"http://127.0.0.1:{PORT}/rest/v1/",
    f"http://127.0.0.1:{PORT}?key=fixture",
    f"http://127.0.0.1:{PORT}#fragment",
    f"http://fixture@127.0.0.1:{PORT}",
    f"http://127.0.0.1:{PORT}@example.test",
])
def test_rejects_other_origins(monkeypatch, origin):
    monkeypatch.setenv("GITHUB_ACTIONS", "true")
    monkeypatch.setenv("RUNNER_ENVIRONMENT", "github-hosted")
    with pytest.raises(RuntimeError, match="Refusing quota fixtures"):
        require_disposable_origin(origin)


@pytest.mark.parametrize(("variable", "value"), [
    ("GITHUB_ACTIONS", "false"),
    ("RUNNER_ENVIRONMENT", "self-hosted"),
    ("GITHUB_ACTIONS", ""),
    ("RUNNER_ENVIRONMENT", ""),
])
def test_rejects_non_disposable_environment(monkeypatch, variable, value):
    monkeypatch.setenv("GITHUB_ACTIONS", "true")
    monkeypatch.setenv("RUNNER_ENVIRONMENT", "github-hosted")
    monkeypatch.setenv(variable, value)
    with pytest.raises(RuntimeError, match="Refusing quota fixtures"):
        require_disposable_origin(ORIGIN)
