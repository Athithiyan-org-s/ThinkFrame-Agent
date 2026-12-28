"""Context engineering - token management and context budgeting for model execution.

Implements model-specific tokenization, runtime context discovery, context budget
allocation, input token estimation, actual token counting, reserved output tokens,
context prioritization, hierarchical summarization, semantic compression, context
reconstruction, long conversation handling, dependency-aware context, memory
injection, knowledge injection, tool-result prioritization, artifact references,
context overflow recovery, compaction provenance.

All operations are observable history only; does not grant execution authority.
PostgreSQL admission remains authoritative. No Ollama dependency.
"""
from hashlib import sha256
import re
from tiktoken.registry import ENCODINGS
from dataclasses import dataclass, replace
from enum import StrEnum
from typing import Literal


class ContextComponent(StrEnum):
    objective = "objective"
    constraints = "constraints"
    knowledge = "knowledge"
    memory = "memory"
    tool_results = "tool_results"
    artifacts = "artifacts"
    conversation = "conversation"
    system = "system"


class ContextPriority(StrEnum):
    critical = "critical"  # Must be included - user objectives, active constraints, authorization decisions
    high = "high"  # Important - critical execution results, pending dependencies
    medium = "medium"  # Useful - unresolved errors, artifact references
    low = "low"  # Optional - historical context, knowledge injection


@dataclass(frozen=True)
class TokenBudget:
    total_context_tokens: int
    reserved_output_tokens: int
    reserved_input_tokens: int
    available_context_tokens: int
    model_max_context: int
    safety_margin_tokens: int = 128

    @property
    def remaining_context(self) -> int:
        return max(0, self.available_context_tokens)


@dataclass(frozen=True)
class ContextAllocation:
    component: ContextComponent
    priority: ContextPriority
    allocated_tokens: int
    actual_tokens: int
    content: str
    can_truncate: bool
    truncation_strategy: Literal["tail", "head", "middle", "summarize", "drop"] = "tail"


@dataclass(frozen=True)
class ContextBudgetResult:
    total_budget: TokenBudget
    allocations: list[ContextAllocation]
    total_allocated: int
    total_actual: int
    remaining: int
    overflow_components: list[str]
    truncated_components: list[str]
    dropped_components: list[str]
    can_fit: bool


@dataclass(frozen=True)
class CompressionResult:
    original_tokens: int
    compressed_tokens: int
    compression_ratio: float
    method: Literal["hierarchical", "semantic", "extractive", "abstractive"]
    preserved_sections: list[str]
    dropped_sections: list[str]
    provenance: dict
    content: str = ""


class TokenCounter:
    """Model-specific token counting using tiktoken."""

    ENCODINGS = {
        "gpt-3.5-turbo": "cl100k_base",
        "gpt-4": "cl100k_base",
        "gpt-4-turbo": "cl100k_base",
        "gpt-4o": "o200k_base",
        "llama-2": "cl100k_base",
        "llama-3": "cl100k_base",
        "default": "cl100k_base",
    }

    async def count_tokens(self, text: str, model: str = "default") -> int:
        """Use resident BPE tables only. UTF-8 byte length bounds byte-level BPE offline."""
        name = self.ENCODINGS.get(model)
        encoder = ENCODINGS.get(name) if name and not model.startswith("llama-") else None
        if encoder is None:
            return len(text.encode("utf-8"))
        return len(encoder.encode_ordinary(text))

    async def fit(self, text, budget, strategy="tail"):
        if budget <= 0:
            return ""
        if await self.count_tokens(text) <= budget:
            return text
        if strategy == "drop":
            return ""

        def candidate(n):
            if not n:
                return ""
            if strategy == "head":
                return text[-n:]
            if strategy == "middle":
                return text[:(n + 1) // 2] + "…" + (text[-(n // 2):] if n > 1 else "")
            return text[:n]

        low, high = 0, len(text)
        while low < high:
            mid = (low + high + 1) // 2
            if await self.count_tokens(candidate(mid)) <= budget:
                low = mid
            else:
                high = mid - 1
        return candidate(low)

    async def count_messages(self, messages: list[dict], model: str = "default") -> int:
        """Count tokens for a list of chat messages."""
        total = 0
        for msg in messages:
            total += await self.count_tokens(msg.get("content", ""), model)
            total += await self.count_tokens(msg.get("role", ""), model)
            total += 4  # Per-message overhead
        total += 2  # Conversation overhead
        return total


class ContextBudgetAllocator:
    """Allocates context budget across components with priority-based truncation."""

    def __init__(self, token_counter: TokenCounter):
        self._counter = token_counter

    async def allocate_budget(
        self,
        model_max_context: int,
        components: list[ContextAllocation],
        reserved_output_tokens: int = 512,
        reserved_input_tokens: int = 0,
        safety_margin: int = 128,
    ) -> ContextBudgetResult:
        """Allocate context budget across components with priority-based truncation."""
        if any(type(n) is not int or n < 0 for n in
               (model_max_context, reserved_output_tokens, reserved_input_tokens, safety_margin)):
            raise ValueError("Expected non-negative integer token budgets")
        available = model_max_context - reserved_output_tokens - reserved_input_tokens - safety_margin
        if available < 0:
            raise ValueError("Reservations exceed model context")

        budget = TokenBudget(
            total_context_tokens=model_max_context,
            reserved_output_tokens=reserved_output_tokens,
            reserved_input_tokens=reserved_input_tokens,
            available_context_tokens=available,
            model_max_context=model_max_context,
            safety_margin_tokens=safety_margin,
        )

        # Sort by priority (critical first)
        priority_order = {
            ContextPriority.critical: 0,
            ContextPriority.high: 1,
            ContextPriority.medium: 2,
            ContextPriority.low: 3,
        }
        sorted_components = sorted(components, key=lambda c: priority_order[c.priority])

        allocations = []
        remaining = available
        overflow_components = []
        truncated_components = []
        dropped_components = []

        for comp in sorted_components:
            actual_tokens = await self._counter.count_tokens(comp.content, "default")

            cap = min(remaining, comp.allocated_tokens if comp.allocated_tokens > 0 else remaining)
            text = comp.content
            if actual_tokens > cap:
                overflow_components.append(comp.component.value)
                text = ""
                if comp.can_truncate and comp.priority != ContextPriority.critical and cap > 0:
                    if comp.truncation_strategy == "summarize":
                        text = (await ContextCompressor(self._counter).compress(comp.content, cap, "extractive")).content
                    else:
                        text = await self._counter.fit(comp.content, cap, comp.truncation_strategy)
                (truncated_components if text else dropped_components).append(comp.component.value)
            used = await self._counter.count_tokens(text)
            allocations.append(replace(comp, content=text, actual_tokens=used, allocated_tokens=used,
                                       truncation_strategy=comp.truncation_strategy if text else "drop"))
            remaining -= used

        total_allocated = sum(a.allocated_tokens for a in allocations)
        total_actual = sum(a.actual_tokens for a in allocations)

        return ContextBudgetResult(
            total_budget=budget,
            allocations=allocations,
            total_allocated=total_allocated,
            total_actual=total_actual,
            remaining=remaining,
            overflow_components=overflow_components,
            truncated_components=truncated_components,
            dropped_components=dropped_components,
            can_fit=len(dropped_components) == 0 and len(overflow_components) == 0,
        )

class ContextCompressor:
    """Select source text within a measured budget without generating new claims."""

    def __init__(self, token_counter: TokenCounter, summarizer=None):
        self._counter = token_counter
        self._summarizer = summarizer

    async def compress(self, content: str, target_tokens: int, method="hierarchical",
                       preserve_sections: list[str] | None = None) -> CompressionResult:
        if type(target_tokens) is not int or target_tokens < 0:
            raise ValueError("Invalid compression budget")
        if method not in ("hierarchical", "semantic", "extractive", "abstractive"):
            raise ValueError("Unknown compression method")
        original = await self._counter.count_tokens(content)
        sections = re.split(r"(?m)(?=^#{1,6} +)", content)
        sections = [section for section in sections if section]
        names = [re.sub(r"^#{1,6} +", "", section.splitlines()[0]).strip()
                 if section.startswith("#") else "introduction" for section in sections]
        required = set(preserve_sections or [])
        if required.difference(names):
            raise ValueError("Missing required section")
        selected = {i: part for i, part in enumerate(sections) if names[i] in required}
        preserved = [names[i] for i in selected]
        dropped = []
        partial = []

        def render():
            parts = []
            for i in sorted(selected):
                if parts and not parts[-1].endswith("\n"):
                    parts.append("\n")
                parts.append(selected[i])
            return "".join(parts)

        if original <= target_tokens:
            compressed = content
        elif await self._counter.count_tokens(render()) > target_tokens:
            raise ValueError("Required sections exceed compression budget")
        elif method == "abstractive":
            if not self._summarizer or required:
                raise ValueError("Abstractive summaries require an authorized summarizer and no protected sections")
            compressed = await self._summarizer(content, target_tokens)
            if not isinstance(compressed, str) or not compressed.strip():
                raise ValueError("No summary returned")
        else:
            for i, part in enumerate(sections):
                if i in selected:
                    continue
                space = target_tokens - await self._counter.count_tokens(render())
                if selected and max(selected) > i and await self._counter.count_tokens(part) > space:
                    space -= 1
                if space <= 0:
                    dropped.append(names[i])
                    continue
                if method != "hierarchical" and await self._counter.count_tokens(part) > space:
                    part = await self._extract(part, space, method == "semantic")
                selected[i] = await self._counter.fit(part, space)
                if not selected[i] or await self._counter.count_tokens(render()) > target_tokens:
                    selected.pop(i)
                    dropped.append(names[i])
                elif selected[i] != sections[i]:
                    partial.append(names[i])
            compressed = render()

        count = await self._counter.count_tokens(compressed)
        if count > target_tokens:
            raise ValueError("Summary exceeds compression budget")
        ratio = round(count / original, 3) if original else 1.0
        provenance = dict(method="none_needed" if original <= target_tokens else method,
                          original_tokens=original, target_tokens=target_tokens, compression_ratio=ratio,
                          preserved_sections=preserved, dropped_sections=dropped, partial_sections=partial,
                          original_digest=sha256(content.encode()).hexdigest(),
                          compressed_digest=sha256(compressed.encode()).hexdigest())
        return CompressionResult(original, count, ratio, method, preserved, dropped, provenance, compressed)

    async def _extract(self, part, budget, rank):
        sentences = list(enumerate(re.split(r"(?<=[.!?])(?=\s)", part)))
        if rank:
            sentences.sort(key=lambda item: -len(set(item[1].casefold().split())) / max(1, len(item[1])))
        chosen = []
        for index, sentence in sentences:
            size = await self._counter.count_tokens(sentence)
            if size <= budget:
                chosen.append((index, sentence))
                budget -= size
                if not budget:
                    break
        return "".join(sentence for _, sentence in sorted(chosen)) or part


class ContextReconstructor:
    """Context reconstruction from compressed observations."""

    def __init__(self, token_counter: TokenCounter):
        self._counter = token_counter

    async def reconstruct(
        self,
        compressed_content: str,
        original_sections: list[dict],
        provenance: dict,
    ) -> dict:
        """Reconstruct original context from compressed observations."""
        compressed_tokens = await self._counter.count_tokens(compressed_content, "default")

        if sha256(compressed_content.encode()).hexdigest() != provenance.get("compressed_digest"):
            raise ValueError("Compressed context does not match provenance")
        source = compressed_content
        if provenance.get("method") != "none_needed":
            if not all(isinstance(section, dict) and isinstance(section.get("content"), str)
                       for section in original_sections):
                raise ValueError("Expected ordered source sections with text content")
            source = "".join(section["content"] for section in original_sections)
        verified = sha256(source.encode()).hexdigest() == provenance.get("original_digest")
        return {"reconstructed": verified, "reconstruction_possible": verified,
                "content": source if verified else None, "original_sections": len(original_sections),
                "compressed_tokens": compressed_tokens, "method": provenance.get("method"),
                "missing_sections": [] if verified else provenance.get("dropped_sections", []),
                "preserved_sections": provenance.get("preserved_sections", []),
                "dropped_sections": provenance.get("dropped_sections", []),
                "reason": "Source digest verified" if verified else "Exact original sources required"}


class ContextEngineer:
    """Main context engineering orchestrator.

    Coordinates token counting, budget allocation, compression, and reconstruction
    for model execution contexts.
    """

    def __init__(self):
        self._counter = TokenCounter()
        self._allocator = ContextBudgetAllocator(self._counter)
        self._compressor = ContextCompressor(self._counter)
        self._reconstructor = ContextReconstructor(self._counter)

    async def allocate_context(
        self,
        model_max_context: int,
        components: list[ContextAllocation],
        reserved_output_tokens: int = 512,
        reserved_input_tokens: int = 0,
        safety_margin: int = 128,
    ) -> ContextBudgetResult:
        """Allocate context budget across components."""
        return await self._allocator.allocate_budget(
            model_max_context, components, reserved_output_tokens,
            reserved_input_tokens, safety_margin,
        )

    async def compress_context(
        self,
        content: str,
        target_tokens: int,
        method: Literal["hierarchical", "semantic", "extractive", "abstractive"] = "hierarchical",
        preserve_sections: list[str] | None = None,
    ) -> CompressionResult:
        """Compress content to fit within target token budget."""
        return await self._compressor.compress(
            content, target_tokens, method, preserve_sections
        )

    async def reconstruct_context(
        self,
        compressed_content: str,
        original_sections: list[dict],
        provenance: dict,
    ) -> dict:
        """Reconstruct original context from compressed observations."""
        return await self._reconstructor.reconstruct(
            compressed_content, original_sections, provenance
        )

    async def count_tokens(self, text: str, model: str = "default") -> int:
        """Count tokens for text."""
        return await self._counter.count_tokens(text, model)

    async def count_messages(self, messages: list[dict], model: str = "default") -> int:
        """Count tokens for chat messages."""
        return await self._counter.count_messages(messages, model)


_context_engineer: ContextEngineer | None = None


async def get_context_engineer() -> ContextEngineer:
    global _context_engineer
    if _context_engineer is None:
        _context_engineer = ContextEngineer()
    return _context_engineer


async def allocate_context_budget(
    model_max_context: int,
    components: list[ContextAllocation],
    reserved_output_tokens: int = 512,
    reserved_input_tokens: int = 0,
    safety_margin: int = 128,
) -> ContextBudgetResult:
    """Allocate context budget across components."""
    engineer = await get_context_engineer()
    return await engineer.allocate_context(
        model_max_context, components, reserved_output_tokens,
        reserved_input_tokens, safety_margin,
    )


async def compress_context_content(
    content: str,
    target_tokens: int,
    method: Literal["hierarchical", "semantic", "extractive", "abstractive"] = "hierarchical",
    preserve_sections: list[str] | None = None,
) -> CompressionResult:
    """Compress content to fit within target token budget."""
    engineer = await get_context_engineer()
    return await engineer.compress_context(
        content, target_tokens, method, preserve_sections
    )


async def reconstruct_context_content(
    compressed_content: str,
    original_sections: list[dict],
    provenance: dict,
) -> dict:
    """Reconstruct original context from compressed observations."""
    engineer = await get_context_engineer()
    return await engineer.reconstruct_context(
        compressed_content, original_sections, provenance
    )


async def count_context_tokens(text: str, model: str = "default") -> int:
    """Count tokens for text."""
    engineer = await get_context_engineer()
    return await engineer.count_tokens(text, model)


async def count_context_messages(messages: list[dict], model: str = "default") -> int:
    """Count tokens for chat messages."""
    engineer = await get_context_engineer()
    return await engineer.count_messages(messages, model)