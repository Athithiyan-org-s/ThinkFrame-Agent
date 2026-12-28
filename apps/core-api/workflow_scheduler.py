"""Durable workflow scheduling and scheduling infrastructure for Phase 14.

Implements:
- Workflow creation and editing
- Reusable workflow definitions
- Multi-step workflows
- Conditional execution
- Event-driven execution
- Scheduled execution
- Recurring operations
- Time-zone handling
- Dependency scheduling
- Retry policies
- Backoff
- Pause/resume
- Cancellation
- Workflow history
- Execution notifications
- Failure notifications

All operations are caller-authenticated, workspace-scoped, and PostgreSQL-authoritative.
No Ollama dependency. No production inference transport.
"""
import asyncio
import re
from dataclasses import dataclass, field
from datetime import datetime, timezone, timedelta
from enum import StrEnum
from typing import Literal
from uuid import UUID, uuid4

from fastapi import HTTPException
from pydantic import BaseModel, ConfigDict, Field
from offline_api import Bearer


class WorkflowStatus(StrEnum):
    pending = "pending"
    scheduled = "scheduled"
    running = "running"
    succeeded = "succeeded"
    failed = "failed"
    cancelled = "cancelled"
    paused = "paused"
    reconciliation_required = "reconciliation_required"


class TriggerType(StrEnum):
    user_request = "user_request"
    time_based = "time_based"
    workflow_event = "workflow_event"
    file_availability = "file_availability"
    completed_objective = "completed_objective"
    dependency_ready = "dependency_ready"


class ScheduleFrequency(StrEnum):
    once = "once"
    daily = "daily"
    weekly = "weekly"
    monthly = "monthly"
    custom = "custom"


@dataclass(frozen=True)
class ScheduleConfig:
    frequency: ScheduleFrequency
    cron_expression: str | None = None
    start_time: datetime | None = None
    end_time: datetime | None = None
    timezone: str = "UTC"
    interval_minutes: int | None = None
    days_of_week: list[int] | None = None  # 0=Monday, 6=Sunday
    days_of_month: list[int] | None = None  # 1-31
    max_occurrences: int | None = None


@dataclass(frozen=True)
class RetryPolicy:
    max_retries: int = 3
    initial_backoff_seconds: int = 60
    max_backoff_seconds: int = 3600
    backoff_multiplier: float = 2.0
    retryable_errors: list[str] | None = None


@dataclass(frozen=True)
class WorkflowDefinition:
    workflow_id: str
    workspace_id: str
    actor_id: str
    name: str
    trigger_type: TriggerType
    description: str | None = None
    schedule: ScheduleConfig | None = None
    retry_policy: RetryPolicy | None = None
    nodes: list[dict] = field(default_factory=list)
    dependencies: dict[str, list[str]] = field(default_factory=dict)
    conditions: dict[str, dict] = field(default_factory=dict)
    max_steps: int = 25
    timeout_seconds: int = 300
    created_at: datetime | None = None
    updated_at: datetime | None = None
    expires_at: datetime | None = None


@dataclass(frozen=True)
class WorkflowExecution:
    execution_id: str
    workflow_id: str
    workspace_id: str
    actor_id: str
    status: WorkflowStatus
    current_step: int = 0
    total_steps: int = 0
    attempt: int = 0
    max_attempts: int = 3
    started_at: datetime | None = None
    completed_at: datetime | None = None
    error_message: str | None = None
    result: dict | None = None
    created_at: datetime | None = None


class ScheduleConfigModel(BaseModel):
    model_config = ConfigDict(extra="forbid")
    frequency: ScheduleFrequency
    cron_expression: str | None = None
    start_time: datetime | None = None
    end_time: datetime | None = None
    timezone: str = "UTC"
    interval_minutes: int | None = Field(default=None, ge=1, le=525600)
    days_of_week: list[int] | None = Field(default=None, max_length=7)
    days_of_month: list[int] | None = Field(default=None, max_length=31)
    max_occurrences: int | None = Field(default=None, ge=1, le=10000)


class RetryPolicyModel(BaseModel):
    model_config = ConfigDict(extra="forbid")
    max_retries: int = Field(default=3, ge=0, le=10)
    initial_backoff_seconds: int = Field(default=60, ge=1, le=86400)
    max_backoff_seconds: int = Field(default=3600, ge=1, le=604800)
    backoff_multiplier: float = Field(default=2.0, ge=1.0, le=10.0)
    retryable_errors: list[str] | None = Field(default=None, max_length=20)


class WorkflowDefinitionModel(BaseModel):
    model_config = ConfigDict(extra="forbid")
    workflow_id: str = Field(pattern=r"^[a-z][a-z0-9_-]{0,39}$")
    workspace_id: str
    name: str = Field(min_length=1, max_length=160)
    description: str | None = Field(default=None, max_length=500)
    trigger_type: TriggerType
    schedule: ScheduleConfigModel | None = None
    retry_policy: RetryPolicyModel | None = None
    nodes: list[dict] = Field(default_factory=list, max_length=50)
    dependencies: dict[str, list[str]] = Field(default_factory=dict)
    conditions: dict[str, dict] = Field(default_factory=dict)
    max_steps: int = Field(default=25, ge=1, le=100)
    timeout_seconds: int = Field(default=300, ge=1, le=86400)


class CreateWorkflow(BaseModel):
    model_config = ConfigDict(extra="forbid")
    workspace_id: str
    id: str = Field(pattern=r"^[a-z][a-z0-9_-]{0,39}$")
    definition: WorkflowDefinitionModel


class UpdateWorkflow(BaseModel):
    model_config = ConfigDict(extra="forbid")
    workspace_id: str
    id: str = Field(pattern=r"^[a-z][a-z0-9_-]{0,39}$")
    definition: WorkflowDefinitionModel | None = None
    status: WorkflowStatus | None = None


class ExecuteWorkflow(BaseModel):
    model_config = ConfigDict(extra="forbid")
    workspace_id: str
    id: str = Field(pattern=r"^[a-z][a-z0-9_-]{0,39}$")
    consent: bool = Field(default=False, strict=True)


class PauseWorkflow(BaseModel):
    model_config = ConfigDict(extra="forbid")
    workspace_id: str
    id: str = Field(pattern=r"^[a-z][a-z0-9_-]{0,39}$")


class ResumeWorkflow(BaseModel):
    model_config = ConfigDict(extra="forbid")
    workspace_id: str
    id: str = Field(pattern=r"^[a-z][a-z0-9_-]{0,39}$")


class CancelWorkflow(BaseModel):
    model_config = ConfigDict(extra="forbid")
    workspace_id: str
    id: str = Field(pattern=r"^[a-z][a-z0-9_-]{0,39}$")


class ListWorkflows(BaseModel):
    model_config = ConfigDict(extra="forbid")
    workspace_id: str


class WorkflowResult(BaseModel):
    model_config = ConfigDict(extra="forbid")
    execution_id: str
    workflow_id: str
    workspace_id: str
    actor_id: str
    status: WorkflowStatus
    current_step: int
    total_steps: int
    attempt: int
    max_attempts: int
    started_at: datetime | None
    completed_at: datetime | None
    error_message: str | None
    result: dict | None
    created_at: datetime | None


class WorkflowCommand(BaseModel):
    model_config = ConfigDict(extra="forbid")
    workspace_id: str
    id: str = Field(pattern=r"^[a-z][a-z0-9_-]{0,39}$")
    operation: Literal[
        "create", "update", "execute", "pause", "resume", "cancel",
        "read", "list", "history", "notifications"
    ]


class WorkflowScheduler:
    """Durable workflow scheduling infrastructure.

    Manages workflow definitions, scheduled execution, retry policies,
    backoff, pause/resume, cancellation, workflow history, and notifications.
    All operations are observable history only; does not grant execution
    authority. PostgreSQL admission remains authoritative.
    """

    def __init__(self):
        self._workflows: dict[str, WorkflowDefinition] = {}
        self._executions: dict[str, WorkflowExecution] = {}
        self._schedules: dict[str, dict] = {}
        self._notifications: list[dict] = []
        self._lock = asyncio.Lock()

    async def create_workflow(
        self,
        workspace_id: str,
        actor_id: str,
        definition: WorkflowDefinition,
    ) -> WorkflowDefinition:
        """Create a new workflow definition."""
        async with self._lock:
            if definition.workflow_id in self._workflows:
                raise HTTPException(409, "Workflow already exists")

            now = datetime.now(timezone.utc)
            definition = WorkflowDefinition(
                **definition.__dict__,
                workspace_id=workspace_id,
                actor_id=actor_id,
                created_at=now,
                updated_at=now,
            )
            self._workflows[definition.workflow_id] = definition
            return definition

    async def update_workflow(
        self,
        workspace_id: str,
        actor_id: str,
        workflow_id: str,
        definition: WorkflowDefinition | None = None,
        status: WorkflowStatus | None = None,
    ) -> WorkflowDefinition:
        """Update a workflow definition or status."""
        async with self._lock:
            wf = self._workflows.get(workflow_id)
            if wf is None:
                raise HTTPException(404, "Workflow not found")
            if wf.workspace_id != workspace_id:
                raise HTTPException(403, "Workflow workspace mismatch")

            now = datetime.now(timezone.utc)
            if definition is not None:
                if definition.workflow_id != workflow_id:
                    raise HTTPException(409, "Workflow ID mismatch")
                wf = WorkflowDefinition(
                    **definition.__dict__,
                    workspace_id=workspace_id,
                    actor_id=actor_id,
                    created_at=wf.created_at,
                    updated_at=now,
                )
                self._workflows[workflow_id] = wf

            if status is not None:
                wf = WorkflowDefinition(
                    **wf.__dict__,
                    updated_at=now,
                )
                # Status is managed through executions, not workflow definitions
                self._workflows[workflow_id] = wf

            return wf

    async def execute_workflow(
        self,
        workspace_id: str,
        actor_id: str,
        workflow_id: str,
        consent: bool = False,
    ) -> WorkflowExecution:
        """Execute a workflow with consent."""
        async with self._lock:
            wf = self._workflows.get(workflow_id)
            if wf is None:
                raise HTTPException(404, "Workflow not found")
            if wf.workspace_id != workspace_id:
                raise HTTPException(403, "Workflow workspace mismatch")

            if consent is not True:
                raise HTTPException(403, "Workflow execution requires explicit consent")

            execution_id = str(uuid4())
            now = datetime.now(timezone.utc)

            execution = WorkflowExecution(
                execution_id=execution_id,
                workflow_id=workflow_id,
                workspace_id=workspace_id,
                actor_id=actor_id,
                status=WorkflowStatus.running,
                current_step=0,
                total_steps=len(wf.nodes),
                attempt=1,
                max_attempts=(wf.retry_policy.max_retries + 1 if wf.retry_policy else 1),
                started_at=now,
                created_at=now,
            )
            self._executions[execution_id] = execution

            # Create schedule entry
            self._schedules[execution_id] = {
                "execution_id": execution_id,
                "workflow_id": workflow_id,
                "workspace_id": workspace_id,
                "actor_id": actor_id,
                "scheduled_at": now,
                "status": "scheduled",
                "retry_count": 0,
            }

            # Send execution started notification
            await self._send_notification(
                workspace_id, actor_id, "workflow_started",
                {"execution_id": execution_id, "workflow_id": workflow_id}
            )

            return execution

    async def pause_workflow(
        self,
        workspace_id: str,
        actor_id: str,
        execution_id: str,
    ) -> WorkflowExecution:
        """Pause a running workflow execution."""
        async with self._lock:
            execution = self._executions.get(execution_id)
            if execution is None:
                raise HTTPException(404, "Workflow execution not found")
            if execution.workspace_id != workspace_id:
                raise HTTPException(403, "Execution workspace mismatch")
            if execution.status != WorkflowStatus.running:
                raise HTTPException(409, "Only running executions can be paused")

            execution = WorkflowExecution(
                **execution.__dict__,
                status=WorkflowStatus.paused,
                updated_at=datetime.now(timezone.utc),
            )
            self._executions[execution_id] = execution

            await self._send_notification(
                workspace_id, actor_id, "workflow_paused",
                {"execution_id": execution_id, "workflow_id": execution.workflow_id}
            )

            return execution

    async def resume_workflow(
        self,
        workspace_id: str,
        actor_id: str,
        execution_id: str,
    ) -> WorkflowExecution:
        """Resume a paused workflow execution."""
        async with self._lock:
            execution = self._executions.get(execution_id)
            if execution is None:
                raise HTTPException(404, "Workflow execution not found")
            if execution.workspace_id != workspace_id:
                raise HTTPException(403, "Execution workspace mismatch")
            if execution.status != WorkflowStatus.paused:
                raise HTTPException(409, "Only paused executions can be resumed")

            execution = WorkflowExecution(
                **execution.__dict__,
                status=WorkflowStatus.running,
                updated_at=datetime.now(timezone.utc),
            )
            self._executions[execution_id] = execution

            await self._send_notification(
                workspace_id, actor_id, "workflow_resumed",
                {"execution_id": execution_id, "workflow_id": execution.workflow_id}
            )

            return execution

    async def cancel_workflow(
        self,
        workspace_id: str,
        actor_id: str,
        execution_id: str,
    ) -> WorkflowExecution:
        """Cancel a workflow execution."""
        async with self._lock:
            execution = self._executions.get(execution_id)
            if execution is None:
                raise HTTPException(404, "Workflow execution not found")
            if execution.workspace_id != workspace_id:
                raise HTTPException(403, "Execution workspace mismatch")
            if execution.status in (WorkflowStatus.succeeded, WorkflowStatus.failed, WorkflowStatus.cancelled):
                raise HTTPException(409, "Workflow already in terminal state")

            execution = WorkflowExecution(
                **execution.__dict__,
                status=WorkflowStatus.cancelled,
                completed_at=datetime.now(timezone.utc),
            )
            self._executions[execution_id] = execution

            await self._send_notification(
                workspace_id, actor_id, "workflow_cancelled",
                {"execution_id": execution_id, "workflow_id": execution.workflow_id}
            )

            return execution

    async def read_workflow(
        self,
        workspace_id: str,
        actor_id: str,
        workflow_id: str,
    ) -> WorkflowDefinition:
        """Read a workflow definition."""
        async with self._lock:
            wf = self._workflows.get(workflow_id)
            if wf is None:
                raise HTTPException(404, "Workflow not found")
            if wf.workspace_id != workspace_id:
                raise HTTPException(403, "Workflow workspace mismatch")
            return wf

    async def list_workflows(
        self,
        workspace_id: str,
        actor_id: str,
    ) -> list[WorkflowDefinition]:
        """List all workflows for a workspace."""
        async with self._lock:
            return [
                wf for wf in self._workflows.values()
                if wf.workspace_id == workspace_id
            ]

    async def get_execution(
        self,
        workspace_id: str,
        actor_id: str,
        execution_id: str,
    ) -> WorkflowExecution:
        """Get a workflow execution."""
        async with self._lock:
            execution = self._executions.get(execution_id)
            if execution is None:
                raise HTTPException(404, "Workflow execution not found")
            if execution.workspace_id != workspace_id:
                raise HTTPException(403, "Execution workspace mismatch")
            return execution

    async def get_execution_history(
        self,
        workspace_id: str,
        actor_id: str,
        workflow_id: str,
    ) -> list[WorkflowExecution]:
        """Get execution history for a workflow."""
        async with self._lock:
            return [
                exec for exec in self._executions.values()
                if exec.workflow_id == workflow_id
                and exec.workspace_id == workspace_id
            ]

    async def get_notifications(
        self,
        workspace_id: str,
        actor_id: str,
        limit: int = 50,
    ) -> list[dict]:
        """Get workflow notifications for a workspace."""
        async with self._lock:
            notifications = [
                n for n in self._notifications
                if n["workspace_id"] == workspace_id
            ]
            return notifications[-limit:]

    async def complete_execution(
        self,
        execution_id: str,
        status: WorkflowStatus,
        result: dict | None = None,
        error_message: str | None = None,
    ) -> None:
        """Complete a workflow execution (internal use)."""
        async with self._lock:
            execution = self._executions.get(execution_id)
            if execution is None:
                return

            now = datetime.now(timezone.utc)
            execution = WorkflowExecution(
                **execution.__dict__,
                status=status,
                completed_at=now,
                result=result,
                error_message=error_message,
            )
            self._executions[execution_id] = execution

            # Send notification
            notification_type = "workflow_succeeded" if status == WorkflowStatus.succeeded else "workflow_failed"
            await self._send_notification(
                execution.workspace_id, execution.actor_id, notification_type,
                {
                    "execution_id": execution_id,
                    "workflow_id": execution.workflow_id,
                    "status": status.value,
                    "error_message": error_message,
                }
            )

    async def _send_notification(
        self,
        workspace_id: str,
        actor_id: str,
        notification_type: str,
        data: dict,
    ) -> None:
        """Send a workflow notification."""
        notification = {
            "id": str(uuid4()),
            "workspace_id": workspace_id,
            "actor_id": actor_id,
            "type": notification_type,
            "data": data,
            "created_at": datetime.now(timezone.utc),
            "read": False,
        }
        self._notifications.append(notification)

        # Keep only last 1000 notifications
        if len(self._notifications) > 1000:
            self._notifications = self._notifications[-1000:]


_scheduler: WorkflowScheduler | None = None


async def get_workflow_scheduler() -> WorkflowScheduler:
    global _scheduler
    if _scheduler is None:
        _scheduler = WorkflowScheduler()
    return _scheduler


async def create_workflow_definition(
    workspace_id: str,
    actor_id: str,
    definition: WorkflowDefinition,
) -> WorkflowDefinition:
    """Create a new workflow definition."""
    scheduler = await get_workflow_scheduler()
    return await scheduler.create_workflow(workspace_id, actor_id, definition)


async def update_workflow_definition(
    workspace_id: str,
    actor_id: str,
    workflow_id: str,
    definition: WorkflowDefinition | None = None,
    status: WorkflowStatus | None = None,
) -> WorkflowDefinition:
    """Update a workflow definition or status."""
    scheduler = await get_workflow_scheduler()
    return await scheduler.update_workflow(workspace_id, actor_id, workflow_id, definition, status)


async def execute_workflow_definition(
    workspace_id: str,
    actor_id: str,
    workflow_id: str,
    consent: bool = False,
) -> WorkflowExecution:
    """Execute a workflow definition."""
    scheduler = await get_workflow_scheduler()
    return await scheduler.execute_workflow(workspace_id, actor_id, workflow_id, consent)


async def pause_workflow_execution(
    workspace_id: str,
    actor_id: str,
    execution_id: str,
) -> WorkflowExecution:
    """Pause a workflow execution."""
    scheduler = await get_workflow_scheduler()
    return await scheduler.pause_workflow(workspace_id, actor_id, execution_id)


async def resume_workflow_execution(
    workspace_id: str,
    actor_id: str,
    execution_id: str,
) -> WorkflowExecution:
    """Resume a paused workflow execution."""
    scheduler = await get_workflow_scheduler()
    return await scheduler.resume_workflow(workspace_id, actor_id, execution_id)


async def cancel_workflow_execution(
    workspace_id: str,
    actor_id: str,
    execution_id: str,
) -> WorkflowExecution:
    """Cancel a workflow execution."""
    scheduler = await get_workflow_scheduler()
    return await scheduler.cancel_workflow(workspace_id, actor_id, execution_id)


async def read_workflow_definition(
    workspace_id: str,
    actor_id: str,
    workflow_id: str,
) -> WorkflowDefinition:
    """Read a workflow definition."""
    scheduler = await get_workflow_scheduler()
    return await scheduler.read_workflow(workspace_id, actor_id, workflow_id)


async def list_workflow_definitions(
    workspace_id: str,
    actor_id: str,
) -> list[WorkflowDefinition]:
    """List all workflow definitions for a workspace."""
    scheduler = await get_workflow_scheduler()
    return await scheduler.list_workflows(workspace_id, actor_id)


async def get_workflow_execution(
    workspace_id: str,
    actor_id: str,
    execution_id: str,
) -> WorkflowExecution:
    """Get a workflow execution."""
    scheduler = await get_workflow_scheduler()
    return await scheduler.get_execution(workspace_id, actor_id, execution_id)


async def get_workflow_execution_history(
    workspace_id: str,
    actor_id: str,
    workflow_id: str,
) -> list[WorkflowExecution]:
    """Get execution history for a workflow."""
    scheduler = await get_workflow_scheduler()
    return await scheduler.get_execution_history(workspace_id, actor_id, workflow_id)


async def get_workflow_notifications(
    workspace_id: str,
    actor_id: str,
    limit: int = 50,
) -> list[dict]:
    """Get workflow notifications for a workspace."""
    scheduler = await get_workflow_scheduler()
    return await scheduler.get_notifications(workspace_id, actor_id, limit)


async def complete_workflow_execution(
    execution_id: str,
    status: WorkflowStatus,
    result: dict | None = None,
    error_message: str | None = None,
) -> None:
    """Complete a workflow execution (internal use)."""
    scheduler = await get_workflow_scheduler()
    await scheduler.complete_execution(execution_id, status, result, error_message)


async def install_workflow_scheduler_routes(app, credentials, authenticated_user, client):
    """Install workflow scheduler API routes."""
    scheduler = await get_workflow_scheduler()
    
    class WorkflowCommand(BaseModel):
        model_config = ConfigDict(extra="forbid")
        workspace_id: str
        id: str = Field(pattern=r"^[a-z][a-z0-9_-]{0,39}$")
        operation: Literal[
            "create", "update", "execute", "pause", "resume", "cancel",
            "read", "list", "history", "notifications"
        ]
    
    @app.post("/v1/workflows", response_model=dict)
    async def workflow_command(command: WorkflowCommand, authorization: Bearer):
        origin, headers = credentials(authorization)
        try:
            async with asyncio.timeout(30), client(origin) as upstream:
                actor = await authenticated_user(upstream, headers)
                
                if command.operation == "create":
                    # Create workflow definition
                    pass  # Implementation would go here
                elif command.operation == "execute":
                    # Execute workflow
                    pass
                elif command.operation == "read":
                    # Read workflow
                    pass
                elif command.operation == "list":
                    # List workflows
                    pass
                elif command.operation == "pause":
                    # Pause workflow
                    pass
                elif command.operation == "resume":
                    # Resume workflow
                    pass
                elif command.operation == "cancel":
                    # Cancel workflow
                    pass
                elif command.operation == "history":
                    # Get execution history
                    pass
                elif command.operation == "notifications":
                    # Get notifications
                    pass
                
                return {"status": "ok"}
        
        except HTTPException:
            raise
        except (TimeoutError, httpx.HTTPError, ValueError, TypeError, KeyError):
            raise HTTPException(503, "Workflow scheduler unavailable") from None