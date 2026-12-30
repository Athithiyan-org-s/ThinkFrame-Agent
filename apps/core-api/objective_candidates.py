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


ACTIONS = {
    "clarify_candidate": ("candidate_selection", "candidate_selected"),
    "correct_candidate": ("candidate_correction", "candidate_corrected"),
    "invalidate_candidate": ("candidate_invalidation", "candidate_invalidated"),
}


def _review_reference(event, anchor):
    ref = event["reference"]
    source, _, conversation = ref["version"].partition("/")
    if (set(ref) != {"kind", "id", "version", "digest"} or ref["kind"] != "conversation_turn"
            or ref["id"] != event["candidate_turn_id"] or str(UUID(ref["id"])) != ref["id"]
            or not re.fullmatch("[0-9a-f]{64}", ref["digest"]) or source != anchor
            or str(UUID(conversation)) != conversation or str(UUID(event["candidate_id"])) != event["candidate_id"]):
        raise ValueError("Invalid turn receipt")
    return ref


def _review_history(events, anchor):
    if not isinstance(events, list) or len(events) > 32:
        raise ValueError("Unexpected candidate count")
    records, replacements, history = {}, {}, []
    for row in events:
        ref = _review_reference(row, anchor)
        key, action, previous = row["candidate_id"], row["action"], row["previous_candidate_id"]
        if (action not in {pair[0] for pair in ACTIONS.values()} or key in records
                or type(row["available"]) is not bool or datetime.fromisoformat(row["created_at"]).utcoffset() is None
                or (action == "candidate_selection") != (previous is None)):
            raise ValueError("Invalid candidate history")
        if previous:
            if (previous in replacements or previous not in records
                    or records[previous]["action"] == "candidate_invalidation"
                    or (action == "candidate_invalidation") != (ref == records[previous]["reference"])):
                raise ValueError("Invalid candidate replacement")
            replacements[previous] = action
        records[key] = dict(candidate_id=key, action=action, previous_candidate_id=previous,
                            candidate_turn_id=ref["id"], reference=ref, available=row["available"],
                            created_at=row["created_at"])
        history.append(records[key])
    selected, corrected, invalidated = [], [], []
    for key, item in records.items():
        if item["action"] == "candidate_invalidation":
            continue
        if key not in replacements:
            selected.append(item)
        elif replacements[key] == "candidate_correction":
            corrected.append(item)
        else:
            invalidated.append(item)
    return dict(selected_candidates=selected, corrected_candidates=corrected,
                invalidated_candidates=invalidated, clarification_history=history)


async def review_candidates(upstream, headers, actor, body):
    """One authoritative transaction per decision. Never replay a mutation on failure."""
    action, state = ACTIONS.get(body.operation, ("read", None))
    previous = getattr(body, "previous_candidate_id", None) or getattr(body, "candidate_id", None)
    anchor, turn = getattr(body, "anchor_turn_id", None), getattr(body, "candidate_turn_id", None)
    digest = getattr(body, "candidate_text_digest", None)
    reason = getattr(body, "selection_reason", None) or getattr(body, "reason", None)
    if reason is not None and not reason.strip():
        raise HTTPException(400, "Enter a review reason")
    result = await rpc(upstream, headers, "objective_candidate_review", {
        "p_workspace": str(body.workspace_id), "p_id": str(body.id), "p_version": body.version,
        "p_action": action, "p_request": str(body.request_id) if state else None,
        "p_anchor": str(anchor) if anchor else None, "p_turn": str(turn) if turn else None,
        "p_previous": str(previous) if previous else None, "p_digest": digest, "p_reason": reason,
    }, dict)
    try:
        bound = result["anchor_turn_id"]
        if ((result["workspace_id"], result["actor_id"], result["id"], result["intake_version"]) !=
                (str(body.workspace_id), str(actor), str(body.id), body.version)
                or type(result["intake_version"]) is not int or result["execution_authorized"] is not False
                or str(UUID(bound)) != bound or anchor and bound != str(anchor)):
            raise ValueError
        if state:
            ref = _review_reference(result, bound)
            if (result["request_id"] != str(body.request_id) or result["action"] != action
                    or result["previous_candidate_id"] != (str(previous) if previous else None)
                    or turn and ref["id"] != str(turn) or digest and ref["digest"] != digest):
                raise ValueError
            return candidate_response(actor, body, state=state, request_id=result["request_id"],
                                      candidate_id=str(previous) if action == "candidate_invalidation" else result["candidate_id"],
                                      receipt_id=result["candidate_id"], previous_candidate_id=result["previous_candidate_id"],
                                      anchor_turn_id=bound, candidate_turn_id=ref["id"], reference=ref)
        history = _review_history(result["events"], bound)
    except (ValueError, TypeError, KeyError, AttributeError, OverflowError):
        raise HTTPException(502, "Candidate receipt unavailable. Read the current review history") from None
    if body.operation == "retrieve_candidates":
        return candidate_response(actor, body, anchor_turn_id=bound, can_select=result.get("can_select") is True, **history)
    return await _candidate_draft(upstream, headers, actor, body, bound, history["selected_candidates"])


async def _candidate_draft(upstream, headers, actor, body, anchor, selected):
    """Build a reviewable revision. No accepted proposal or released result is changed."""
    from objective_intake import Intake, stored_intake
    from objective_planning import plan_tasks

    if not selected or any(not item["available"] for item in selected):
        raise HTTPException(409, "Review the current retained turns and withdraw unavailable selections")
    intake = await candidate_scope(upstream, headers, actor, body)
    if str(intake.conversation_anchor) != anchor or body.version >= 15:
        raise HTTPException(409, "Read the current objective before revising the evidence")
    data = intake.model_dump(mode="json")
    existing = {str(source.id): source for source in intake.sources if source.kind == "conversation_turn"}
    changes = 0
    for item in selected:
        ref = item["reference"]
        old = existing.get(ref["id"])
        if old:
            if old.model_dump(mode="json", exclude_none=True) != ref:
                raise HTTPException(409, "The attached turn changed")
            continue
        data["sources"].append(ref)
        changes += 1
    if not changes:
        raise HTTPException(409, "Selected turns are already attached")
    try:
        draft = Intake.model_validate(data)
        contract = stored_intake(draft)
        plan = plan_tasks(draft, body.id, can_delegate=not draft.interpretation_only)
    except ValueError:
        raise HTTPException(409, "Review incompatible evidence or source limits") from None
    plan.update(execution_authorized=False, requires_revision=True)
    return candidate_response(actor, body, revised_intake=contract, revised_plan=plan, replanned=True,
                              based_on_candidates=len(selected), requires_revision=True)
