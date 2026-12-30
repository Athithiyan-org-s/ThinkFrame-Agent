"""Seed public metadata and exercise the real loopback Python service in CI only."""
import json
import os
import secrets
import subprocess
import sys
import time
from datetime import UTC, datetime
from pathlib import Path

import httpx

from quota_integration_check import require_disposable_origin

FIXTURE = Path(__file__).resolve().parents[2] / "packages/contracts/fixtures/model-hub.json"


def require(condition, message):
    if not condition:
        raise RuntimeError(message)


def seed(client, service, direct_only=False):
    fixture = json.loads(FIXTURE.read_text())
    stamp = datetime.now(UTC).isoformat()
    headers = {"apikey": service, "Authorization": "Bearer " + service}
    for name, rpc in (("snapshot", "store_ai_catalog_snapshot"), ("direct", "store_ai_direct_catalog_snapshot")):
        if direct_only and name == "snapshot":
            continue
        body = fixture[name]
        body["discoveredAt"] = stamp
        for model in body["models"]:
            model["discoveredAt"] = stamp
        response = client.post("/rest/v1/rpc/" + rpc, headers=headers, json={"p_catalog": body})
        require(response.is_success, "Disposable catalog fixture publication failed")


def main():
    origin = os.environ["SUPABASE_URL"]
    require_disposable_origin(origin)
    require(os.environ.get("RUNNER_ENVIRONMENT") == "github-hosted", "Refusing non-disposable registry fixture")
    public = os.environ["SUPABASE_PUBLIC_KEY"]
    service = os.environ["CORE_TEST_SERVICE_KEY"]
    with httpx.Client(base_url=origin, timeout=10, trust_env=False, follow_redirects=False) as client:
        if sys.argv[1:] == ["--seed-browser"]:
            seed(client, service)
            return
        # Existing quota acceptance has already published an OpenRouter fixture;
        # seed a separate provider without changing that accepted test state.
        seed(client, service, direct_only=True)
        token_headers = []
        for _ in range(2):
            email = f"hub-{secrets.token_hex(16)}@example.test"
            password = secrets.token_urlsafe(32)
            created = client.post("/auth/v1/admin/users",
                headers={"apikey": service, "Authorization": "Bearer " + service},
                json={"email": email, "password": password, "email_confirm": True})
            require(created.is_success, "Disposable user creation failed")
            logged = client.post("/auth/v1/token", params={"grant_type": "password"},
                headers={"apikey": public}, json={"email": email, "password": password})
            require(logged.is_success, "Disposable user login failed")
            token_headers.append({"Authorization": "Bearer " + logged.json()["access_token"]})
        # No provider keys, service key, or production transport in the core process.
        env = {**os.environ, "PYTHON_MODEL_HUB_ENABLED": "true", "PYTHON_MODEL_HUB_PREFERENCES_ENABLED": "true"}
        env.pop("CORE_TEST_SERVICE_KEY", None)
        with subprocess.Popen([sys.executable, "-m", "uvicorn", "main:app", "--host", "127.0.0.1",
                               "--port", "8002", "--no-access-log"],
                              cwd=Path(__file__).resolve().parent, env=env,
                              stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL) as core:
            try:
                with httpx.Client(base_url="http://127.0.0.1:8002", timeout=12, trust_env=False,
                                  follow_redirects=False) as api:
                    for _ in range(40):
                        try:
                            if api.get("/ready").status_code == 200:
                                break
                        except httpx.HTTPError:
                            pass
                        time.sleep(0.25)
                    require(api.get("/ready").status_code == 200, "Hub core not ready")
                    require(api.get("/v1/models").status_code == 401, "Anonymous Hub access")
                    prefs = "/v1/models/preferences"
                    command = {"providerId": "groq", "modelId": "fixture/hub-direct"}
                    require(api.get(prefs).status_code == 401, "Anonymous preferences access")
                    require(api.get(prefs, headers=token_headers[0]).json() == {"favorites": [], "recent": []},
                            "Initial preferences not empty")
                    save = api.post(prefs, headers=token_headers[0],
                                    json={**command, "action": "favorite", "favorite": True})
                    require(save.status_code == 200 and save.json()["favorites"] == [command], "Favorite save failed")
                    view = api.post(prefs, headers=token_headers[0], json={**command, "action": "view"})
                    require(view.status_code == 200 and view.json()["recent"][0]["modelId"] == command["modelId"],
                            "Recent view failed")
                    require(api.get(prefs, headers=token_headers[1]).json() == {"favorites": [], "recent": []},
                            "Cross-account preference leak")
                    require(api.post(prefs, headers=token_headers[1],
                                     json={**command, "action": "favorite", "favorite": True, "actor_id": "forged"}).status_code == 400,
                            "Forged actor accepted")
                    require(api.post(prefs, headers=token_headers[0],
                                     json={**command, "modelId": "missing", "action": "view"}).status_code == 400,
                            "Unknown model accepted")
                    saved = api.get(prefs, headers=token_headers[0]).json()
                    require(saved["favorites"] == [command] and len(saved["recent"]) == 1, "Preferences not persisted")
                    removed = api.post(prefs, headers=token_headers[0],
                                       json={**command, "action": "favorite", "favorite": False})
                    require(removed.status_code == 200 and removed.json()["favorites"] == []
                            and len(removed.json()["recent"]) == 1, "Favorite removal lost history")
                    filters = {"provider": "groq", "candidates_only": "false", "search": "direct"}
                    for headers in token_headers:
                        result = api.get("/v1/models", headers=headers, params=filters)
                        require(result.status_code == 200, "Actual private Hub list failed")
                        page = result.json()
                        require(page["matching"] == 1 and page["models"][0]["providerModelId"] == "fixture/hub-direct"
                                and page["inferenceEnabled"] is False, "Hub projection mismatch")
                        detail = api.get("/v1/models/detail", headers=headers, params={
                            "provider": "groq", "model_id": "fixture/hub-direct"})
                        require(detail.status_code == 200 and detail.json()["executable"] is False,
                                "Actual private Hub details failed")
                        require(api.get("/v1/models", headers=headers,
                            params={**filters, "input_modality": "text"}).json()["matching"] == 0,
                            "Invented direct provider capability")
                        require(api.get("/v1/models?provider=groq&provider=openrouter", headers=headers).status_code == 400,
                                "Duplicate provider accepted")
            finally:
                core.terminate()
                core.wait(timeout=10)
    print("Disposable loopback Model Hub registry list, detail, authorization and capability checks passed.")


if __name__ == "__main__":
    main()
