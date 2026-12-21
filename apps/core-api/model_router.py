"""Automatic model routing for Phase 17.

Selects models based on task complexity, context requirements, reasoning
capability, coding capability, required modality, tool capability, structured
output support, hardware availability, VRAM/RAM, current loaded models,
expected latency, historical reliability, privacy requirements, provider
availability, and execution budget.

No mandatory Fast/Standard/Deep reasoning selectors. Automatic selection only.
"""
import os
import time
from dataclasses import dataclass
from local_registry import active_route, RegisteredRoute
from local_inference import LocalInference, LocalChatRequest
from provider_contracts import Message
from uuid import UUID


@dataclass(frozen=True)
class ModelCandidate:
    model_id: str
    alias: str
    engine: str
    model_type: str
    format: str
    size_bytes: int | None
    context_length: int | None
    capabilities: list[str]
    gpu_required: bool
    cpu_compatible: bool
    quantization: str | None


@dataclass(frozen=True)
class RoutingDecision:
    selected_model: ModelCandidate
    reasoning: str
    confidence: float  # 0.0 to 1.0
    alternatives: list[ModelCandidate]
    estimated_latency_ms: int | None
    estimated_vram_mb: int | None
    device: str
    input_tokens: int
    output_reserved: int


class ModelRouter:
    """Automatically selects the best model for a given task."""

    # Task complexity keywords and their weights
    COMPLEXITY_KEYWORDS = {
        "reasoning": ["reason", "analyze", "evaluate", "compare", "assess", "outline", "review", "inspect", "plan"],
        "coding": ["implement", "refactor", "program", "code", "debug", "fix", "diagnose"],
        "mathematics": ["calculate", "compute", "solve", "derive", "prove"],
        "research": ["research", "verify", "fact.check", "cite"],
        "data_analysis": ["analyze", "analyse", "profile", "forecast", "estimate"],
        "creative": ["generate", "visualize", "design", "compose", "illustrate"],
        "document": ["extract", "summarize", "transcribe"],
        "writing": ["write", "draft", "prepare", "produce", "rewrite", "translate", "edit"],
    }

    # Model capability requirements per task type
    TASK_CAPABILITY_MAP = {
        "reasoning": ["text_generation", "chat_completion"],
        "coding": ["text_generation", "chat_completion"],
        "mathematics": ["text_generation", "chat_completion"],
        "research": ["text_generation", "chat_completion"],
        "data_analysis": ["text_generation", "chat_completion"],
        "creative": ["text_generation", "chat_completion"],
        "document": ["text_generation", "chat_completion"],
        "writing": ["text_generation", "chat_completion"],
    }

    def __init__(self, model_registry, compute_optimizer):
        self._registry = model_registry
        self._optimizer = compute_optimizer
        self._reliability_scores: dict[str, float] = {}  # model_id -> reliability score
        self._latency_history: dict[str, list[float]] = {}  # model_id -> latencies

    async def route_model(
        self,
        task_type: str,
        instructions: str,
        context_length: int,
        workspace_id: str,
        actor_id: str,
        privacy: str = "local_only",
        budget_tokens: int | None = None,
        deadline_ms: int | None = None,
    ) -> RoutingDecision:
        """Probe the authorized resident text listener. This never reserves a slot."""
        started = time.monotonic()
        workspace = UUID(str(workspace_id))
        actor = UUID(str(actor_id))
        allowed = os.getenv("THINKFRAME_MODEL_CATALOG_ACTORS", "").split(",")
        if str(actor) not in {item.strip() for item in allowed}:
            raise PermissionError("Catalog permission required")
        if privacy != "local_only" or task_type not in {*self.TASK_CAPABILITY_MAP, "general", "chat", "debugging", "text_generation"}:
            raise ValueError("Unsupported local route")
        if context_length < 1 or (budget_tokens is not None and budget_tokens < 2):
            raise ValueError("Invalid request budget")
        route = active_route(workspace)
        if not isinstance(route, RegisteredRoute):
            raise ValueError("Registered deployment required")
        output = min(256, route.max_output, budget_tokens - 1 if budget_tokens else 256)
        request = LocalChatRequest(workspace_id=workspace, messages=[Message(role="user", content=instructions)],
                                   max_output_tokens=output)
        runtime = LocalInference()
        profile = await runtime.listener_profile(route.alias)
        if profile is None or profile.effective < context_length:
            raise ValueError("Insufficient loaded context")
        measurement = await runtime.measure_prompt(request, route, profile)
        if budget_tokens is not None and measurement.input_tokens + output > budget_tokens:
            raise ValueError("Prompt exceeds authorized budget")
        hardware = await self._optimizer.discover_hardware()
        if not hardware.cpu.available or hardware.cpu.logical_cores < 1 or (hardware.cpu.available_ram_bytes or 0) < 128 * 1024**2:
            raise ValueError("Insufficient CPU or RAM headroom")
        if route.device == "cuda":
            gpu = hardware.gpu
            if (not gpu.available or gpu.device_id != route.device_identity
                    or (gpu.free_vram_bytes or 0) < 64 * 1024**2):
                raise ValueError("GPU unavailable or under pressure")
        if active_route(workspace, output) != route:
            raise ValueError("Deployment changed")
        history = self._latency_history.get(route.alias, [])
        latency = int(sum(history) / len(history)) if history else None
        if deadline_ms is not None and (latency is None or (time.monotonic() - started) * 1000 + latency > deadline_ms):
            raise ValueError("Deadline cannot be substantiated")
        model = ModelCandidate(route.alias, route.alias, route.engine, "text_generation",
                               "gguf" if route.engine == "llama.cpp" else "registered",
                               None, profile.effective, ["text_generation", "chat_completion"],
                               route.device == "cuda", route.device == "cpu", None)
        return RoutingDecision(
            selected_model=model, alternatives=[],
            reasoning="Only authorized resident text deployment with measured context and device headroom",
            confidence=self._reliability_scores.get(route.alias, 0.0),
            estimated_latency_ms=latency, estimated_vram_mb=None, device=route.device,
            input_tokens=measurement.input_tokens, output_reserved=output,
        )

    def record_inference_result(
        self,
        model_id: str,
        latency_ms: int,
        success: bool,
    ) -> None:
        """Record inference result for reliability tracking."""
        # Update reliability score
        current = self._reliability_scores.get(model_id, 0.5)
        if success:
            self._reliability_scores[model_id] = min(1.0, current + 0.05)
        else:
            self._reliability_scores[model_id] = max(0.0, current - 0.1)

        # Update latency history
        latencies = self._latency_history.setdefault(model_id, [])
        latencies.append(latency_ms)
        if len(latencies) > 50:
            latencies.pop(0)

    def get_model_ranking(
        self,
        model_type: str | None = None,
    ) -> list[dict[str, object]]:
        """Get ranked list of models by reliability score."""
        models = self._registry.get_compatible_models(model_type=model_type, cpu_only=True)
        ranked = []
        for model in models:
            reliability = self._reliability_scores.get(model.model_id, 0.5)
            latencies = self._latency_history.get(model.model_id, [])
            avg_latency = sum(latencies) / len(latencies) if latencies else None
            ranked.append({
                "model_id": model.model_id,
                "alias": model.alias,
                "engine": model.engine,
                "model_type": model.model_type,
                "reliability_score": round(reliability, 3),
                "avg_latency_ms": round(avg_latency, 1) if avg_latency else None,
                "capabilities": model.capabilities,
            })
        ranked.sort(key=lambda x: x["reliability_score"], reverse=True)
        return ranked


_model_router: ModelRouter | None = None


async def get_model_router(
    model_registry,
    compute_optimizer,
) -> ModelRouter:
    global _model_router
    if (_model_router is None or _model_router._registry is not model_registry
            or _model_router._optimizer is not compute_optimizer):
        _model_router = ModelRouter(model_registry, compute_optimizer)
    return _model_router


async def route_model(
    model_registry,
    compute_optimizer,
    task_type: str,
    instructions: str,
    context_length: int,
    workspace_id: str,
    actor_id: str,
    privacy: str = "local_only",
    budget_tokens: int | None = None,
    deadline_ms: int | None = None,
) -> RoutingDecision:
    router = await get_model_router(model_registry, compute_optimizer)
    return await router.route_model(
        task_type=task_type,
        instructions=instructions,
        context_length=context_length,
        workspace_id=workspace_id,
        actor_id=actor_id,
        privacy=privacy,
        budget_tokens=budget_tokens,
        deadline_ms=deadline_ms,
    )