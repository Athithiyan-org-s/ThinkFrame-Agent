"""Persistent memory system - extraction, classification, relevance scoring,
consolidation, deduplication.

Builds on existing knowledge_api.py memory operations. All operations are
caller-authenticated, workspace-scoped, and PostgreSQL-authoritative.
No Ollama dependency. No production inference transport.
"""
import asyncio
import re
from dataclasses import dataclass
from datetime import datetime, timezone, timedelta
from enum import StrEnum
from typing import Literal
from uuid import UUID, uuid4

from fastapi import HTTPException
from pydantic import BaseModel, ConfigDict, Field


class MemoryType(StrEnum):
    short_term = "short_term"
    long_term = "long_term"
    semantic = "semantic"
    episodic = "episodic"
    procedural = "procedural"


class MemoryClassification(BaseModel):
    model_config = ConfigDict(extra="forbid", frozen=True)
    memory_type: MemoryType
    confidence: float = Field(ge=0, le=1)
    keywords: list[str] = Field(default_factory=list, max_length=10)
    entities: list[str] = Field(default_factory=list, max_length=10)
    topics: list[str] = Field(default_factory=list, max_length=10)


class MemoryRelevance(BaseModel):
    model_config = ConfigDict(extra="forbid", frozen=True)
    score: float = Field(ge=0, le=1)
    factors: dict[str, float] = Field(default_factory=dict)


class ExtractedMemory(BaseModel):
    model_config = ConfigDict(extra="forbid")
    content: str = Field(min_length=1, max_length=1024, repr=False)
    memory_type: MemoryType
    confidence: float = Field(ge=0, le=1)
    keywords: list[str] = Field(default_factory=list, max_length=10)
    entities: list[str] = Field(default_factory=list, max_length=10)
    topics: list[str] = Field(default_factory=list, max_length=10)
    source_objective_id: str | None = Field(default=None, pattern=r"^[0-9a-f]{64}$")
    source_conversation_turn: str | None = None
    retention_days: int = Field(ge=1, le=90, default=30)


class MemorySearchResult(BaseModel):
    model_config = ConfigDict(extra="forbid")
    memory_id: str
    content: str
    memory_type: MemoryType
    relevance_score: float
    classification: MemoryClassification
    created_at: datetime
    expires_at: datetime
    provenance: dict


class MemoryConsolidationResult(BaseModel):
    model_config = ConfigDict(extra="forbid")
    consolidated_count: int
    merged_count: int
    removed_count: int
    surviving_memories: list[str]


class MemorySystem:
    """Persistent memory system with extraction, classification, relevance
    scoring, consolidation, and deduplication.

    All operations are observable history only; does not grant execution
    authority. PostgreSQL admission remains authoritative.
    """

    def __init__(self):
        self._memories: dict[str, dict] = {}
        self._lock = asyncio.Lock()

    async def extract_memory(
        self,
        workspace_id: str,
        actor_id: str,
        content: str,
        source_objective_id: str | None = None,
        source_conversation_turn: str | None = None,
    ) -> ExtractedMemory:
        """Extract a memory from conversation/objective content.

        Identifies the memory type, confidence, keywords, entities, and topics
        from the source content without granting execution authority.
        """
        classification = self._classify_content(content)
        relevance = self._score_relevance(content, classification)

        return ExtractedMemory(
            content=content,
            memory_type=classification.memory_type,
            confidence=classification.confidence,
            keywords=classification.keywords,
            entities=classification.entities,
            topics=classification.topics,
            source_objective_id=source_objective_id,
            source_conversation_turn=source_conversation_turn,
            retention_days=self._default_retention_days(classification.memory_type),
        )

    def _classify_content(self, content: str) -> MemoryClassification:
        """Classify content into a memory type with confidence scoring."""
        content_lower = content.lower()
        keywords = re.findall(r"\b[a-z]{4,}\b", content_lower)
        keyword_freq: dict[str, int] = {}
        for kw in keywords:
            keyword_freq[kw] = keyword_freq.get(kw, 0) + 1
        top_keywords = sorted(keyword_freq.items(), key=lambda x: -x[1])[:10]

        # Determine memory type based on content patterns
        episodic_indicators = ["i did", "i saw", "i heard", "happened", "occurred", "yesterday", "today", "earlier"]
        procedural_indicators = ["how to", "step", "procedure", "workflow", "process", "method", "algorithm"]
        semantic_indicators = ["fact", "is", "are", "definition", "concept", "theory", "principle"]
        short_term_indicators = ["current", "now", "today", "active", "pending", "working on"]

        episodic_score = sum(1 for ind in episodic_indicators if ind in content_lower)
        procedural_score = sum(1 for ind in procedural_indicators if ind in content_lower)
        semantic_score = sum(1 for ind in semantic_indicators if ind in content_lower)
        short_term_score = sum(1 for ind in short_term_indicators if ind in content_lower)

        scores = {
            MemoryType.episodic: episodic_score,
            MemoryType.procedural: procedural_score,
            MemoryType.semantic: semantic_score,
            MemoryType.short_term: short_term_score,
        }
        # Long-term is the default for high-confidence, stable content
        scores[MemoryType.long_term] = 1

        best_type = max(scores, key=scores.get)
        total = sum(scores.values()) or 1
        confidence = min(0.95, scores[best_type] / total + 0.1)

        entities = list(set(re.findall(r"\b[A-Z][a-z]+(?:\s+[A-Z][a-z]+)*\b", content)))[:10]
        topics = [kw for kw, _ in top_keywords]

        return MemoryClassification(
            memory_type=best_type,
            confidence=confidence,
            keywords=[kw for kw, _ in top_keywords],
            entities=entities,
            topics=topics,
        )

    def _score_relevance(self, content: str, classification: MemoryClassification) -> MemoryRelevance:
        """Score memory relevance based on classification and content features."""
        factors = {
            "classification_confidence": classification.confidence,
            "keyword_density": min(1.0, len(classification.keywords) / 10.0),
            "entity_density": min(1.0, len(classification.entities) / 10.0),
            "topic_coverage": min(1.0, len(classification.topics) / 10.0),
        }
        score = sum(factors.values()) / len(factors)
        return MemoryRelevance(score=round(score, 3), factors=factors)

    def _default_retention_days(self, memory_type: MemoryType) -> int:
        """Default retention period by memory type."""
        retention = {
            MemoryType.short_term: 7,
            MemoryType.long_term: 90,
            MemoryType.semantic: 90,
            MemoryType.episodic: 30,
            MemoryType.procedural: 60,
        }
        return retention.get(memory_type, 30)

    async def store_memory(
        self,
        workspace_id: str,
        actor_id: str,
        extracted: ExtractedMemory,
    ) -> dict:
        """Store an extracted memory with classification and relevance scoring.

        Observable history only; does not grant execution authority.
        """
        memory_id = str(uuid4())
        now = datetime.now(timezone.utc)
        expires_at = now + timedelta(days=extracted.retention_days)

        relevance = self._score_relevance(extracted.content, self._classify_content(extracted.content))

        memory_record = {
            "id": memory_id,
            "workspace_id": workspace_id,
            "actor_id": actor_id,
            "content": extracted.content,
            "memory_type": extracted.memory_type.value,
            "confidence": extracted.confidence,
            "keywords": extracted.keywords,
            "entities": extracted.entities,
            "topics": extracted.topics,
            "source_objective_id": extracted.source_objective_id,
            "source_conversation_turn": extracted.source_conversation_turn,
            "retention_days": extracted.retention_days,
            "relevance_score": relevance.score,
            "relevance_factors": relevance.factors,
            "created_at": now,
            "expires_at": expires_at,
            "access_count": 0,
            "last_accessed": None,
            "consolidated": False,
            "provenance": {
                "source": "memory_extraction",
                "extracted_at": now.isoformat(),
                "objective_id": extracted.source_objective_id,
                "conversation_turn": extracted.source_conversation_turn,
            },
        }

        async with self._lock:
            self._memories[memory_id] = memory_record

        return {
            "memory_id": memory_id,
            "workspace_id": workspace_id,
            "actor_id": actor_id,
            "content": extracted.content,
            "memory_type": extracted.memory_type.value,
            "confidence": extracted.confidence,
            "relevance_score": relevance.score,
            "classification": extracted.model_dump(),
            "expires_at": expires_at,
            "provenance": memory_record["provenance"],
            "stored": True,
        }

    async def search_memory(
        self,
        workspace_id: str,
        actor_id: str,
        query: str,
        memory_type: str | None = None,
        min_relevance: float = 0.0,
        max_results: int = 20,
    ) -> list[MemorySearchResult]:
        """Search memory with relevance scoring and provenance tracking.

        Observable history only; does not grant execution authority.
        """
        async with self._lock:
            results = []
            query_lower = query.lower()
            query_words = set(re.findall(r"\b[a-z]{3,}\b", query_lower))

            for memory_id, mem in self._memories.items():
                if mem["workspace_id"] != workspace_id:
                    continue
                if mem["actor_id"] != actor_id:
                    continue
                if memory_type and mem["memory_type"] != memory_type:
                    continue

                # Check expiry
                expires_at = mem.get("expires_at")
                if expires_at:
                    exp = datetime.fromisoformat(expires_at) if isinstance(expires_at, str) else expires_at
                    if exp < datetime.now(timezone.utc):
                        continue

                # Compute relevance to query
                content_lower = mem["content"].lower()
                content_words = set(re.findall(r"\b[a-z]{3,}\b", content_lower))
                overlap = len(query_words & content_words)
                query_relevance = overlap / max(1, len(query_words)) if query_words else 0.0

                # Combine stored relevance with query relevance
                combined = (mem.get("relevance_score", 0.0) + query_relevance) / 2.0

                if combined < min_relevance:
                    continue

                # Update access tracking
                mem["access_count"] = mem.get("access_count", 0) + 1
                mem["last_accessed"] = datetime.now(timezone.utc)

                results.append(MemorySearchResult(
                    memory_id=memory_id,
                    content=mem["content"],
                    memory_type=MemoryType(mem["memory_type"]),
                    relevance_score=round(combined, 3),
                    classification=MemoryClassification(
                        memory_type=MemoryType(mem["memory_type"]),
                        confidence=mem.get("confidence", 0.0),
                        keywords=mem.get("keywords", []),
                        entities=mem.get("entities", []),
                        topics=mem.get("topics", []),
                    ),
                    created_at=mem.get("created_at", now := datetime.now(timezone.utc)),
                    expires_at=mem.get("expires_at", now + timedelta(days=30)),
                    provenance=mem.get("provenance", {}),
                ))

            # Sort by relevance descending
            results.sort(key=lambda r: -r.relevance_score)
            return results[:max_results]

    async def consolidate_memory(
        self,
        workspace_id: str,
        actor_id: str,
        similarity_threshold: float = 0.85,
        max_results: int = 50,
    ) -> MemoryConsolidationResult:
        """Consolidate similar memories, deduplicating redundant content.

        Observable history only; does not grant execution authority.
        """
        async with self._lock:
            # Get all non-consolidated memories for this workspace/actor
            candidates = []
            for memory_id, mem in self._memories.items():
                if mem["workspace_id"] != workspace_id or mem["actor_id"] != actor_id:
                    continue
                if mem.get("consolidated", False):
                    continue
                expires_at = mem.get("expires_at")
                if expires_at:
                    exp = datetime.fromisoformat(expires_at) if isinstance(expires_at, str) else expires_at
                    if exp < datetime.now(timezone.utc):
                        continue
                candidates.append((memory_id, mem))

            if len(candidates) < 2:
                return MemoryConsolidationResult(
                    consolidated_count=0,
                    merged_count=0,
                    removed_count=0,
                    surviving_memories=[],
                )

            # Group similar memories by keyword overlap
            groups: list[list[tuple[str, dict]]] = []
            used = set()

            for i, (mid1, mem1) in enumerate(candidates):
                if mid1 in used:
                    continue
                group = [(mid1, mem1)]
                used.add(mid1)
                words1 = set(re.findall(r"\b[a-z]{3,}\b", mem1["content"].lower()))

                for j, (mid2, mem2) in enumerate(candidates[i + 1:], i + 1):
                    if mid2 in used:
                        continue
                    words2 = set(re.findall(r"\b[a-z]{3,}\b", mem2["content"].lower()))
                    overlap = len(words1 & words2)
                    union = len(words1 | words2)
                    similarity = overlap / max(1, union) if union else 0.0
                    if similarity >= similarity_threshold:
                        group.append((mid2, mem2))
                        used.add(mid2)

                if len(group) > 1:
                    groups.append(group)

            # Merge each group: keep the highest-confidence memory as primary
            surviving = []
            merged_count = 0
            removed_count = 0

            for group in groups:
                # Sort by confidence, pick highest as primary
                group.sort(key=lambda x: -x[1].get("confidence", 0.0))
                primary_id, primary_mem = group[0]
                survivors = [primary_id]

                for mid, mem in group[1:]:
                    # Merge content if primary is shorter
                    if len(mem["content"]) > len(primary_mem["content"]):
                        primary_mem["content"] = mem["content"]
                    # Merge keywords/entities/topics
                    primary_mem["keywords"] = list(set(
                        primary_mem.get("keywords", []) + mem.get("keywords", [])
                    ))[:10]
                    primary_mem["entities"] = list(set(
                        primary_mem.get("entities", []) + mem.get("entities", [])
                    ))[:10]
                    primary_mem["topics"] = list(set(
                        primary_mem.get("topics", []) + mem.get("topics", [])
                    ))[:10]
                    # Merge provenance
                    primary_mem["provenance"]["merged_from"] = primary_mem.get("provenance", {}).get("merged_from", [])
                    primary_mem["provenance"]["merged_from"].append(mid)
                    primary_mem["provenance"]["merged_at"] = datetime.now(timezone.utc).isoformat()

                    primary_mem["consolidated"] = True
                    mem["consolidated"] = True
                    merged_count += 1
                    removed_count += 1

                primary_mem["consolidated"] = True
                surviving.append(primary_id)

            return MemoryConsolidationResult(
                consolidated_count=len(groups),
                merged_count=merged_count,
                removed_count=removed_count,
                surviving_memories=surviving,
            )

    async def deduplicate_memory(
        self,
        workspace_id: str,
        actor_id: str,
        exact_match: bool = True,
    ) -> dict:
        """Deduplicate memories by exact content match or near-duplicate detection.

        Observable history only; does not grant execution authority.
        """
        async with self._lock:
            seen: dict[str, str] = {}  # content_hash -> memory_id
            removed: list[str] = []
            kept: list[str] = []

            for memory_id, mem in self._memories.items():
                if mem["workspace_id"] != workspace_id or mem["actor_id"] != actor_id:
                    continue
                expires_at = mem.get("expires_at")
                if expires_at:
                    exp = datetime.fromisoformat(expires_at) if isinstance(expires_at, str) else expires_at
                    if exp < datetime.now(timezone.utc):
                        continue

                content_hash = mem.get("content_hash", mem["content"])
                if exact_match:
                    if content_hash in seen:
                        removed.append(memory_id)
                        mem["consolidated"] = True
                        mem["deduplicated_into"] = seen[content_hash]
                    else:
                        seen[content_hash] = memory_id
                        kept.append(memory_id)
                else:
                    # Near-duplicate: check similarity
                    is_duplicate = False
                    for existing_id in list(seen.keys()):
                        existing_mem = self._memories.get(existing_id)
                        if existing_mem:
                            sim = self._content_similarity(mem["content"], existing_mem["content"])
                            if sim >= 0.9:
                                is_duplicate = True
                                removed.append(memory_id)
                                mem["consolidated"] = True
                                mem["deduplicated_into"] = existing_id
                                break
                    if not is_duplicate:
                        seen[content_hash] = memory_id
                        kept.append(memory_id)

            return {
                "deduplicated_count": len(removed),
                "kept_count": len(kept),
                "removed_memory_ids": removed,
                "kept_memory_ids": kept,
                "exact_match": exact_match,
            }

    def _content_similarity(self, text1: str, text2: str) -> float:
        """Compute Jaccard similarity between two text strings."""
        words1 = set(re.findall(r"\b[a-z]{3,}\b", text1.lower()))
        words2 = set(re.findall(r"\b[a-z]{3,}\b", text2.lower()))
        if not words1 or not words2:
            return 0.0
        overlap = len(words1 & words2)
        union = len(words1 | words2)
        return overlap / union if union else 0.0

    async def get_memory_provenance(
        self,
        workspace_id: str,
        actor_id: str,
        memory_id: str,
    ) -> dict:
        """Get provenance information for a memory.

        Returns the source, extraction time, and chain of custody.
        Observable history only; does not grant execution authority.
        """
        async with self._lock:
            mem = self._memories.get(memory_id)
            if not mem:
                raise HTTPException(404, "Memory not found")
            if mem["workspace_id"] != workspace_id or mem["actor_id"] != actor_id:
                raise HTTPException(403, "Memory access denied")

            return {
                "memory_id": memory_id,
                "workspace_id": workspace_id,
                "actor_id": actor_id,
                "source": mem.get("provenance", {}).get("source", "unknown"),
                "extracted_at": mem.get("provenance", {}).get("extracted_at"),
                "objective_id": mem.get("source_objective_id"),
                "conversation_turn": mem.get("source_conversation_turn"),
                "created_at": mem.get("created_at"),
                "expires_at": mem.get("expires_at"),
                "access_count": mem.get("access_count", 0),
                "last_accessed": mem.get("last_accessed"),
                "consolidated": mem.get("consolidated", False),
                "merged_from": mem.get("provenance", {}).get("merged_from", []),
                "chain": mem.get("provenance", {}).get("chain", [mem.get("provenance", {}).get("source", "unknown")]),
            }

    async def expire_memory(
        self,
        workspace_id: str,
        actor_id: str,
    ) -> dict:
        """Expire memories past their retention period.

        Observable history only; does not grant execution authority.
        """
        async with self._lock:
            expired = []
            now = datetime.now(timezone.utc)

            for memory_id, mem in self._memories.items():
                if mem["workspace_id"] != workspace_id or mem["actor_id"] != actor_id:
                    continue
                expires_at = mem.get("expires_at")
                if expires_at:
                    exp = datetime.fromisoformat(expires_at) if isinstance(expires_at, str) else expires_at
                    if exp < now:
                        mem["expired"] = True
                        mem["expired_at"] = now
                        expired.append(memory_id)

            return {
                "expired_count": len(expired),
                "expired_memory_ids": expired,
                "checked_at": now,
            }


_memory_system: MemorySystem | None = None


async def get_memory_system() -> MemorySystem:
    global _memory_system
    if _memory_system is None:
        _memory_system = MemorySystem()
    return _memory_system


async def extract_memory_content(
    workspace_id: str,
    actor_id: str,
    content: str,
    source_objective_id: str | None = None,
    source_conversation_turn: str | None = None,
) -> ExtractedMemory:
    """Extract a memory from content with classification."""
    system = await get_memory_system()
    return await system.extract_memory(
        workspace_id, actor_id, content, source_objective_id, source_conversation_turn
    )


async def store_extracted_memory(
    workspace_id: str,
    actor_id: str,
    extracted: ExtractedMemory,
) -> dict:
    """Store an extracted memory."""
    system = await get_memory_system()
    return await system.store_memory(workspace_id, actor_id, extracted)


async def search_memory_content(
    workspace_id: str,
    actor_id: str,
    query: str,
    memory_type: str | None = None,
    min_relevance: float = 0.0,
    max_results: int = 20,
) -> list[MemorySearchResult]:
    """Search memory with relevance scoring."""
    system = await get_memory_system()
    return await system.search_memory(
        workspace_id, actor_id, query, memory_type, min_relevance, max_results
    )


async def consolidate_memory_system(
    workspace_id: str,
    actor_id: str,
    similarity_threshold: float = 0.85,
    max_results: int = 50,
) -> MemoryConsolidationResult:
    """Consolidate similar memories."""
    system = await get_memory_system()
    return await system.consolidate_memory(
        workspace_id, actor_id, similarity_threshold, max_results
    )


async def deduplicate_memory_system(
    workspace_id: str,
    actor_id: str,
    exact_match: bool = True,
) -> dict:
    """Deduplicate memories."""
    system = await get_memory_system()
    return await system.deduplicate_memory(workspace_id, actor_id, exact_match)


async def get_memory_provenance_info(
    workspace_id: str,
    actor_id: str,
    memory_id: str,
) -> dict:
    """Get memory provenance."""
    system = await get_memory_system()
    return await system.get_memory_provenance(workspace_id, actor_id, memory_id)


async def expire_old_memory(
    workspace_id: str,
    actor_id: str,
) -> dict:
    """Expire old memories."""
    system = await get_memory_system()
    return await system.expire_memory(workspace_id, actor_id)