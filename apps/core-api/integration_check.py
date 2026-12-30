"""Integration check against disposable CI Supabase only; never hosted data."""

import asyncio
import hashlib
import os
import secrets
from concurrent.futures import ThreadPoolExecutor
from datetime import UTC, datetime, timedelta
from threading import Barrier
from uuid import UUID, uuid4

import httpx
from fastapi import HTTPException
from fastapi.testclient import TestClient

from dashboard import read_dashboard_summary
from main import authenticated_user, create_app
from quota_integration_check import require_disposable_origin


def require(condition: bool, message: str):
    if not condition:
        raise RuntimeError(message)


async def dashboard_for(origin, public_key, headers, workspace_id):
    caller_headers = {"apikey": public_key, **headers}
    async with httpx.AsyncClient(base_url=origin, timeout=5, follow_redirects=False, trust_env=False) as upstream:
        user_id = await authenticated_user(upstream, caller_headers)
        return await read_dashboard_summary(upstream, caller_headers, user_id, UUID(workspace_id))


def main():
    origin = os.environ["SUPABASE_URL"]
    public_key = os.environ["SUPABASE_PUBLIC_KEY"]
    service_key = os.environ["CORE_TEST_SERVICE_KEY"]
    require_disposable_origin(origin)
    users = []
    emails = []
    with httpx.Client(base_url=origin, timeout=10, trust_env=False, follow_redirects=False) as supabase:
        for _ in range(2):
            email = f"python-core-{uuid4()}@example.test"
            password = secrets.token_urlsafe(32)
            created = supabase.post(
                "/auth/v1/admin/users",
                headers={"apikey": service_key, "Authorization": f"Bearer {service_key}"},
                json={"email": email, "password": password, "email_confirm": True},
            )
            require(created.is_success, "Synthetic user provisioning failed")
            user_id = created.json()["id"]
            signed_in = supabase.post(
                "/auth/v1/token",
                params={"grant_type": "password"},
                headers={"apikey": public_key},
                json={"email": email, "password": password},
            )
            require(signed_in.is_success, "Synthetic sign-in failed")
            users.append((user_id, signed_in.json()["access_token"]))
            emails.append(email)
        with TestClient(create_app()) as core:
            require(core.get("/ready").status_code == 200, "Core readiness failed")
            require(core.get("/v1/workspaces").status_code == 401, "Missing token accepted")
            require(core.get("/v1/workspaces", headers={"Authorization": "Bearer invalid"}).status_code == 401, "Invalid token accepted")
            workspace_ids = []
            for user_id, token in users:
                headers = {"Authorization": f"Bearer {token}"}
                profile = core.get("/v1/profile", headers=headers)
                require(profile.status_code == 200, "Profile integration failed")
                require(profile.json()["profile"]["user_id"] == user_id, "Profile scope mismatch")
                other_id = next(uid for uid, _ in users if uid != user_id)
                listing = core.get("/v1/workspaces", headers=headers, params={"user_id": other_id})
                require(listing.status_code == 200, "Workspace integration failed")
                rows = listing.json()["workspaces"]
                require(len(rows) == 1 and rows[0]["role"] == "owner" and rows[0]["status"] == "active", "Expected one personal owner membership")
                require(rows[0]["workspaces"]["kind"] == "personal", "Wrong workspace kind")
                require(rows[0]["workspaces"]["id"] == rows[0]["workspace_id"], "Workspace relation mismatch")
                workspace_ids.append(rows[0]["workspace_id"])
                other = supabase.get(
                    "/rest/v1/workspace_members",
                    headers={"apikey": public_key, **headers},
                    params={"select": "workspace_id", "user_id": f"eq.{other_id}"},
                )
                require(other.is_success and other.json() == [], "Cross-user membership RLS failure")
            require(workspace_ids[0] != workspace_ids[1], "Cross-user workspace disclosure")

            # Exercise both new read routes under actual caller JWTs and RLS.
            os.environ["PYTHON_WORKSPACE_READS_ENABLED"] = "true"
            for index, (user_id, token) in enumerate(users):
                own = workspace_ids[index]
                foreign = workspace_ids[1 - index]
                headers = {"Authorization": f"Bearer {token}"}
                detail = core.get(f"/v1/workspaces/{own}", headers=headers)
                require(detail.status_code == 200 and detail.json()["workspace"]["id"] == own
                        and detail.json()["organization"] is None, "Personal workspace detail parity failed")
                members = core.get(f"/v1/workspaces/{own}/members", headers=headers)
                require(members.status_code == 200 and len(members.json()["members"]) == 1
                        and members.json()["members"][0]["user_id"] == user_id
                        and members.json()["members"][0]["role"] == "owner", "Personal member read parity failed")
                require(core.get(f"/v1/workspaces/{foreign}", headers=headers).status_code == 404,
                        "Cross-tenant workspace detail disclosed")
                require(core.get(f"/v1/workspaces/{foreign}/members", headers=headers).status_code == 403,
                        "Cross-tenant member list disclosed")
            # This process is restricted to disposable CI above. Opt in only here.
            os.environ["PYTHON_CORE_WRITES_ENABLED"] = "true"
            actor_id, actor_token = users[0]
            other_id, other_token = users[1]
            actor_headers = {"Authorization": f"Bearer {actor_token}"}
            other_headers = {"Authorization": f"Bearer {other_token}"}
            previous = core.get("/v1/profile", headers=other_headers)
            require(previous.status_code == 200, "Other profile unavailable")
            updated = core.patch("/v1/profile", headers=actor_headers, json={"display_name": "CI Updated", "preferences": {"fixture": True}, "user_id": other_id})
            require(updated.status_code == 200, "Profile mutation failed")
            require(updated.json()["profile"]["user_id"] == actor_id, "Mutation identity mismatch")
            require(updated.json()["profile"]["display_name"] == "CI Updated", "Profile mutation not reflected")
            persisted = core.get("/v1/profile", headers=actor_headers)
            require(persisted.status_code == 200 and persisted.json()["profile"]["preferences"] == {"fixture": True}, "Profile persistence failed")
            unchanged = core.get("/v1/profile", headers=other_headers)
            require(unchanged.status_code == 200 and unchanged.json() == previous.json(), "Other profile changed")
            organization = {"name": "CI Organization", "slug": f"ci-{uuid4()}", "workspaceName": "CI Workspace"}
            created = core.post("/v1/workspaces", headers=actor_headers, json=organization)
            require(created.status_code == 201, "Organization creation failed")
            created_id = created.json()["workspaceId"]
            duplicate = core.post("/v1/workspaces", headers=actor_headers, json=organization)
            require(duplicate.status_code == 400 and duplicate.json()["detail"] == "Slug already exists.", "Duplicate slug handling failed")
            actor_list = core.get("/v1/workspaces", headers=actor_headers)
            require(actor_list.status_code == 200, "Owner listing failed")
            require(any(row["workspace_id"] == created_id and row["role"] == "owner" for row in actor_list.json()["workspaces"]), "Owner membership missing")
            other_list = core.get("/v1/workspaces", headers=other_headers)
            require(other_list.status_code == 200, "Other listing failed")
            require(all(row["workspace_id"] != created_id for row in other_list.json()["workspaces"]), "Organization visible to another user")
            org_detail = core.get(f"/v1/workspaces/{created_id}", headers=actor_headers)
            require(org_detail.status_code == 200 and org_detail.json()["workspace"]["id"] == created_id
                    and org_detail.json()["organization"]["slug"] == organization["slug"], "Organization detail parity failed")
            require(core.get(f"/v1/workspaces/{created_id}", headers=other_headers).status_code == 404,
                    "Cross-tenant organization detail disclosed")
            require(core.get(f"/v1/workspaces/{created_id}/members", headers=other_headers).status_code == 403,
                    "Cross-tenant organization members disclosed")

            os.environ["PYTHON_ACTIVITY_READS_ENABLED"] = "true"
            activity_path = f"/v1/workspaces/{created_id}/activity"
            require(core.get(activity_path, headers=other_headers).status_code == 403, "Foreign audit events disclosed")

            # New workspace mutations reuse the same caller JWT, RPC and RLS.
            path = f"/v1/workspaces/{created_id}"
            members_path = path + "/members"
            settings = {"workspaceName": "CI Renamed Workspace", "organizationName": "CI Renamed Organization",
                        "organizationSlug": f"ci-{uuid4()}"}
            require(core.patch(path, headers=actor_headers, json=settings).status_code == 503,
                    "Workspace mutation enabled without its separate switch")
            os.environ["PYTHON_WORKSPACE_MUTATIONS_ENABLED"] = "true"
            require(core.patch(path, headers=other_headers, json=settings).status_code == 404,
                    "Cross-tenant settings mutation accepted")
            require(core.patch(members_path, headers=other_headers, json={"userId": actor_id, "role": "viewer"}).status_code == 403,
                    "Cross-tenant membership mutation accepted")
            personal = core.patch(f"/v1/workspaces/{workspace_ids[0]}", headers=actor_headers,
                                  json={"workspaceName": "CI Personal Renamed"})
            require(personal.status_code == 200 and personal.json()["workspaceId"] == workspace_ids[0],
                    "Personal settings mutation failed")
            updated_settings = core.patch(path, headers=actor_headers, json=settings)
            require(updated_settings.status_code == 200 and updated_settings.json()["workspaceId"] == created_id,
                    "Organization settings mutation failed")
            detail = core.get(path, headers=actor_headers).json()
            require(detail["workspace"]["name"] == settings["workspaceName"]
                    and detail["organization"]["name"] == settings["organizationName"]
                    and detail["organization"]["slug"] == settings["organizationSlug"], "Settings not persisted")
            # A duplicate organization slug must roll back the workspace name too.
            second = core.post("/v1/workspaces", headers=actor_headers, json=organization)
            require(second.status_code == 201, "Second organization fixture failed")
            duplicate = core.patch(path, headers=actor_headers,
                                   json={**settings, "workspaceName": "Must not persist", "organizationSlug": organization["slug"]})
            require(duplicate.status_code == 403 and duplicate.json()["detail"] == "Organization slug already exists.",
                    "Duplicate slug error contract failed")
            require(core.get(path, headers=actor_headers).json() == detail, "Atomic settings rollback failed")

            # Seed membership by the real authenticated invitation flow, not a service bypass.
            token = secrets.token_urlsafe(32)
            invited = supabase.post("/rest/v1/invitations", headers={"apikey": public_key, **actor_headers},
                json={"workspace_id": created_id, "invited_by": actor_id, "invited_email": emails[1],
                      "role": "member", "token_hash": hashlib.sha256(token.encode()).hexdigest(),
                      "expires_at": (datetime.now(UTC) + timedelta(hours=1)).isoformat()})
            require(invited.is_success, "Synthetic invitation failed")
            accepted = supabase.post("/rest/v1/rpc/accept_workspace_invitation",
                headers={"apikey": public_key, **other_headers}, json={"invitation_token": token})
            require(accepted.is_success and accepted.json() == created_id, "Synthetic membership acceptance failed")
            require(core.patch(path, headers=other_headers, json=settings).status_code == 403,
                    "Ordinary member settings update accepted")
            require(core.get(activity_path, headers=other_headers).status_code == 403, "Member activity disclosed")
            org_activity_path = f"/v1/organizations/{detail['organization']['id']}/activity"
            org_filters = {
                "from_created_at": (datetime.now(UTC) - timedelta(days=1)).isoformat(),
                "to_created_at": (datetime.now(UTC) + timedelta(minutes=5)).isoformat(),
                "category": "workspace", "limit": 2,
            }
            require(core.get(org_activity_path, headers=actor_headers, params=org_filters).status_code == 404,
                    "Disabled organization activity route accepted")
            os.environ["PYTHON_ORG_ACTIVITY_READS_ENABLED"] = "true"
            require(core.get(org_activity_path, headers=other_headers, params=org_filters).status_code == 403,
                    "Ordinary member organization activity disclosed")
            require(core.get(org_activity_path, headers=actor_headers, params={
                **org_filters, "workspace_id": second.json()["workspaceId"],
            }).status_code == 403, "Different organization workspace accepted")
            require(core.get("/v1/dashboard/summary", headers=actor_headers).status_code == 404, "Disabled dashboard route accepted")
            os.environ["PYTHON_DASHBOARD_READS_ENABLED"] = "true"
            dashboard_params = {"workspace_id": created_id}
            require(core.get("/v1/dashboard/summary", headers=other_headers, params={"workspace_id": workspace_ids[0]}).status_code == 404,
                    "Foreign personal workspace dashboard disclosed")
            owner_summary = asyncio.run(dashboard_for(origin, public_key, actor_headers, created_id))
            require(owner_summary.workspace is not None and owner_summary.workspace.id == UUID(created_id)
                    and owner_summary.active_member_count == 2 and owner_summary.recent_activity is not None
                    and owner_summary.organization is not None, "Owner dashboard summary failed")
            owner_api = core.get("/v1/dashboard/summary", headers=actor_headers, params=dashboard_params)
            require(owner_api.status_code == 200 and owner_api.json() == owner_summary.model_dump(mode="json"),
                    "Dashboard private API owner parity failed")
            member_summary = asyncio.run(dashboard_for(origin, public_key, other_headers, created_id))
            require(member_summary.workspace is not None and member_summary.workspace.role == "member"
                    and member_summary.active_member_count is None and member_summary.recent_activity is None,
                    "Member dashboard disclosed restricted data")
            member_api = core.get("/v1/dashboard/summary", headers=other_headers, params=dashboard_params)
            require(member_api.status_code == 200 and member_api.json() == member_summary.model_dump(mode="json"),
                    "Dashboard private API member parity failed")
            require(core.patch(members_path, headers=actor_headers, json={"userId": actor_id, "role": "viewer"}).status_code == 403,
                    "Protected owner role changed")
            require(core.request("DELETE", members_path, headers=actor_headers, json={"userId": actor_id}).status_code == 403,
                    "Protected owner removed")
            promoted = core.patch(members_path, headers=actor_headers, json={"userId": other_id, "role": "admin"})
            require(promoted.status_code == 200 and promoted.json()["member"]["role"] == "admin",
                    "Owner could not grant admin")
            require(core.patch(path, headers=other_headers, json={**settings, "workspaceName": "CI Admin Renamed"}).status_code == 200,
                    "Admin settings update denied")
            require(core.get(activity_path, headers=other_headers).status_code == 200, "Admin activity denied")
            require(core.get(org_activity_path, headers=other_headers, params=org_filters).status_code == 200,
                    "Authorized admin organization activity denied")
            require(core.request("DELETE", members_path, headers=other_headers, json={"userId": actor_id}).status_code == 403,
                    "Admin removed owner")
            require(core.patch(members_path, headers=actor_headers, json={"userId": other_id, "role": "viewer"}).status_code == 200,
                    "Owner could not demote admin")
            require(core.patch(path, headers=other_headers, json=settings).status_code == 403,
                    "Stale admin token retained write permission")
            require(core.get(members_path, headers=other_headers).status_code == 403,
                    "Stale admin token retained member-list permission")
            require(core.get(activity_path, headers=other_headers).status_code == 403, "Stale admin activity disclosed")
            require(core.get(org_activity_path, headers=other_headers, params=org_filters).status_code == 403,
                    "Stale admin organization activity disclosed")

            # Two independent callers race the same removal. Only a returned
            # affected row is success; the second request must fail closed.
            barrier = Barrier(2)

            def remove_once():
                with TestClient(create_app()) as concurrent_core:
                    barrier.wait(timeout=10)
                    return concurrent_core.request("DELETE", members_path, headers=actor_headers,
                                                   json={"userId": other_id}).status_code

            with ThreadPoolExecutor(max_workers=2) as pool:
                results = [pool.submit(remove_once) for _ in range(2)]
                require(sorted(future.result(timeout=30) for future in results) == [200, 403],
                        "Concurrent removal did not produce exactly one success")
            remaining = core.get(members_path, headers=actor_headers)
            require(remaining.status_code == 200 and len(remaining.json()["members"]) == 1
                    and remaining.json()["members"][0]["user_id"] == actor_id
                    and remaining.json()["members"][0]["role"] == "owner", "Owner or membership consistency lost")
            require(core.get(path, headers=other_headers).status_code == 404, "Removed member retained access")
            after_removal = asyncio.run(dashboard_for(origin, public_key, actor_headers, created_id))
            require(after_removal.active_member_count == 1, "Dashboard member count did not reflect removal")
            try:
                asyncio.run(dashboard_for(origin, public_key, other_headers, created_id))
            except HTTPException as error:
                require(error.status_code == 404, "Unexpected dashboard authorization error")
            else:
                raise RuntimeError("Removed member retained dashboard access")
            require(core.get("/v1/dashboard/summary", headers=other_headers, params=dashboard_params).status_code == 404,
                    "Removed member retained private dashboard access")
            os.environ["PYTHON_DASHBOARD_READS_ENABLED"] = "false"
            print("Disposable dashboard summary counts, member restriction, API parity and removal authorization passed.")
            audit = supabase.get("/rest/v1/audit_events", headers={"apikey": public_key, **actor_headers},
                                 params={"select": "event_type", "workspace_id": f"eq.{created_id}"})
            require(audit.is_success and {"workspace.settings.updated", "organization.settings.updated",
                    "workspace.member.updated", "workspace.member.removed"}.issubset(
                        {row["event_type"] for row in audit.json()}), "Mutation audit events missing")
            first_page = core.get(activity_path, headers=actor_headers, params={"limit": 2})
            require(first_page.status_code == 200, "Activity page unavailable")
            first = first_page.json()
            require(len(first["events"]) == 2 and first["next_cursor"] is not None, "Activity pagination missing")
            cursor = first["next_cursor"]
            second_page = core.get(activity_path, headers=actor_headers, params={
                "limit": 2, "before_id": cursor["id"], "before_created_at": cursor["created_at"],
            })
            require(second_page.status_code == 200, "Activity cursor failed")
            second_events = second_page.json()["events"]
            require(bool(second_events) and {row["id"] for row in first["events"]}.isdisjoint(
                {row["id"] for row in second_events}), "Activity page repeated events")
            require(all(row["workspace_id"] == created_id and "metadata" not in row
                        for row in first["events"] + second_events), "Activity scope or private metadata leaked")
            require(core.get(activity_path, headers=other_headers).status_code == 403, "Removed member audit disclosed")
            org_activity = core.get(org_activity_path, headers=actor_headers, params=org_filters)
            require(org_activity.status_code == 200, "Owner organization activity unavailable")
            org_page = org_activity.json()
            require(len(org_page["events"]) == 2 and org_page["next_cursor"] is not None,
                    "Organization activity page or cursor missing")
            require(all(row["workspace_id"] == created_id and row["event_type"].startswith("workspace.")
                        and "metadata" not in row for row in org_page["events"]),
                    "Organization scope, category or metadata mismatch")
            org_cursor = org_page["next_cursor"]
            next_org = core.get(org_activity_path, headers=actor_headers, params={
                **org_filters, "before_created_at": org_cursor["created_at"], "before_id": org_cursor["id"],
            })
            require(next_org.status_code == 200 and bool(next_org.json()["events"])
                    and {row["id"] for row in org_page["events"]}.isdisjoint(
                        {row["id"] for row in next_org.json()["events"]}), "Organization activity cursor failed")
            require(core.get(org_activity_path, headers=other_headers, params=org_filters).status_code == 403,
                    "Removed member organization activity disclosed")
            usage_path = f"/v1/workspaces/{created_id}/usage"
            usage_filters = {
                "from_reserved_at": (datetime.now(UTC) - timedelta(days=1)).isoformat(),
                "to_reserved_at": (datetime.now(UTC) + timedelta(minutes=1)).isoformat(),
                "organization_id": str(owner_summary.organization.id),
            }
            require(core.get(usage_path, headers=actor_headers, params=usage_filters).status_code == 404,
                    "Disabled usage route accepted")
            os.environ["PYTHON_USAGE_READS_ENABLED"] = "true"
            usage = core.get(usage_path, headers=actor_headers, params=usage_filters)
            require(usage.status_code == 200, "Authorized usage HTTP route failed")
            report = usage.json()
            require(report["workspace_id"] == created_id and report["counts"]["total"] == 0
                    and report["settled_usage"] is None and report["quota_limit"] is None
                    and report["history"] == [], "Empty usage scope or settlement invalid")
            require(core.get(usage_path, headers=other_headers, params=usage_filters).status_code == 403,
                    "Removed member usage disclosed")
            require(core.get(usage_path, headers=actor_headers, params={
                **usage_filters, "organization_id": str(uuid4()),
            }).status_code == 403, "Mismatched organization usage disclosed")
            os.environ["PYTHON_USAGE_READS_ENABLED"] = "false"
            print("Disposable caller-scoped usage API, empty accounting and authorization passed.")
            os.environ["PYTHON_ORG_ACTIVITY_READS_ENABLED"] = "false"
            print("Disposable organization activity filters, pagination and two-account authorization passed.")
            os.environ["PYTHON_ACTIVITY_READS_ENABLED"] = "false"
            require(core.get(activity_path, headers=actor_headers).status_code == 404, "Disabled activity route accepted")
            print("Disposable audit activity authorization, pagination and metadata minimization passed.")
            os.environ["PYTHON_WORKSPACE_MUTATIONS_ENABLED"] = "false"
            print("Disposable settings atomicity, role guards, stale authorization, concurrent removal and audit checks passed.")
            os.environ["PYTHON_WORKSPACE_READS_ENABLED"] = "false"
            require(core.get(f"/v1/workspaces/{created_id}", headers=actor_headers).status_code == 404,
                    "Disabled Python detail route accepted")
    print("Disposable Supabase Auth, profile/workspace reads and writes, and two-user RLS integration passed.")


if __name__ == "__main__":
    main()
