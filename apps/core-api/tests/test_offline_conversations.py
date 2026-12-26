from uuid import uuid4

import pytest
from fastapi.testclient import TestClient
from pydantic import ValidationError

from main import create_app
from offline_contracts import RunCreate, offline_enabled
from offline_handlers import create_offline_worker


def test_default_off(monkeypatch):
    monkeypatch.delenv("PYTHON_OFFLINE_EXECUTION_ENABLED",raising=False)
    assert not offline_enabled()
    with TestClient(create_app()) as client:
        assert client.get("/v1/offline/threads",params={"workspace_id":str(uuid4())}).status_code==404
    with pytest.raises(RuntimeError,match="disposable"):
        create_offline_worker(None)


def test_guard(monkeypatch):
    monkeypatch.setenv("PYTHON_OFFLINE_EXECUTION_ENABLED","true")
    monkeypatch.setenv("RUNNER_ENVIRONMENT","github-hosted")
    monkeypatch.setenv("SUPABASE_URL","https://example.supabase.co")
    assert not offline_enabled()
    monkeypatch.setenv("SUPABASE_URL","http://127.0.0.1:55433")
    assert offline_enabled()
    monkeypatch.setenv("RUNNER_ENVIRONMENT","self-hosted")
    assert not offline_enabled()


@pytest.mark.parametrize("models",[["openrouter/paid"],["fixture/alpha","fixture/alpha"],["fixture/alpha"]])
def test_comparison_validation(models):
    with pytest.raises(ValidationError):
        RunCreate(workspace_id=uuid4(),id=uuid4(),prompt="Fixture",models=models)


def test_unicode_input_bound():
    with pytest.raises(ValidationError):
        RunCreate(workspace_id=uuid4(),id=uuid4(),thread_id=uuid4(),prompt="😀"*1001,models=["fixture/alpha"])


def test_requires_auth_on_enabled_route(monkeypatch):
    monkeypatch.setenv("PYTHON_OFFLINE_EXECUTION_ENABLED","true")
    monkeypatch.setenv("RUNNER_ENVIRONMENT","github-hosted")
    monkeypatch.setenv("SUPABASE_URL","http://127.0.0.1:55433")
    with TestClient(create_app()) as client:
        assert client.get("/v1/offline/threads",params={"workspace_id":str(uuid4())}).status_code==401
