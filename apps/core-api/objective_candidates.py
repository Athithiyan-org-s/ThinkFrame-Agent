"""Caller-scoped retained turn discovery. No model invocation or execution grants."""
import asyncio
import re
from datetime import datetime, timezone
from hashlib import sha256
from uuid import UUID

from fastapi import HTTPException

from gemini_chat_contracts import GeminiRun, caller_allowed
from offline_api import rpc


async def turn_choices(upstream, headers, actor, workspace, root, version, anchor):
    """Check the full metadata snapshot before offering any individual turn."""
    history = await rpc(upstream, headers, "objective_turn_choices", {
        "p_workspace": str(workspace), "p_id": str(root), "p_version": version,
    }, dict)
    try:
        entries = history["choices"]
        if ((history["actor_id"], history["workspace_id"], history["id"], history["version"]) !=
                (str(actor), str(workspace), str(root), version) or type(history["version"]) is not int
                or not isinstance(entries, list) or len(entries) > 16):
            raise ValueError
        thread = None
        previous = None
        turns = {}
        for entry in entries:
            ref = entry["reference"]
            stamp = datetime.fromisoformat(entry["created_at"])
            source, _, conversation = ref["version"].partition("/")
            key = (stamp, UUID(ref["id"]))
            if (set(ref) != {"kind", "id", "version", "digest"} or ref["kind"] != "conversation_turn"
                    or not re.fullmatch("[0-9a-f]{64}", ref["digest"]) or str(key[1]) != ref["id"]
                    or not anchor or source != str(anchor) or str(UUID(conversation)) != conversation
                    or thread not in (None, conversation) or ref["id"] in turns
                    or stamp.utcoffset() is None or previous is not None and key >= previous):
                raise ValueError
            turns[ref["id"]] = {"reference": ref, "created_at": entry["created_at"]}
            thread = conversation
            previous = key
        return turns
    except (AttributeError, KeyError, TypeError, ValueError, OverflowError):
        raise HTTPException(502, "Invalid conversation snapshot") from None


async def candidate_scope(upstream, headers, actor, body):
    from objective_intake import Intake, project

    row = await rpc(upstream, headers, "objective_intake", {
        "p_workspace": str(body.workspace_id), "p_id": str(body.id), "p_operation": "read",
        "p_version": None, "p_request": None, "p_data": None,
    }, dict)
    view = project(row, actor=actor, workspace=body.workspace_id, objective_id=body.id)
    if (type(view.get("version")) is not int or view["version"] != body.version or not view.get("intake")
            or view.get("execution") or view.get("state") not in ("clarification_required", "ready_for_planning")):
        raise HTTPException(409, "Read the current objective before reviewing candidates")
    intake = Intake.model_validate(view["intake"])
    if getattr(body, "anchor_turn_id", None) not in (None, intake.conversation_anchor):
        raise HTTPException(409, "Review the selected conversation anchor")
    return intake


def candidate_response(actor, body, **values):
    return {"id": str(body.id), "actor_id": str(actor), "workspace_id": str(body.workspace_id),
            "intake_version": body.version, **values, "execution_authorized": False}


async def read_candidates(upstream, headers, actor, body):
    intake = await candidate_scope(upstream, headers, actor, body)
    if not intake.conversation_anchor:
        raise HTTPException(409, "Choose a retained conversation before reviewing answers")
    anchor = str(intake.conversation_anchor)
    turns = await turn_choices(upstream, headers, actor, body.workspace_id, body.id, body.version, anchor)
    operation = body.operation
    if operation == "preview_candidate":
        ids = [str(body.candidate_turn_id)]
        if ids[0] not in turns:
            raise HTTPException(409, "Candidate no longer available")
    elif operation == "compare_candidates":
        ids = list(map(str, body.candidate_ids))
        if len(set(ids)) != len(ids):
            raise HTTPException(400, "Choose distinct candidate turns")
    else:
        ids = [key for key in turns if key != anchor]

    # Metadata discovery remains possible when reading private answers is disabled.
    can_read = caller_allowed(actor, body.workspace_id)
    if not can_read and operation in {"preview_candidate", "compare_candidates"}:
        raise HTTPException(403, "Retained answer review unavailable")
    limiter = asyncio.Semaphore(3)
    words = set(re.findall(r"\w+", intake.instructions.casefold()))

    async def inspect(key):
        if key not in turns:
            return {"candidate_turn_id": key, "available": False, "reason": "Turn unavailable"}
        entry = turns[key]
        ref = entry["reference"]
        index = list(turns).index(key)
        distance = index if anchor in turns else index + 1
        recency = round(1 - distance / 17, 3)
        result = dict(candidate_turn_id=key, candidate_text_digest=ref["digest"], created_at=entry["created_at"],
                      available=True, turn_index=index, distance_from_anchor=distance, recency_score=recency,
                      combined_score=recency, ranking_basis="eligible_turn_order", reference=ref)
        if not can_read:
            return result
        async with limiter:
            run = await rpc(upstream, headers, "read_gemini_chat", {
                "p_workspace": str(body.workspace_id), "p_id": key,
            }, GeminiRun)
        if ((run.id, run.workspace_id, run.actor_id) != (UUID(key), body.workspace_id, actor)
                or run.created_at != datetime.fromisoformat(entry["created_at"])
                or run.expires_at.utcoffset() is None or run.expires_at <= datetime.now(timezone.utc)
                or run.answer_state != "available" or not run.answer or len(run.answer.encode()) > 1600
                or sha256(run.answer.encode()).hexdigest() != ref["digest"]):
            raise HTTPException(409, "Retained answer changed. Review the conversation again")
        limit = 500 if operation == "preview_candidate" else 200
        overlap = len(words.intersection(re.findall(r"\w+", run.answer.casefold()))) / max(1, len(words))
        ambiguous = bool(re.search(r"\b(this|that|the previous|the earlier|the latest)\b", run.answer, re.I))
        relevance = round(.4 * recency + .6 * overlap, 3)
        return {**result, "candidate_text_preview": run.answer[:limit], "truncated": len(run.answer) > limit,
                "ranking_basis": "word_overlap_and_eligible_turn_order", "relevance_score": relevance,
                "word_overlap": round(overlap, 3), "ambiguity_score": .3 if ambiguous else 0,
                "combined_score": round(relevance * (.7 if ambiguous else 1), 3)}

    results = await asyncio.gather(*(inspect(key) for key in ids), return_exceptions=True)
    for result in results:
        if isinstance(result, BaseException):
            raise result
    if operation == "preview_candidate":
        return candidate_response(actor, body, **results[0])
    if operation == "compare_candidates":
        return candidate_response(actor, body, comparison=results, compared_count=len(results))
    results.sort(key=lambda item: -item["combined_score"])
    if operation == "rank_candidates":
        return candidate_response(actor, body, anchor_turn_id=anchor, ranked_candidates=results, total=len(results))
    return candidate_response(actor, body, anchor_turn_id=anchor, anchor_index=0 if anchor in turns else None,
                              candidates=results, candidate_count=len(results))
