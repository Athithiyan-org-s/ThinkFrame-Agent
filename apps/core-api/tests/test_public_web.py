from fastapi.testclient import TestClient

from public_web import app

client = TestClient(app)


def test_landing_identity_and_account_links():
    response = client.get("/")
    assert response.status_code == 200
    assert 'aria-label="ThinkFrame home"' in response.text
    assert "Think beyond boundaries." in response.text
    assert "One intelligent space." in response.text
    assert 'href="/login"' in response.text
    assert 'href="/signup"' in response.text
    assert "Early development" in response.text
    assert "Platform foundation" not in response.text
    assert "<script" not in response.text


def test_assets_and_security_headers():
    for path, media in (
        ("/", "text/html"),
        ("/assets/thinkframe-landing.css", "text/css"),
        ("/brand/thinkframe.svg", "image/svg+xml"),
    ):
        response = client.get(path)
        assert response.status_code == 200
        assert response.headers["content-type"].startswith(media)
        assert response.headers["cache-control"] == "no-store"
        assert response.headers["x-content-type-options"] == "nosniff"
        assert "frame-ancestors 'none'" in response.headers["content-security-policy"]
        assert client.head(path).status_code == 200


def test_no_private_api_or_auth_mutation_exposed():
    for path in ("/v1/profile", "/docs", "/openapi.json", "/login", "/signup"):
        assert client.get(path).status_code == 404
    assert client.post("/").status_code == 405
