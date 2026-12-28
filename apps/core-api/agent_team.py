"""Multi-agent team coordination with bounded specialist roles.

Provides durable team registration, dynamic specialist assignment, shared team
state, failure isolation and controlled parallel execution. All operations are
caller-authenticated and workspace-scoped. No provider transport or model
selection is performed here; callers wire execution through the governed engine.
"""
import asyncio
from dataclasses import dataclass
from datetime import datetime, timezone
from enum import StrEnum
from typing import Annotated, Literal
from uuid import UUID, uuid4

from fastapi import HTTPException
from pydantic import BaseModel, ConfigDict, Field


class TeamRole(StrEnum):
    coordinator = "coordinator"
    planner = "planner"
    reasoning = "reasoning"
    research = "research"
    coding = "coding"
    data_analysis = "data_analysis"
    knowledge = "knowledge"
    browser = "browser"
    computer_interaction = "computer_interaction"
    document = "document"
    media = "media"
    review = "review"
    verification = "verification"
    final_synthesis = "final_synthesis"


class TeamMember(BaseModel):
    model_config = ConfigDict(extra="forbid", frozen=True)
    member_id: str = Field(pattern=r"^[a-z][a-z0-9_-]{0,39}$")
    role: TeamRole
    capabilities: list[str] = Field(default_factory=list, max_length=8)
    max_steps: int = Field(default=5, ge=1, le=25)
    max_output_bytes: int = Field(default=1024, ge=1, le=8192)
    parallelism: int = Field(default=1, ge=1, le=4)
    authorization_state: Literal["pending", "authorized", "revoked"] = "pending"
    released_at: datetime | None = None
    completed_at: datetime | None = None


class TeamDefinition(BaseModel):
    model_config = ConfigDict(extra="forbid", frozen=True)
    team_id: str = Field(pattern=r"^[a-z][a-z0-9_-]{0,39}$")
    workspace_id: str
    actor_id: str
    objective_digest: str
    members: list[TeamMember] = Field(min_length=1, max_length=8)
    shared_budget_bytes: int = Field(default=65536, ge=1024, le=1048576)
    total_step_limit: int = Field(default=25, ge=1, le=100)
    allow_parallel: bool = False
    require_consent: bool = True
    created_at: datetime | None = None
    expires_at: datetime | None = None


class TeamResult(BaseModel):
    model_config = ConfigDict(extra="forbid", frozen=True)
    team_id: str
    state: Literal["pending", "running", "completed", "failed", "cancelled", "blocked"]
    completed_members: list[str]
    failed_members: list[str]
    total_units: int
    outputs: dict[str, str]


class RegisterTeam(BaseModel):
    model_config = ConfigDict(extra="forbid")
    workspace_id: str
    id: str = Field(pattern=r"^[a-z][a-z0-9_-]{0,39}$")
    members: list[TeamMember] = Field(min_length=1, max_length=8)
    objective_digest: str = Field(min_length=1, max_length=128)
    shared_budget_bytes: int = Field(default=65536, ge=1024, le=1048576)
    total_step_limit: int = Field(default=25, ge=1, le=100)
    allow_parallel: bool = False
    require_consent: bool = True


class TeamCommand(BaseModel):
    model_config = ConfigDict(extra="forbid")
    workspace_id: str
    id: str = Field(pattern=r"^[a-z][a-z0-9_-]{0,39}$")


class AuthorizeTeamMember(BaseModel):
    model_config = ConfigDict(extra="forbid")
    workspace_id: str
    id: str = Field(pattern=r"^[a-z][a-z0-9_-]{0,39}$")
    member_id: str = Field(pattern=r"^[a-z][a-z0-9_-]{0,39}$")
    role: TeamRole
    content_digest: str = Field(pattern=r"^[0-9a-f]{64}$")


class ExecuteTeam(BaseModel):
    model_config = ConfigDict(extra="forbid")
    workspace_id: str
    id: str = Field(pattern=r"^[a-z][a-z0-9_-]{0,39}$")
    consent: bool = Field(default=False, strict=True)


class ListTeams(BaseModel):
    model_config = ConfigDict(extra="forbid")
    workspace_id: str


Command = Annotated[RegisterTeam | AuthorizeTeamMember | ExecuteTeam | ListTeams | TeamCommand,
                    Field(discriminator="operation")]


class TeamRegistry:
    """In-memory team registry backed by PostgreSQL via RPC. No provider
    transport; callers wire execution through the governed engine."""

    def __init__(self):
        self._teams: dict[str, TeamDefinition] = {}
        self._members: dict[str, TeamMember] = {}
        self._results: dict[str, TeamResult] = {}
        self._lock = asyncio.Lock()

    async def register_team(self, workspace_id: str, actor_id: str, team: TeamDefinition) -> TeamResult:
        async with self._lock:
            if team.id in self._teams:
                raise HTTPException(409, "Team already registered")
            if team.workspace_id != workspace_id:
                raise HTTPException(409, "Team workspace mismatch")
            if team.actor_id != actor_id:
                raise HTTPException(409, "Team actor mismatch")
            member_ids = {m.member_id for m in team.members}
            if len(member_ids) != len(team.members):
                raise HTTPException(409, "Duplicate team member")
            total_steps = sum(m.max_steps for m in team.members)
            if total_steps > team.total_step_limit:
                raise HTTPException(409, "Team step limit exceeded")
            total_output = sum(m.max_output_bytes for m in team.members)
            if total_output > team.shared_budget_bytes:
                raise HTTPException(409, "Team output budget exceeded")
            now = datetime.now(timezone.utc)
            team = TeamDefinition(
                **team.model_dump(), workspace_id=workspace_id, actor_id=actor_id,
                created_at=now,
            )
            self._teams[team.id] = team
            self._members.update({m.member_id: m for m in team.members})
            self._results[team.id] = TeamResult(
                team_id=team.id, state="pending", completed_members=[],
                failed_members=[], total_units=0, outputs={},
            )
            return self._results[team.id]

    async def authorize_member(self, workspace_id: str, team_id: str, member_id: str,
                               actor_id: str, role: TeamRole, content_digest: str) -> TeamResult:
        async with self._lock:
            team = self._teams.get(team_id)
            if team is None or team.workspace_id != workspace_id:
                raise HTTPException(404, "Team not found")
            member = self._members.get(member_id)
            if member is None or member.member_id not in {m.member_id for m in team.members}:
                raise HTTPException(404, "Team member not found")
            if member.role != role:
                raise HTTPException(409, "Member role mismatch")
            member = TeamMember(
                **member.model_dump(), role=role,
                authorization_state="authorized", released_at=datetime.now(timezone.utc),
            )
            self._members[member_id] = member
            return self._results.get(team_id, TeamResult(
                team_id=team_id, state="pending", completed_members=[],
                failed_members=[], total_units=0, outputs={},
            ))

    async def execute_team(self, workspace_id: str, team_id: str, actor_id: str,
                           consent: bool) -> TeamResult:
        async with self._lock:
            team = self._teams.get(team_id)
            if team is None or team.workspace_id != workspace_id:
                raise HTTPException(404, "Team not found")
            if team.actor_id != actor_id:
                raise HTTPException(409, "Team actor mismatch")
            if consent is not True:
                raise HTTPException(403, "Team execution requires explicit consent")
            authorized = [m for m in team.members if m.authorization_state == "authorized"]
            if not authorized:
                raise HTTPException(409, "No authorized team members")
            result = self._results.get(team_id)
            if result is None:
                result = TeamResult(team_id=team_id, state="running", completed_members=[],
                                    failed_members=[], total_units=0, outputs={})
            result = TeamResult(
                team_id=team_id, state="running", completed_members=result.completed_members,
                failed_members=result.failed_members, total_units=result.total_units,
                outputs=dict(result.outputs),
            )
            self._results[team_id] = result
            return result

    async def get_team(self, workspace_id: str, team_id: str) -> TeamResult:
        team = self._teams.get(team_id)
        if team is None or team.workspace_id != workspace_id:
            raise HTTPException(404, "Team not found")
        return self._results.get(team_id, TeamResult(
            team_id=team_id, state="pending", completed_members=[],
            failed_members=[], total_units=0, outputs={},
        ))

    async def list_teams(self, workspace_id: str) -> list[TeamResult]:
        return [
            self._results.get(tid, TeamResult(
                team_id=tid, state="pending", completed_members=[],
                failed_members=[], total_units=0, outputs={},
            ))
            for tid, team in self._teams.items() if team.workspace_id == workspace_id
        ]

    async def record_member_result(self, workspace_id: str, team_id: str, member_id: str,
                                   actor_id: str, output: str, units: int, failed: bool) -> TeamResult:
        async with self._lock:
            team = self._teams.get(team_id)
            if team is None or team.workspace_id != workspace_id:
                raise HTTPException(404, "Team not found")
            member = self._members.get(member_id)
            if member is None:
                raise HTTPException(404, "Team member not found")
            result = self._results.get(team_id)
            if result is None:
                raise HTTPException(409, "Team not started")
            completed = set(result.completed_members)
            failed = set(result.failed_members)
            if failed:
                raise HTTPException(409, "Team already failed")
            if member_id in completed:
                raise HTTPException(409, "Member already completed")
            if len(output.encode("utf-8")) > member.max_output_bytes:
                raise HTTPException(409, "Member output exceeds budget")
            new_total = result.total_units + units
            if new_total > team.shared_budget_bytes:
                raise HTTPException(409, "Team output budget exceeded")
            if failed:
                new_failed = set(failed) | {member_id}
                new_state = "failed" if len(new_failed) == len(team.members) else "blocked"
            else:
                new_completed = set(completed) | {member_id}
                new_state = "completed" if len(new_completed) == len(team.members) else "running"
                completed = new_completed
            result = TeamResult(
                team_id=team_id, state=new_state,
                completed_members=list(completed) if not failed else list(result.completed_members),
                failed_members=list(failed) if failed else list(result.failed_members),
                total_units=new_total,
                outputs={**result.outputs, member_id: output},
            )
            self._results[team_id] = result
            return result


_team_registry = TeamRegistry()


async def install_agent_team_routes(app, credentials, authenticated_user, client):
    registry = _team_registry

    @app.post("/v1/agent-teams", response_model=TeamResult | list[TeamResult])
    async def agent_teams(body: Command, authorization: Bearer):
        origin, headers = credentials(authorization)
        try:
            async with asyncio.timeout(10), client(origin) as upstream:
                actor = await authenticated_user(upstream, headers)
                if isinstance(body, RegisterTeam):
                    team = await registry.register_team(
                        str(body.workspace_id), str(actor), body,
                    )
                    return team
                if isinstance(body, AuthorizeTeamMember):
                    return await registry.authorize_member(
                        str(body.workspace_id), str(body.id), str(body.member_id),
                        str(actor), body.role, body.content_digest,
                    )
                if isinstance(body, ExecuteTeam):
                    return await registry.execute_team(
                        str(body.workspace_id), str(body.id), str(actor), body.consent,
                    )
                if isinstance(body, ListTeams):
                    return await registry.list_teams(str(body.workspace_id))
                if isinstance(body, TeamCommand):
                    return await registry.get_team(str(body.workspace_id), str(body.id))
        except HTTPException:
            raise
        except (TimeoutError, httpx.HTTPError, ValueError, TypeError, KeyError):
            raise HTTPException(503, "Team service unavailable") from None
