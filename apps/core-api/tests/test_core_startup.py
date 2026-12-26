"""Offline startup regression checks for the API and durable objective worker."""
from collections import Counter
from importlib import import_module
import warnings


def test_core_installs_authoritative_routes_once():
    from main import create_app
    with warnings.catch_warnings(record=True) as seen:
        warnings.simplefilter("always", RuntimeWarning)
        app = create_app()
        paths = app.openapi()["paths"]
    assert not any("was never awaited" in str(w.message) for w in seen)
    routes = Counter((method, route.path) for route in app.routes
                     for method in getattr(route, "methods", ()))
    for path in ("/v1/workflows", "/v1/workflow-schedules", "/v1/billing",
                 "/v1/entitlements", "/v1/aai/execute-plan", "/v1/autonomous/model-history"):
        assert routes["POST", path] == 1
        assert "post" in paths[path]


def test_worker_and_planning_imports():
    for module in ("aai_worker", "agent_team", "workflow_scheduler", "memory_system",
                   "objective_intake", "objective_planning"):
        import_module(module)
