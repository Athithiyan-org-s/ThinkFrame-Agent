"""Bounded alternative plans over authoritative graph observations.

This module proposes structure only. It does not call inference, reserve a
resource, authorize a capability, reconstruct erased inputs or dispatch work.
The existing controller persists proposals and PostgreSQL accepts revisions.
"""
import asyncio
from copy import deepcopy
from dataclasses import dataclass
from hashlib import sha256
import json
import re
from uuid import UUID

from agent_plan import Plan
from durable_worker import WorkerUnavailable


IDENTIFIER = re.compile(r"[a-z][a-z0-9_-]{0,15}")
DIGEST = re.compile(r"[a-f0-9]{64}")
DEFINITION_KEYS = {"id", "action", "objective", "max_output", "after", "when", "tool", "input", "family", "prompt", "seed"}
REASONS = {"specialist_failure", "capability_unavailable", "dependency_failure", "context_changed",
           "resource_changed", "budget_changed", "partial_results", "owner_revision"}


def canonical(value):
    return json.dumps(value, sort_keys=True, separators=(",", ":"), ensure_ascii=False, allow_nan=False)


def validate_plan(value, *, allow_final_successor=False):
    if (not isinstance(value, dict) or set(value) != {"version", "tasks"}
            or value.get("version") != 1 or type(value["version"]) is not int
            or not isinstance(value["tasks"], list) or not 2 <= len(value["tasks"]) <= 15
            or len(canonical(value).encode()) > 16384):
        raise ValueError("Invalid alternative graph")
    known = set()
    referenced = set()
    for position, node in enumerate(value["tasks"]):
        if (not isinstance(node, dict) or set(node) - DEFINITION_KEYS
                or not {"id", "action", "objective", "max_output", "after"} <= set(node)
                or not isinstance(node["id"], str) or not IDENTIFIER.fullmatch(node["id"])
                or node["id"] in known or node["action"] not in {"local", "gemini", "tool", "knowledge", "media"}
                or not isinstance(node["objective"], str) or not node["objective"].strip()
                or len(node["objective"].encode()) > 240 or "\x00" in node["objective"]
                or type(node["max_output"]) is not int or not isinstance(node["after"], list)
                or any(not isinstance(dependency, str) for dependency in node["after"])
                or set(node["after"]) - known or len(set(node["after"])) != len(node["after"])):
            raise ValueError("Invalid alternative task")
        if "when" in node:
            check = node["when"]
            if (not isinstance(check, dict) or check.get("node") not in node["after"]
                    or check.get("field") not in ("kind", "text")
                    or check.get("op") not in ("exists", "equals", "not_equals", "contains", "not_contains")
                    or set(check) != ({"node", "field", "op"} if check["op"] == "exists"
                                      else {"node", "field", "op", "value"})
                    or "value" in check and (not isinstance(check["value"], str)
                        or "\x00" in check["value"] or len(check["value"].encode()) > 256)):
                raise ValueError("Invalid released dependency condition")
        final = position == len(value["tasks"]) - 1
        if final:
            sinks = [item["id"] for item in value["tasks"][:-1] if item["id"] not in referenced]
            if ((not allow_final_successor and node["id"] != "finish")
                    or node["action"] != "local" or node["after"] != sinks
                    or not 1 <= node["max_output"] <= 256 or "when" in node):
                raise ValueError("Invalid final synthesis")
        elif node["id"] == "finish" or (node["action"] in {"local", "gemini"}
                                      and not 1 <= node["max_output"] <= 160):
            raise ValueError("Invalid specialist allocation")
        elif node["action"] in {"tool", "knowledge", "media"} and node["max_output"] != 0:
            raise ValueError("Non-model operations do not reserve model output tokens")
        known.add(node["id"])
        referenced.update(node["after"])
    Plan.from_proposal({"version": 1, "tasks": [
        {key: node[key] for key in ("id", "action", "after")} for node in value["tasks"]
    ]}, step_limit=15)
    return deepcopy(value)


def validate_context(value, workspace, actor, root):
    if (not isinstance(value, dict)
            or (value.get("workspace_id"), value.get("actor_id"), value.get("id"))
            != (str(workspace), str(actor), str(root))):
        raise ValueError("Graph adaptation scope changed")
    if value.get("state") != "bound":
        return value
    if (type(value.get("graph_revision")) is not int or not 1 <= value["graph_revision"] <= 8
            or not isinstance(value.get("graph_digest"), str) or not DIGEST.fullmatch(value["graph_digest"])):
        raise ValueError("Invalid graph revision identity")
    validate_plan(value.get("plan"), allow_final_successor=True)
    observation = value.get("observation")
    if (not isinstance(observation, dict) or not isinstance(observation.get("digest"), str)
            or not DIGEST.fullmatch(observation["digest"])
            or observation.get("graph_revision") != value["graph_revision"]
            or observation.get("graph_digest") != value["graph_digest"]
            or not isinstance(observation.get("nodes"), list) or len(observation["nodes"]) != len(value["plan"]["tasks"])
            or not isinstance(observation.get("capabilities"), dict)
            or not isinstance(observation.get("released_evidence"), list)
            or not isinstance(observation.get("activation_blockers"), list)):
        raise ValueError("Invalid graph observation")
    measured = sha256(canonical({key: item for key, item in observation.items() if key != "digest"}).encode()).hexdigest()
    if measured != observation["digest"]:
        raise ValueError("Observation digest changed")
    if [node.get("id") for node in observation["nodes"]] != [node["id"] for node in value["plan"]["tasks"]]:
        raise ValueError("Observation node identities changed")
    for node in observation["nodes"]:
        if any(type(node.get(key)) is not bool for key in ("retained", "released", "unresolved", "pre_dispatch_failure")):
            raise ValueError("Invalid failure evidence")
        if "cancellation_requested" in node and type(node["cancellation_requested"]) is not bool:
            raise ValueError("Invalid cancellation evidence")
        if node.get("job_id") is not None and str(UUID(node["job_id"])) != node["job_id"]:
            raise ValueError("Invalid attempt identity")
    budget = observation.get("budget")
    limits = {"remaining_attempts": 16, "local_input_remaining": 65536,
              "local_output_remaining": 5120, "hosted_tokens_remaining": 4001280}
    if not isinstance(budget, dict) or set(budget) != set(limits) or any(
            type(budget[key]) is not int or not 0 <= budget[key] <= maximum for key, maximum in limits.items()):
        raise ValueError("Invalid remaining resources")
    return value


@dataclass(frozen=True)
class Alternative:
    plan: dict
    reason: str
    replacements: dict
    alternatives: list

    def payload(self, context):
        return {"p_graph_digest": context["graph_digest"], "p_revision": context["graph_revision"],
                "p_observation_digest": context["observation"]["digest"], "p_plan": self.plan,
                "p_reason": self.reason, "p_replacements": self.replacements, "p_alternatives": self.alternatives}


def _fresh_id(context, previous):
    used = {node["id"] for node in context["plan"]["tasks"]}
    used.update(context.get("used_node_ids", []))
    for history in context.get("history", []):
        used.update(history.get("added_nodes", []))
    for nonce in range(256):
        suffix = sha256(f"{context['id']}:{context['graph_revision']}:{previous}:{nonce}".encode()).hexdigest()[:7]
        identity = f"r{context['graph_revision'] + 1}_{previous[:5]}_{suffix}"[:16]
        if identity not in used:
            return identity
    raise ValueError("No unused bounded node identity")


def _local_options(context, *, previous=None, previous_device=None, minimum_output=1,
                   previous_capacity=None, require_larger=False, require_alternative=False):
    candidates = []
    for item in context["observation"]["capabilities"].get("local", []):
        if not isinstance(item, dict) or not isinstance(item.get("route"), dict) or not isinstance(item.get("context_profile"), dict):
            continue
        route, profile = item["route"], item["context_profile"]
        alias, device = route.get("alias"), item.get("device")
        if (item.get("available") is not True or route.get("mode") != "registered"
                or not isinstance(alias, str) or not alias
                or not isinstance(device, str) or not device
                or type(profile.get("effective")) is not int or profile["effective"] <= minimum_output
                or type(route.get("max_output")) is not int or route["max_output"] < minimum_output):
            continue
        if require_alternative and alias == previous and (previous_device is None or device == previous_device):
            continue
        if require_larger:
            # A known context overflow must not simply repeat the same
            # measured capacity. If the old capacity was lost, require a
            # different registered model rather than guess its capacity.
            if type(previous_capacity) is int and previous_capacity > 0:
                if profile["effective"] <= previous_capacity:
                    continue
            elif alias == previous or previous is None:
                continue
        candidates.append(item)
    # Availability remains advisory; the eventual exact grant, tokenizer
    # measurement and atomic admission still govern execution.
    return sorted(candidates, key=lambda item: (
        item["route"].get("alias") == previous and item["device"] == previous_device,
        item["route"].get("alias") == previous,
        -item["context_profile"]["effective"], item["route"]["alias"], item["device"]))


def _replacement_output_budget(context, identity):
    """Keep the output ceilings of all other unadmitted local tasks intact."""
    observed = {node["id"]: node for node in context["observation"]["nodes"]}
    other_output = sum(node["max_output"] for node in context["plan"]["tasks"]
                       if node["id"] != identity and node["action"] == "local"
                       and not observed[node["id"]].get("job_id"))
    return max(0, context["observation"]["budget"]["local_output_remaining"] - other_output)


def _within_remaining(context, plan):
    observed = {node["id"]: node for node in context["observation"]["nodes"]}
    pending = [node for node in plan["tasks"] if not observed.get(node["id"], {}).get("job_id")]
    budget = context["observation"]["budget"]
    return (len(pending) <= budget["remaining_attempts"]
            and sum(node["max_output"] for node in pending if node["action"] == "local") <= budget["local_output_remaining"]
            and (budget["local_input_remaining"] > 0 or not any(node["action"] == "local" for node in pending))
            and (budget["hosted_tokens_remaining"] > 0 or not any(node["action"] == "gemini" for node in pending)))


def _productive_pending(context, observed):
    """Identify work that can still produce evidence without replacing a prerequisite."""
    viable = set()
    pending = set()
    budget = context["observation"]["budget"]
    for node in context["plan"]["tasks"][:-1]:
        identity = node["id"]
        status = observed[identity]
        if status["released"] and status["retained"] and not status["unresolved"]:
            viable.add(identity)
            continue
        if (status["retained"] and not status["unresolved"] and not status.get("job_id")
                and not status.get("cancellation_requested")
                and status.get("state") in {"ready", "waiting"}
                and not set(node["after"]) - viable
                and (node["action"] != "gemini" or budget["hosted_tokens_remaining"] > 0)
                and (node["action"] != "local" or (budget["local_input_remaining"] > 0
                     and budget["local_output_remaining"] >= node["max_output"]))):
            viable.add(identity)
            pending.add(identity)
    return pending


def _partial_plan(context, reason):
    observed = {node["id"]: node for node in context["observation"]["nodes"]}
    final_def = context["plan"]["tasks"][-1]
    final_id = final_def["id"]
    final_status = observed[final_id]
    if (final_status.get("job_id") or final_status.get("attempt_erased")
            or final_status.get("cancellation_requested")
            or final_status["released"] or final_status["unresolved"] or not final_status["retained"]
            or final_status.get("state") in {"cancelled", "unavailable"}):
        return None
    if _productive_pending(context, observed):
        # Do not discard independently viable work to manufacture a partial
        # result. A later observation can reconsider after that work settles.
        return None
    kept = []
    keep_ids = set()
    specialists = context["plan"]["tasks"][:-1]
    for node in specialists:
        status = observed[node["id"]]
        if (status["released"] and status["retained"] and not status["unresolved"]
                and not set(node["after"]) - keep_ids):
            kept.append(deepcopy(node))
            keep_ids.add(node["id"])
    if not kept or len(kept) == len(specialists):
        return None
    # Include only the closed, retained evidence subgraph. Never rewrite an
    # attempted definition to disguise a missing or erased prerequisite.
    referenced = {dependency for node in kept for dependency in node["after"]}
    finish = deepcopy(final_def)
    finish["after"] = [node["id"] for node in kept if node["id"] not in referenced]
    finish["objective"] = "Synthesize the retained released evidence. Explicitly report omitted, failed, cancelled or unavailable work; do not imply the original objective was fully completed."
    budget = context["observation"]["budget"]
    headroom = min(finish["max_output"], budget["local_output_remaining"])
    if headroom < 1 or budget["local_input_remaining"] < 1:
        return None
    options = _local_options(context)
    if not options:
        return None

    def output_capacity(option):
        return min(headroom, option["route"]["max_output"], option["context_profile"]["effective"] - 1)

    choice = max(options, key=output_capacity)
    finish["max_output"] = output_capacity(choice)
    plan = {"version": 1, "tasks": [*kept, finish]}
    if plan == context["plan"] or not _within_remaining(context, plan):
        return None
    return Alternative(validate_plan(plan, allow_final_successor=True), reason, {}, [{
        "node": final_id, "action": "local", "model": choice["route"]["alias"],
        "device": choice["device"], "reason": reason,
    }])


def _pending_final_budget_plan(context, observed):
    """Revise only an unattempted synthesis whose output ceiling no longer fits."""
    finish = context["plan"]["tasks"][-1]
    final_id = finish["id"]
    status = observed[final_id]
    reason = status.get("resource_wait_reason") or status.get("blocked_reason")
    if (status.get("job_id") or status.get("attempt_erased") or status.get("cancellation_requested")
            or status["released"] or status["unresolved"] or not status["retained"]
            or status.get("state") not in {"ready", "blocked"}
            or reason != "LOCAL_OBJECTIVE_TOKEN_CAPACITY"):
        return None
    # Keep every existing definition and its dependency evidence. This
    # proposal cannot bypass an unfinished/uncertain prerequisite.
    dependencies = [observed[identity] for identity in finish["after"]]
    if (not any(item["released"] and item["retained"] for item in dependencies)
            or any(item["unresolved"] or not item["retained"]
                   or (not item["released"] and item.get("state") not in {
                       "failed", "cancelled", "skipped", "unavailable", "blocked"})
                   for item in dependencies)):
        return None
    ceiling = _replacement_output_budget(context, final_id)
    if not 1 <= ceiling < finish["max_output"]:
        # Input-token exhaustion does not justify reducing output unless
        # the observed output ceiling is also insufficient.
        return None
    if context["observation"]["budget"]["local_input_remaining"] <= 0:
        return None
    options = _local_options(context, minimum_output=ceiling)
    if not options:
        return None
    choice = options[0]
    plan = deepcopy(context["plan"])
    plan["tasks"][-1]["max_output"] = ceiling
    if not _within_remaining(context, plan):
        return None
    return Alternative(validate_plan(plan, allow_final_successor=True), "budget_changed", {}, [{
        "node": final_id, "action": "local", "model": choice["route"]["alias"],
        "device": choice["device"], "reason": "budget_changed",
    }])


def _failure_classification(original, status):
    failure = status.get("state") == "failed"
    reason_code = ((status.get("error_code") if failure else None)
                   or status.get("resource_wait_reason") or status.get("blocked_reason")
                   or status.get("error_code") or "")
    if not failure and not reason_code:
        return None, reason_code
    resize_local = (original["action"] == "local" and not status.get("job_id")
                    and not status.get("attempt_erased")
                    and reason_code == "LOCAL_OBJECTIVE_TOKEN_CAPACITY")
    if resize_local:
        return "budget_changed", reason_code
    if original["action"] == "gemini" and (
            "QUOTA" in reason_code or reason_code == "GEMINI_OBJECTIVE_TOKEN_CAPACITY"):
        return "capability_unavailable", reason_code
    if "TOKEN_CAPACITY" in reason_code or "ATTEMPT" in reason_code or "BUDGET" in reason_code or "QUOTA" in reason_code:
        return "budget_blocked", reason_code
    if "CONTEXT" in reason_code or "MODEL_CONTRACT" in reason_code:
        return "context_changed", reason_code
    if "DEPENDENC" in reason_code:
        return "dependency_blocked", reason_code
    if "UNAVAILABLE" in reason_code or "ELIGIBILITY" in reason_code:
        return "capability_unavailable", reason_code
    if "CAPACITY" in reason_code:
        return "resource_changed", reason_code
    if failure:
        return "specialist_failure", reason_code
    return None, reason_code


def _final_successor_plan(context, observed):
    """Propose an immutable successor for a settled failed or cancelled final node."""
    final_def = context["plan"]["tasks"][-1]
    final_id = final_def["id"]
    final_status = observed[final_id]
    attempted = bool(final_status.get("job_id") or final_status.get("attempt_erased")
                     or final_status.get("cancellation_requested"))
    if (not attempted or final_status["released"] or final_status["unresolved"]
            or not final_status["retained"]
            or final_status.get("execution_state") in {"queued", "running"}
            or final_status.get("state") not in {"failed", "cancelled"}):
        return None
    if _productive_pending(context, observed):
        return None
    kept = []
    keep_ids = set()
    specialists = context["plan"]["tasks"][:-1]
    for node in specialists:
        status = observed[node["id"]]
        if (status["released"] and status["retained"] and not status["unresolved"]
                and not set(node["after"]) - keep_ids):
            kept.append(deepcopy(node))
            keep_ids.add(node["id"])
    if not kept:
        return None
    referenced = {dependency for node in kept for dependency in node["after"]}
    sinks = [node["id"] for node in kept if node["id"] not in referenced]
    reason, reason_code = _failure_classification(final_def, final_status)
    if reason in (None, "budget_blocked", "dependency_blocked"):
        reason = "partial_results" if len(kept) < len(specialists) else "specialist_failure"
    if len(kept) < len(specialists) and reason == "specialist_failure":
        reason = "partial_results"
    output_budget = _replacement_output_budget(context, final_id)
    if output_budget < 1 or context["observation"]["budget"]["local_input_remaining"] <= 0:
        return None
    require_larger = reason_code in {
        "LOCAL_CONTEXT_EXCEEDED", "LOCAL_SPECIALIST_CONTEXT_LIMIT", "CONTEXT_OVERFLOW"}
    output_exhausted = reason_code == "LOCAL_OUTPUT_LIMIT"
    minimum_output = final_def["max_output"] + 1 if output_exhausted else 1
    if minimum_output > min(output_budget, 256):
        return None
    previous_model = final_status.get("model_id")
    require_alternative = (not output_exhausted and final_status.get("state") == "failed" and (
        reason in {"specialist_failure", "capability_unavailable", "resource_changed"}
        or "MODEL_CONTRACT" in reason_code))
    if require_alternative and not previous_model:
        # A missing placement cannot establish independence from the failed one.
        return None
    options = _local_options(
        context, previous=previous_model, previous_device=final_status.get("device"),
        minimum_output=minimum_output,
        previous_capacity=final_status.get("context_capacity"),
        require_alternative=require_alternative,
        require_larger=require_larger)
    if not options:
        return None
    successor_id = _fresh_id(context, "finish")
    successor = deepcopy(final_def)
    successor["id"] = successor_id
    successor["after"] = sinks

    def output_ceiling(option):
        effective = option["context_profile"]["effective"]
        context_ceiling = effective - 1 if output_exhausted else max(1, effective // 4)
        requested = 256 if output_exhausted else final_def["max_output"]
        return min(requested, option["route"]["max_output"], context_ceiling, output_budget)

    choice = max(options, key=output_ceiling) if output_exhausted else options[0]
    successor["max_output"] = output_ceiling(choice)
    if len(kept) < len(specialists):
        successor["objective"] = ("Synthesize the retained released evidence. Explicitly report omitted, "
                                  "failed, cancelled or unavailable work; do not imply the original objective was fully completed.")
    plan = {"version": 1, "tasks": [*kept, successor]}
    if not _within_remaining(context, plan):
        return None
    return Alternative(validate_plan(plan, allow_final_successor=True), reason, {final_id: successor_id}, [{
        "node": successor_id, "action": "local", "model": choice["route"]["alias"],
        "device": choice["device"], "reason": reason,
    }])


def propose_alternative(context, *, target=None):
    """Choose a bounded change from actual failures/capacity, never fixed roles."""
    if context.get("state") != "bound" or context["graph_revision"] >= 8:
        return None
    observed = {node["id"]: node for node in context["observation"]["nodes"]}
    if target is not None and target not in observed:
        raise ValueError("Unknown adaptation target")
    definitions = context["plan"]["tasks"]
    final_id = definitions[-1]["id"]
    # Only an owner targeting the current final can ask for another part.
    # The unattended controller never supplies a target.
    if target == final_id and observed[final_id]["released"]:
        graph = context.get("graph") or {}
        status = observed[final_id]
        options = _local_options(context)
        if (graph.get("synthesis_output_limited") is not True or graph.get("final_node_id") != final_id
                or graph.get("synthesis_history_unavailable") or context["observation"]["activation_blockers"]
                or not status["retained"] or status["unresolved"] or not options):
            return None
        plan = deepcopy(context["plan"])
        successor = plan["tasks"][-1]
        successor["id"] = _fresh_id(context, "finish")
        choice = options[0]
        successor["max_output"] = min(256, choice["route"]["max_output"],
                                      context["observation"]["budget"]["local_output_remaining"])
        if successor["max_output"] < 1 or not _within_remaining(context, plan):
            return None
        return Alternative(validate_plan(plan, allow_final_successor=True), "owner_revision",
                           {final_id: successor["id"]}, [{
                               "node": successor["id"], "action": "local", "model": choice["route"]["alias"],
                               "device": choice["device"], "reason": "Continue the released answer under a new grant",
                           }])
    if (observed[final_id]["released"]
            or context["observation"]["activation_blockers"]
            or not context["observation"]["budget"]["remaining_attempts"]):
        return None
    if target in (None, final_id):
        final_budget = _pending_final_budget_plan(context, observed)
        if final_budget is not None:
            return final_budget
        if target == final_id:
            return _final_successor_plan(context, observed)
    budget_blocked = False
    neural_replacements = context["observation"].get("neural_replacements", {})
    for original in definitions[:-1]:
        identity = original["id"]
        if target is not None and identity != target:
            continue
        status = observed[identity]
        reviewed_media = original["action"] == "media" and target == identity and identity in neural_replacements
        if original["action"] == "media" and not reviewed_media:
            continue
        if not reviewed_media and (status["released"] or status["unresolved"] or status.get("cancellation_requested") is True
                or status.get("state") in {"cancelled", "unavailable"}
                or status.get("execution_state") in {"queued", "running", "cancelled", "history_erased"}):
            continue
        failure = status.get("state") == "failed"
        if not status["retained"]:
            continue
        # A replacement must still satisfy its original prerequisites. A
        # descendant cannot fix a failed/erased source by changing its model.
        if any(not observed[dependency]["released"] or not observed[dependency]["retained"]
               or observed[dependency]["unresolved"] for dependency in original["after"]):
            continue
        reason, reason_code = (("owner_revision", None) if reviewed_media else _failure_classification(original, status))
        if reason is None or reason == "dependency_blocked":
            continue
        if reason == "budget_blocked":
            budget_blocked = True
            continue
        resize_local = (original["action"] == "local" and not status.get("job_id")
                        and reason_code == "LOCAL_OBJECTIVE_TOKEN_CAPACITY")
        if resize_local:
            budget_blocked = True
        updated = deepcopy(original)
        alternatives = []
        if original["action"] in {"local", "gemini"}:
            output_budget = _replacement_output_budget(context, identity)
            if not output_budget:
                continue
            if resize_local and output_budget >= original["max_output"]:
                # The ledger does not say whether the reviewed prompt fits
                # the remaining input capacity. A smaller output cannot
                # resolve input exhaustion on its own.
                continue
            options = _local_options(
                context, previous=status.get("model_id"), previous_device=status.get("device"),
                previous_capacity=status.get("context_capacity"),
                require_alternative=original["action"] == "local" and (
                    reason in {"specialist_failure", "capability_unavailable", "resource_changed"}
                    or "MODEL_CONTRACT" in reason_code),
                require_larger=original["action"] == "local" and reason_code in {
                    "LOCAL_CONTEXT_EXCEEDED", "LOCAL_SPECIALIST_CONTEXT_LIMIT", "CONTEXT_OVERFLOW"})
            if not options:
                continue
            choice = options[0]
            updated["action"] = "local"
            updated["max_output"] = min(updated["max_output"], choice["route"]["max_output"],
                                        max(1, choice["context_profile"]["effective"] // 4),
                                        output_budget, 160)
            if resize_local:
                # This definition has never been admitted. Retain its node
                # and dependency identities and require exact renewed review.
                tasks = [updated if node["id"] == identity else node for node in definitions]
                plan = {"version": 1, "tasks": tasks}
                if _within_remaining(context, plan):
                    return Alternative(validate_plan(plan, allow_final_successor=True), reason, {}, [{
                        "node": identity, "action": "local", "model": choice["route"]["alias"],
                        "device": choice["device"], "reason": reason,
                    }])
                continue
            alternatives = [{"node": "", "action": "local", "model": choice["route"]["alias"],
                             "device": choice["device"], "reason": reason}]
        elif not reviewed_media and (not failure or not status["pre_dispatch_failure"]):
            # Deterministic failed pure operations or missing private media do
            # not become arbitrary model approximations or blind replays.
            continue
        replacement = _fresh_id(context, identity)
        updated["id"] = replacement
        if alternatives:
            alternatives[0]["node"] = replacement
        tasks = []
        unsafe = False
        for definition in definitions:
            node = deepcopy(updated if definition["id"] == identity else definition)
            if identity in node["after"]:
                if observed[definition["id"]].get("job_id"):
                    unsafe = True
                    break
                node["after"] = [replacement if item == identity else item for item in node["after"]]
                if node.get("when", {}).get("node") == identity:
                    node["when"]["node"] = replacement
            tasks.append(node)
        if unsafe:
            continue
        plan = {"version": 1, "tasks": tasks}
        if _within_remaining(context, plan):
            return Alternative(validate_plan(plan, allow_final_successor=True), reason, {identity: replacement}, alternatives)
    if target is None:
        successor = _final_successor_plan(context, observed)
        if successor is not None:
            return successor
    if budget_blocked:
        return _partial_plan(context, "budget_changed")
    if any(node["released"] for node in observed.values()) and any(
            node.get("state") in {"failed", "cancelled", "unavailable", "blocked"} and not node["unresolved"]
            for node in observed.values()):
        return _partial_plan(context, "partial_results")
    return None


async def _read_controller_context(rpc, binding, root, workspace, actor):
    raw = await rpc("read_graph_adaptation_context", {**binding, "p_root": str(root)})
    if not isinstance(raw, (str, bytes)) or len(raw.encode() if isinstance(raw, str) else raw) > 131072:
        raise WorkerUnavailable("Invalid graph observation size")
    try:
        return validate_context(json.loads(raw), workspace, actor, root)
    except (ValueError, TypeError, KeyError, AttributeError, RecursionError):
        raise WorkerUnavailable("Graph adaptation contract unavailable") from None


async def observe_controller(rpc, binding, root, workspace, actor):
    """One fenced pass inside the existing workflow controller, no new queue."""
    context = await _read_controller_context(rpc, binding, root, workspace, actor)
    if context.get("state") != "bound" or context.get("observed") is True:
        return
    try:
        alternative = propose_alternative(context)
        payload = alternative.payload(context) if alternative else {
            "p_graph_digest": context["graph_digest"], "p_revision": context["graph_revision"],
            "p_observation_digest": context["observation"]["digest"], "p_plan": None,
            "p_reason": "partial_results", "p_replacements": {}, "p_alternatives": []}
    except (ValueError, TypeError, KeyError, AttributeError, RecursionError):
        raise WorkerUnavailable("Graph adaptation contract unavailable") from None
    try:
        receipt = json.loads(await rpc("record_graph_adaptation", {**binding, "p_root": str(root), **payload}))
        if (not isinstance(receipt, dict) or receipt.get("root_id") != str(root)
                or receipt.get("graph_digest") != context["graph_digest"]
                or receipt.get("observation_digest") != context["observation"]["digest"]
                or receipt.get("state") not in {"already_observed", "observed", "proposed"}):
            raise ValueError("Graph observation receipt mismatch")
        if receipt["state"] == "proposed" and str(UUID(receipt["proposal_id"])) != receipt["proposal_id"]:
            raise ValueError("Invalid graph proposal identity")
    except (WorkerUnavailable, ValueError, TypeError, KeyError, AttributeError, RecursionError):
        # A proposal and its observation may have committed atomically even
        # if their acknowledgement was lost. Read under the original lease;
        # never repeat the write or infer that a different observation settled.
        try:
            async with asyncio.timeout(2):
                current = await _read_controller_context(rpc, binding, root, workspace, actor)
            if (current.get("state") == "bound" and current.get("observed") is True
                    and current["graph_revision"] == context["graph_revision"]
                    and current["graph_digest"] == context["graph_digest"]
                    and current["observation"]["digest"] == context["observation"]["digest"]):
                return
        except (WorkerUnavailable, TimeoutError):
            pass
        # Advice remains optional; the caller retains confirmed child
        # admissions. A later fair scanner pass may consult durable state.
        raise WorkerUnavailable("Graph observation outcome unavailable") from None
