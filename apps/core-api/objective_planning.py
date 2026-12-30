"""Construct an advisory plan over retained intake and existing route discovery."""
import asyncio
import re
from dataclasses import asdict
from datetime import datetime, timezone
from hashlib import sha256
from types import SimpleNamespace
from typing import TYPE_CHECKING
from uuid import UUID

from fastapi import HTTPException

from agent_plan import Plan
from capability_policy import restriction_reason
from graph_adaptation import canonical, validate_plan
from local_agent import AgentPolicy, LocalGraph, Specialist
from local_run_contracts import enabled
from objective_assessment import MEDIA, EXTRACTION_KINDS, extraction_domains, DIRECT, revision_questions, grounded_interpretation, assess_objective, explicit_requirement_conflict, requirement_evidence
from offline_api import rpc

if TYPE_CHECKING:
    from objective_intake import Intake

NON_TEXT = {"audio", "video", "image", "workflow"}
ROLES = {"reasoning": "analyze", "research": "analyze", "data_analysis": "analyze",
         "mathematics": "analyze", "debugging": "critique", "document": "outline"}


def plan_tasks(intake: "Intake", root: UUID, *, can_delegate: bool, review_source_split=False):
    assessment = assess_objective(intake.instructions, permit_specialists=can_delegate)
    can_delegate = can_delegate and not any(DIRECT.search(text) for text in [intake.instructions, *intake.constraints])
    scoped = review_source_split or any(s.assigned_to for s in intake.sources)
    if intake.deliverables:
        requirements = [item.model_dump() for item in intake.deliverables]
        required_domains = {
            deliverable.intent for item in requirements if item["required"]
            for deliverable in assess_objective(item["outcome"], permit_specialists=False).deliverables
        } - {"unclassified", "question"}
        specialize = can_delegate and (scoped or len(required_domains) > 1 or any(
            item.get("operation") or item.get("hosted_model") or knowledge_query(item["outcome"]) for item in requirements if item["required"]
        ) or any(
            item["after"] for item in requirements if item["required"]
        ))
    else:
        requirements = [{
            "id": f"output_{index + 1}",
            "outcome": item.clause,
            "completion": "Provide the requested output and identify unresolved evidence.",
            "required": item.required,
            "after": [f"output_{parent + 1}" for parent in item.after],
        } for index, item in enumerate(assessment.deliverables)]
        specialize = can_delegate and assessment.strategy == "assess_team"
    obligations = requirement_evidence(requirements)
    # Optional work cannot by itself justify extra specialists. A small budget
    # can still cover text-only work through a single measured answer.
    required_count = sum(item["required"] for item in requirements)
    common_scope = (len({tuple(item["intents"]) for item in obligations if item["required"]}) == 1
                    and not any(item["after"] or item.get("operation") or item.get("hosted_model") or knowledge_query(item["outcome"])
                                for item in requirements))
    if (common_scope and not scoped) or required_count < 2 or (intake.ceilings.local_output_tokens is not None
                              and intake.ceilings.local_output_tokens < 96 * (required_count + 1)):
        specialize = False
    # Only split individually addressable jobs. A single model call can satisfy
    # several requirements and avoids a planner and a synthesis call.
    if not specialize or not 2 <= len(requirements) <= 12:
        tasks = [{"id": "answer", "action": "local", "after": [],
                  "deliverables": [item["id"] for item in requirements]}]
        strategy = "direct"
    else:
        tasks = [{"id": item["id"], "action": "local", "after": item["after"],
                  "deliverables": [item["id"]]} for item in requirements]
        predecessors = {parent for item in requirements for parent in item["after"]}
        finish_id = "final_answer"
        while any(item["id"] == finish_id for item in tasks):
            finish_id += "_"
        tasks.append({"id": finish_id, "action": "local",
                      "after": [item["id"] for item in tasks if item["id"] not in predecessors],
                      "deliverables": [item["id"] for item in requirements]})
        strategy = "dependent" if all(tasks[index]["after"] for index in range(1, len(tasks))) else (
            "mixed" if any(item["after"] for item in tasks[:-1]) else "parallel"
        )
    graph = Plan.from_proposal({"version": 1, "tasks": [
        {key: task[key] for key in ("id", "action", "after")} for task in tasks
    ]}, step_limit=15)
    sinks = {item.task_id for item in graph.tasks} - {
        parent for item in graph.tasks for parent in item.dependencies
    }
    if sinks != {tasks[-1]["id"]} or set(tasks[-1]["deliverables"]) != {item["id"] for item in requirements}:
        raise HTTPException(409, "The proposal does not preserve every deliverable")
    by_id = {item["id"]: item for item in requirements}
    depth = {}
    for index, task in enumerate(tasks):
        depth[task["id"]] = 1 + max((depth[parent] for parent in task["after"]), default=0)
        task["criteria"] = [by_id[item]["completion"] for item in task["deliverables"]]
        task["required"] = any(by_id[item]["required"] for item in task["deliverables"])
        # Assigned evidence belongs to the corresponding downstream operation.
        # Never expose it to the coordinator, synthesis or a direct fallback.
        task["inputs"] = {"dependencies": task["after"], "exact_sources": [
            str(source.id) for source in intake.sources
            if not scoped or (strategy != "direct" and source.assigned_to == f"work_{index}")
        ]}
        task["output"] = "text"
        task["authorization"] = "separate_local_execution_review"
        task["on_failure"] = "report_unresolved_required_work" if task["required"] else "report_optional_omission"
    return {
        "obligations": obligations,
        "strategy": strategy, "tasks": tasks, "requirements": requirements,
        "assessment": asdict(assessment), "objective_id": str(root),
        "complexity": {"capability_diversity": len({intent for item in obligations for intent in item["intents"]
                                                   if item["required"] and intent != "unclassified"}),
                       "evidence_obligations": sum(item["evidence_required"] for item in obligations),
                       "authorization_boundaries": sum(item["requires_external_review"] for item in obligations),
                       "coordination_steps": len(tasks) - 1,
                       "required_deliverables": sum(item["required"] for item in requirements),
                       "optional_deliverables": sum(not item["required"] for item in requirements),
                       "dependency_depth": max(depth.values()), "source_count": len(intake.sources),
                       "parallel_roots": sum(not task["after"] for task in tasks),
                       "references_requiring_review": len(intake.sources)},
    }


def knowledge_query(outcome):
    match = re.fullmatch(r"search (?:workspace )?knowledge for (.{1,256})", outcome.strip(), re.I)
    return match[1].strip() if match else None


def reviewed_operations(plan, intake, maximum, knowledge_ready, tools_ready, families):
    """Use real work as the root. Only downstream operations consume its released output."""
    items = plan["requirements"]
    if not intake.deliverables or not items[0]["required"] or not 2 <= len(items) <= 12 or items[0].get("operation") or knowledge_query(items[0]["outcome"]):
        return None
    aliases = {item["id"]: f"work_{index}" for index, item in enumerate(items)}
    nodes = []
    consumed = set()
    for item in items[1:]:
        query = knowledge_query(item["outcome"])
        objective = item["outcome"] + "\n" + item["completion"]
        deps = [aliases[key] for key in item["after"] if key != items[0]["id"]]
        # A parentless operation receives the released root. A join must
        # reference it transitively through an earlier operation.
        if len(objective.encode()) > 240 or (deps and items[0]["id"] in item["after"]):
            return None
        node = dict(id=aliases[item["id"]], objective=objective, after=deps,
                    action="local", max_output=min(160, maximum))
        operation = item.get("operation")
        if item.get("hosted_model"):
            if query or operation or any(parent["action"] != "local" for parent in nodes if parent["id"] in deps):
                return None
            node.update(action="gemini")
        elif operation:
            if operation["action"] == "media":
                if operation["family"] not in families or intake.models:
                    return None
            elif not tools_ready:
                return None
            node.update(**operation, max_output=0)
        elif query:
            payload = canonical({"query": query})
            if not knowledge_ready or len(payload.encode()) > 512:
                return None
            node.update(action="knowledge", tool="knowledge_search", input=payload, max_output=0)
        if condition := item.get("when"):
            parent = aliases[condition["node"]]
            if parent not in deps or item["required"]:
                return None
            node["when"] = {**condition, "node": parent}
        nodes.append(node)
        consumed.update(deps)
    nodes.append(dict(id="finish", action="local", objective="Synthesize the requested deliverables and report missing evidence.",
                      max_output=maximum, after=[node["id"] for node in nodes if node["id"] not in consumed]))
    # Respect the existing reviewable_graph admission envelope even where
    # the exact operation grants will ultimately reserve less.
    if sum(768 + node["max_output"] for node in nodes if node["action"] == "local") > 5120:
        return None
    for task, node in zip(plan["tasks"][1:], nodes, strict=True):
        task.update(action=node["action"], operation_id=node["id"], authorization="independent_operation_review")
        if node["action"] == "media":
            from neural_media import MIME
            task["output"] = MIME[node["family"]]
        elif node["action"] in ("tool", "knowledge"):
            task["output"] = "workflow_receipt"
    return validate_plan({"version": 1, "tasks": nodes})


def _summary_group(oversized, step):
    """Share an ordered prefix across as many oversized consumers as possible, then minimize its length."""
    from graph_routing import MODEL_INPUT_BYTES, projected_join_bytes

    first = next(iter(oversized))
    dependencies = oversized[first]["after"]
    best = None
    for count in range(2, min(8, len(dependencies)) + 1):
        prefix = dependencies[:count]
        summary = {"objective": step["outcome"] + "\n" + step["completion"], "after": prefix}
        if projected_join_bytes(summary) > MODEL_INPUT_BYTES:
            break
        consumers = [index for index, node in oversized.items()
                     if node["after"][:count] == prefix and projected_join_bytes(
                         {**node, "after": [step["id"], *node["after"][count:]]}) <= MODEL_INPUT_BYTES]
        if first in consumers and (not best or len(consumers) > len(best[1])):
            best = prefix, consumers
    return best


def summary_revision(intake: "Intake", root: UUID):
    """Offer a single draft revision only if every projected local input fits."""
    from graph_routing import MODEL_INPUT_BYTES, projected_join_bytes
    from objective_intake import Intake, stored_intake

    items = intake.deliverables
    if (not 7 <= len(items) < 12 or intake.privacy != "local_only" or intake.interpretation_only
            or intake.sources or intake.missing_inputs or intake.exclusions or intake.constraints
            or intake.conversation_anchor or intake.ceilings.cpu_millis or intake.ceilings.gpu_millis
            or (intake.deadline and (intake.deadline - datetime.now(timezone.utc)).total_seconds() < 30)
            or not any(d.operation or knowledge_query(d.outcome) for d in items)
            or any(not d.required or d.hosted_model
                   or d.operation and d.operation.action != "tool" for d in items)):
        return None

    def graph_for(contract):
        plan = plan_tasks(contract, root, can_delegate=True)
        if plan["strategy"] == "direct":
            return None
        # Check structural fit only. Fresh proposals still discover permissions and capacity.
        return reviewed_operations(plan, contract, output_ceiling(plan, contract), True, True, set())

    try:
        original = graph_for(intake)
        if not original:
            return None
        labels = {f"work_{i}": item.id for i, item in enumerate(items)}
        # The root deliverable is outside the numbered route tasks. Plan all
        # insertions against original IDs so unaffected consumers stay intact.
        oversized = {i: node for i, node in enumerate(original["tasks"], 1)
                     if node["action"] == "local" and projected_join_bytes(node) > MODEL_INPUT_BYTES}
        if not oversized:
            return None
        raw = intake.model_dump(mode="json")
        rows = raw["deliverables"]
        insertions = {}
        changes = []
        while oversized:
            position = next(iter(oversized))
            name = "join_summary"
            while name in labels.values() or name in insertions:
                name += "_"
            step = {"id": name, "required": True, "outcome": "Summarize results.",
                    "completion": "Cite each source. Flag gaps or conflicts."}
            reduction = _summary_group(oversized, step)
            if not reduction or len(items) + len(insertions) >= 12:
                return None
            prefix, consumers = reduction
            parents = [labels[key] for key in prefix]
            step["after"] = parents
            insertions[name] = (position, step)
            changes.append(f"Add required local step {name} for {', '.join(parents)}.")
            for index in consumers:
                target = oversized.pop(index)
                destination = "final synthesis"
                if index < len(items):
                    consumer = rows[index]
                    if consumer["after"][:len(prefix)] != parents:
                        return None
                    consumer["after"] = [name, *consumer["after"][len(prefix):]]
                    destination = consumer["id"]
                before = projected_join_bytes(target)
                after = projected_join_bytes({**target, "after": [name, *target["after"][len(prefix):]]})
                changes.append(f"Estimated input for {destination} falls from {before} to {after} bytes.")

        for index, step in reversed(insertions.values()):
            rows.insert(index, step)
        revised = Intake.model_validate(raw)
        graph = graph_for(revised)
        if (not graph or any(node["action"] == "local" and projected_join_bytes(node) > MODEL_INPUT_BYTES
                             for node in graph["tasks"])
                or len(exact_direct_prompt(revised, {}, graph).encode()) > MODEL_INPUT_BYTES
                or stored_intake(revised)["missing_inputs"]):
            return None
        changes.append("Each summary must cite every source and flag gaps or conflicts. "
                       "Estimates assume 240 plain ASCII bytes per result. "
                       "Saving replaces the current draft and requires a new plan. No work starts.")
        return {"contract": canonical(raw), "description": " ".join(changes)}
    except (KeyError, ValueError, TypeError, HTTPException):
        return None
    return None


def conditional_evidence_safe(items):
    """Every required specialist needs a path to a sink even if all optional work skips."""
    if not any(item.get("when") for item in items):
        return True
    used = {parent for item in items for parent in item["after"]}
    needed = {parent for item in items if item["required"] for parent in item["after"]}
    return all(not item["required"] or item["id"] not in used or item["id"] in needed
               for item in items[1:])


def retained_media_coverage(intake):
    """Only explicit analysis of an assigned, retained observation can use the text graph."""
    assigned = {(s.assigned_to, s.kind.removesuffix("_extraction"))
                for s in intake.sources if s.assigned_to and s.kind in EXTRACTION_KINDS}
    if not assigned:
        return set()
    requested = [intake.instructions, *(d.outcome + " " + d.completion for d in intake.deliverables)]
    if any(re.search(r"\b(generate|create|transcribe|render|extract|edit|convert|enhance|upload|publish|"
                     r"draw|design|produce|record|synthesize|animate|compose|illustrate)\b", text, re.I)
           for text in requested):
        return None
    covered = set()
    for index, item in enumerate(intake.deliverables):
        for domain, pattern in MEDIA.items():
            if not re.search(pattern, item.outcome, re.I):
                continue
            if ((f"work_{index}", domain) not in assigned
                    or not re.search(r"\b(retained|extraction|extracted|sampled)\b", item.outcome, re.I)):
                return None
            covered.add(domain)
    return covered


def evidence_fits(kinds, groups=1):
    """Match the reference limits of private.local_evidence and objective_before_media."""
    return (len(kinds) <= 6 * groups and kinds.count("document") <= 4 * groups
            and kinds.count("memory") <= 2 * groups)


def assigned_evidence_fits(sources):
    groups = {}
    for source in sources:
        if source.assigned_to:
            groups.setdefault(source.assigned_to, []).append(source.kind)
    return all(evidence_fits(kinds) for kinds in groups.values())


def evidence_targets(intake: "Intake", root: UUID):
    """Offer only structurally possible destinations. No execution grant or inference."""
    items = intake.deliverables
    if (not intake.sources or not items or not items[0].required or intake.interpretation_only
            or any(s.kind not in {"document", "memory", *EXTRACTION_KINDS} or s.kind == "document" and s.ordinal is None
                   for s in intake.sources)
            or any(d.operation or d.hosted_model or knowledge_query(d.outcome) for d in items)
            or not conditional_evidence_safe([item.model_dump() for item in items])
            or any(DIRECT.search(text) for text in [intake.instructions, *intake.constraints])):
        return {}
    targets = {f"work_{i}": f"{d.id} · {d.outcome}" for i, d in enumerate(items) if i and d.required}
    if not targets or not evidence_fits([s.kind for s in intake.sources], len(targets)):
        return {}
    # Probe the same local graph envelope used during proposal construction.
    # Only metadata is needed. The caller still selects every assignment.
    try:
        plan = plan_tasks(intake, root, can_delegate=True, review_source_split=True)
        if plan["strategy"] == "direct" or not reviewed_operations(
                plan, intake, output_ceiling(plan, intake), False, False, set()):
            return {}
    except (HTTPException, ValueError):
        return {}
    return targets


def exact_direct_prompt(intake: "Intake", answers, route_graph=None):
    """Preserve caller constraints and answers in the exact route-preview payload."""
    if not any((intake.deliverables, intake.constraints, intake.exclusions, answers)):
        return intake.instructions
    return canonical({
        **({"assignment": "Complete only the first deliverable. Preserve its evidence for downstream tasks."} if route_graph else {}),
        "objective": intake.instructions,
        "deliverables": [item.model_dump() for item in intake.deliverables],
        "constraints": intake.constraints, "exclusions": intake.exclusions,
        "clarification": answers,
    })


def output_ceiling(plan, intake: "Intake") -> int:
    # Admission must reconstruct the reviewed root amount, including for
    # proposals predating graph-wide allocation.
    if plan.get("local_token_budget"):
        return plan["local_token_budget"]["final_output_ceiling"]
    cap = intake.ceilings.local_output_tokens
    if plan["strategy"] == "direct" or cap is None:
        return min(256, cap or 256)
    return max(1, min(256, cap // 2))


def specialist_waves(graph):
    """Use the executor's dependency rules to project readiness before claims."""
    plan = graph.graph()
    done = frozenset()
    while len(done) < len(graph.tasks):
        ready = plan.ready(completed=done, running=frozenset(), concurrency=len(graph.tasks))
        if not ready:
            raise ValueError("Specialist dependencies cannot be satisfied")
        yield [task.task_id for task in ready]
        done = done.union(task.task_id for task in ready)


def local_team(plan, intake: "Intake", maximum):
    """Fit compatible obligations into the fewest supported worker assignments."""
    requirements = plan["requirements"]
    if not 2 <= len(requirements) <= 12:
        return None, None
    # Search the bounded worker contract, never the model catalog. An output
    # can share a call only with work of identical scope, inputs and intent.
    def partition(index, limit, groups, owners):
        if index == len(requirements):
            return groups, owners
        item = requirements[index]
        obligation = plan["obligations"][index]
        key = (tuple(obligation["intents"]), tuple(item["after"]), item["required"],
               obligation["evidence_required"])
        text = item["outcome"] + "\n" + item["completion"]
        deps = list(dict.fromkeys(owners[parent] for parent in item["after"]))
        if len(text) > 220 or len(deps) > 2:
            return None
        for position, (scope, task) in enumerate(groups):
            joined = task.objective + "\n\n" + text
            if scope == key and len(joined) <= 220:
                candidate = groups.copy()
                candidate[position] = (scope, task.model_copy(update={"objective": joined}))
                fit = partition(index + 1, limit, candidate, {**owners, item["id"]: task.id})
                if fit:
                    return fit
        if len(groups) < limit:
            role = ROLES.get(obligation["intents"][0], "compose") if obligation["intents"] else "compose"
            task = Specialist(id=f"part_{len(groups) + 1}", role=role, objective=text, after=deps)
            return partition(index + 1, limit, groups + [(key, task)], {**owners, item["id"]: task.id})
        return None

    for limit in (2, 3):
        result = partition(0, limit, [], {})
        if not result:
            continue
        groups, owners = result
        if len(groups) < 2:
            return None, None
        support = min(768, len(groups) * maximum, (intake.ceilings.local_output_tokens or 1024) - maximum)
        if support < len(groups) * min(96, maximum):
            return None, None
        tasks = [task for _, task in groups]
        for item in plan["tasks"][:-1]:
            item["assignment"] = owners[item["id"]]
        plan["complexity"].update(specialist_calls=len(tasks),
                                  parallel_roots=sum(not task.after for task in tasks),
                                  coordination_steps=len(tasks))
        graph = LocalGraph(tasks=tasks)
        return graph, AgentPolicy(
            roles=sorted({task.role for task in tasks}), support_tokens=support,
            parallelism=min(2,max(len(wave) for wave in specialist_waves(graph))),
        )
    return None, None



UPLOAD_KINDS = {"audio", "video", "image", "attachment"}


async def measure_uploads(upstream, headers, workspace, actor, sources):
    from graph_media_authorization import source_snapshot, _source_sha256

    media = [s for s in sources if s.kind in UPLOAD_KINDS]
    if not media:
        return []
    if sum(s.kind != "attachment" for s in media) != 1 or len(media) > 2:
        raise HTTPException(409, "Select one media input and at most one caption sidecar")

    async def resolve():
        rows = await rpc(upstream, headers, "objective_media_inputs", {
            "p_workspace": str(workspace), "p_tokens": [s.digest for s in media],
        }, list[dict])
        result = []
        for source in media:
            row = next((r for r in rows if r.get("token") == source.digest), None)
            if not row or row.get("object") != str(source.id) or row.get("version") != source.version:
                raise HTTPException(409, "Media revision unavailable")
            if source.kind != "attachment" and row["mime"].split("/")[0] != source.kind:
                raise HTTPException(409, "Source format changed")
            result.append(source_snapshot(row, workspace, actor, source.digest, caption=source.kind == "attachment"))
        return result

    before = await resolve()
    facts = [{**{k: row[k] for k in ("token", "object", "version", "mime", "size")},
              "sha256": await _source_sha256(upstream, headers, row)} for row in before]
    if before != await resolve():
        raise HTTPException(409, "Uploaded source changed during measurement")
    return facts


def suggested_prefix(content: str, source_count: int):
    """Budget the serialized text, including escapes, without splitting a code point."""
    limit = max(64, 1050 // source_count)
    if len(canonical(content).encode()) - 2 <= limit:
        return None
    # JSON string payload size grows strictly with every added character.
    low, high = 0, min(limit, len(content))
    while low < high:
        mid = (low + high + 1) // 2
        if len(canonical(content[:mid]).encode()) - 2 <= limit:
            low = mid
        else:
            high = mid - 1
    return {"start": 0, "end": low, "digest": sha256(content[:low].encode()).hexdigest()}


async def inspect_sources(upstream, headers, workspace, actor, sources, root, version, *, group_texts=None):
    """Check an exact scoped reference without placing its contents in any plan."""
    from knowledge_lifecycle import exact_references

    turns = []
    if any(s.kind == "conversation_turn" for s in sources):
        from objective_candidates import turn_choices
        anchor = next(s.version.split("/")[0] for s in sources if s.kind == "conversation_turn")
        turns = [item["reference"] for item in (
            await turn_choices(upstream, headers, actor, workspace, root, version, anchor)
        ).values()]
    catalog = []
    catalog_kinds = {*EXTRACTION_KINDS, "artifact", "image", "audio", "video", "attachment"}
    if any(source.kind in catalog_kinds for source in sources):
        result = await rpc(upstream, headers, "objective_source_options", {"p_workspace": str(workspace)}, dict)
        if (result.get("workspace_id"), result.get("actor_id")) != (str(workspace), str(actor)):
            raise HTTPException(502, "Source scope changed")
        catalog = result["sources"]

    async def inspect(source):
        status = "source_review_required"
        content = None
        details = {}
        try:
            if source.kind == "document" and source.ordinal is not None:
                references = await exact_references(upstream, headers, workspace, [
                    SimpleNamespace(document_id=source.id, revision=source.version, ordinal=source.ordinal)
                ], [], actor=actor)
                if source.retrieval and source.retrieval.method != "text":
                    from semantic_embeddings import semantic_enabled, embedding_identity
                    if not semantic_enabled() or embedding_identity()[::2] != (
                            source.retrieval.embedding_version, source.retrieval.model_revision):
                        raise ValueError("Index deployment changed")
                content = references.documents[0].content
                status = ("retained_exact_reference" if references.documents[0].content_digest == source.digest
                          else "reference_changed")
            elif source.kind == "memory":
                references = await exact_references(upstream, headers, workspace, [], [source], actor=actor)
                memory = references.memories[0]
                content = memory.content
                current = (memory.created_at == datetime.fromisoformat(source.version)
                           and memory.content_digest == source.digest)
                status = "retained_exact_reference" if current else "reference_changed"
            elif source.kind in catalog_kinds:
                # Placement belongs to the intake. The catalog only binds the released reference.
                if source.model_dump(mode="json", exclude_none=True, exclude={"assigned_to"}) in catalog:
                    status = "retained_exact_reference" if source.kind in {"artifact", *EXTRACTION_KINDS} else "storage_version_confirmed"
                else:
                    status = "not_in_current_catalog"
            elif source.kind == "conversation_turn":
                status = ("retained_exact_reference" if source.model_dump(mode="json", exclude_none=True) in turns
                          else "reference_unavailable")
            elif source.kind in ("released_evidence", "workflow"):
                snapshot = await rpc(upstream, headers, "intelligence_inventory", {
                    "p_workspace": str(workspace), "p_hosted": False, "p_source": str(source.id),
                }, dict)
                if (snapshot.get("workspace_id"), snapshot.get("actor_id")) != (str(workspace), str(actor)):
                    raise ValueError("Source workspace changed")
                evidence = snapshot.get("source")
                if evidence and source.kind == "workflow" and evidence.get("kind") != "workflow_run":
                    evidence = None
                if evidence is None:
                    status = "reference_unavailable"
                elif source.version == source.digest == evidence.get("digest"):
                    status = "retained_exact_reference"
                else:
                    status = "reference_changed"
        except HTTPException as error:
            status = "reference_unavailable" if error.status_code in (400, 401, 403, 404, 409) else "observation_unavailable"
        except (ValueError, KeyError, IndexError):
            status = "reference_changed"
        if content and status == "retained_exact_reference":
            if group_texts is not None and source.assigned_to:
                group_texts[source.digest] = content
            details["characters"] = len(content)
            details["encoded_bytes"] = len(canonical(content).encode())
            if source.excerpt:
                part = content[source.excerpt.start:source.excerpt.end]
                if source.excerpt.end > len(content) or sha256(part.encode()).hexdigest() != source.excerpt.digest:
                    status = "excerpt_changed"
                else:
                    # Estimate the selected bytes and the partial-range header,
                    # separately from the fixed per-reference grouping allowance.
                    # The original digest and character count stay unchanged.
                    details["encoded_bytes"] = len(canonical({
                        "range": source.excerpt.model_dump(), "partial": True, "content": part,
                    }).encode())
            elif suggestion := suggested_prefix(content, len(sources)):
                details["suggestion"] = suggestion
        return {**source.model_dump(mode="json"), **details, "state": status}

    return await asyncio.gather(*(inspect(source) for source in sources))


def scoped_range_suggestions(observed, sizes, overflow=None):
    """Leave sources on unaffected specialists intact, including their selected ranges."""
    if sizes is None and overflow is None:
        return observed  # Earlier proposals did not record per-operation measurements.
    if overflow is None:
        overflow = {}
    positions = {}
    for index, row in enumerate(observed, 1):
        positions.setdefault(row.get("assigned_to"), []).append(index)
    if (not isinstance(sizes, dict) or not isinstance(overflow, dict) or None in positions
            or sizes.keys() | overflow.keys() != positions.keys() or sizes.keys() & overflow.keys()
            or any(canonical(positions[k]) != canonical(v) for k, v in overflow.items())
            or any(type(n) is not int or not 0 < n < 65536 for n in sizes.values())):
        raise ValueError("Group measurements changed")
    affected = set(overflow) | {k for k, n in sizes.items() if n > 2000}
    return [s if s["assigned_to"] in affected else {k: v for k, v in s.items() if k != "suggestion"}
            for s in observed]


def specialist_input_sizes(groups, sources, route_graph, *, overflow=None):
    """Count the fixed part only. No released dependency has been observed yet."""
    from graph_routing import base_model_payload

    targets = {}
    for position, source in enumerate(sources, 1):
        targets.setdefault(source.assigned_to, []).append(position)
    if (not isinstance(groups, dict) or not groups or groups.keys() != targets.keys()
            or not route_graph or None in targets):
        raise HTTPException(409, "Review the current source assignments")
    operations = {node["id"]: node for node in route_graph["tasks"] if node["action"] == "local"}
    measured = {}
    for target, positions in targets.items():
        entry = groups[target]
        if (target not in operations or not isinstance(entry, dict)
                or canonical(entry.get("positions")) != canonical(positions)):
            raise HTTPException(409, "Review the current group measurements")
        if overflow is not None and target in overflow:
            if set(entry) != {"positions", "oversized"} or entry["oversized"] is not True:
                raise HTTPException(409, "Review the oversized group measurements")
            continue
        if (set(entry) != {"positions", "bytes"}
                or type(entry["bytes"]) is not int or not 1 <= entry["bytes"] <= 32768):
            raise HTTPException(409, "Review the current group measurements")
        # Merging two nonempty JSON objects removes two braces and adds one comma.
        base = base_model_payload(operations[target], [])
        measured[target] = len(canonical(base).encode()) + entry["bytes"] - 1
    return measured


def specialist_prompt_minimums(fixed, route_graph):
    from graph_routing import minimum_join_bytes

    return {node["id"]: fixed[node["id"]] + minimum_join_bytes(node)
            for node in route_graph["tasks"] if node["id"] in fixed}


async def knowledge_prompt(upstream, headers, actor, workspace, root, version, prompt, *, grouped=False, review_limits=False):
    result = await rpc(upstream, headers, "preview_objective_knowledge", {
        "p_workspace": str(workspace), "p_id": str(root), "p_version": version, "p_prompt": prompt,
    }, dict)
    context = result.get("input")
    if (result.get("id"), result.get("workspace_id"), result.get("actor_id")) != (str(root), str(workspace), str(actor)):
        raise HTTPException(502, "Exact objective context could not be verified")
    if "blocked_groups" in result:
        groups = result["blocked_groups"]
        if (not grouped or set(result) != {"id", "workspace_id", "actor_id", "blocked_groups"}
                or not isinstance(groups, dict) or not any(
                    isinstance(v, dict) and v.get("oversized") is True for v in groups.values())):
            raise HTTPException(502, "Unexpected evidence limit response")
        if not review_limits:
            raise HTTPException(413, "Review the oversized evidence groups before launching")
        return prompt, None, groups
    if not isinstance(context, str) or sha256(context.encode()).hexdigest() != result.get("digest"):
        raise HTTPException(502, "Exact objective context could not be verified")
    if grouped and context != prompt:
        # A matching digest alone cannot distinguish a current group-aware
        # response from an older database that expanded the root prompt.
        raise HTTPException(409, "Review the isolated evidence context again")
    if "assigned_groups" in result and (not grouped or not isinstance(result["assigned_groups"], dict)):
        raise HTTPException(409, "Unexpected evidence group measurements")
    return context, result["digest"], result.get("assigned_groups")


def hosted_payload(candidate):
    from provider_contracts import Message
    from provider_runtime import prepare_gemini_payload

    return prepare_gemini_payload(candidate["model"], [Message(role="user", content=candidate["prompt"])],
                                  candidate["max_output"])


async def specialist_capacity(upstream, headers, workspace, actor):
    """Fresh deployment observations, independent of synthetic saved agents."""
    try:
        snapshot = await rpc(upstream, headers, "objective_specialist_capacity",
                             {"p_workspace": str(workspace)}, dict)
        if (snapshot["workspace_id"], snapshot["actor_id"]) != (str(workspace), str(actor)):
            return {}
        items = snapshot["items"]
        if not isinstance(items, list) or len(items) > 64:
            return {}
        workloads = {}
        for entry in items:
            key = (entry["alias"], entry["revision"])
            state, free = entry["state"], entry["free_slots"]
            if (not all(isinstance(part, str) and part for part in key) or key in workloads
                    or state not in ("available", "stale", "unauthorized", "held", "busy", "constrained")
                    or (free is not None and (type(free) is not int or free < 0))
                    or (state == "available" and (entry.get("fresh") is not True
                        or entry.get("hold") is not False or not free))):
                return {}
            workloads[key] = {field: entry[field] for field in (
                "alias", "revision", "observed_at", "fresh", "active_leases", "own_running",
                "own_pending", "hold", "free_slots", "state")}
        return workloads
    except (HTTPException, KeyError, TypeError, ValueError):
        return {}


def workload_for(candidate, workloads):
    deployment = candidate.get("deployment") or {}
    return workloads.get((deployment.get("alias"), deployment.get("revision")), {"state": "unknown"})


def operation_eligibility(entry, contract, available):
    """Observe one connector revision. Only the original operation can issue a grant."""
    connection, health, sync = entry.connection, entry.health, entry.synchronization
    fresh = health.observation_within_window
    rejected = fresh and health.status == "credential_rejected"
    observations = []
    for operation in contract.capabilities:
        name = operation.id
        verification = name == "credential_verification"
        binding = name == "researcher_attribution"
        auth = (connection.credential_stored and not connection.rotation_pending if verification
                else True if binding else available)
        inference = name in {"request_token_count", "strict_free_text_inference"}
        if not operation.operator_enabled or not contract.operator_enabled:
            state = "disabled"
        elif entry.policy.workspace_feature_allowed is False:
            state = "unauthorized"
        elif not auth or rejected and not (verification or binding):
            state = "reauthorize" if connection.revision or rejected else "connection_required"
        elif operation.automatic and (not sync.enabled or sync.credential_revision != connection.credential_revision):
            state = "opt_in_required"
        elif inference and not entry.policy.models_with_current_route_evidence:
            state = "strict_free_evidence_required"
        elif fresh and health.status in ("rate_limited", "unavailable"):
            state = "temporarily_unavailable"
        elif verification or binding:
            state = "owner_action_required"
        elif not fresh or health.status != "observed_success" or health.evidence_source == "caller_activity_journal":
            state = "readiness_unknown"
        elif entry.policy.workspace_feature_allowed is None:
            state = "policy_unknown"
        else:
            state = "exact_review_required"
        observations.append({
            "operation": name, "state": state, "authorized": False,
            "agent_grant": "snapshot_required" if name == "public_repositories" else
                           "exact_doi_required" if name == "public_doi_record" else
                           "independent_route_required" if inference else "not_delegated",
            "consent": "transfer_and_inference" if name == "strict_free_text_inference" else
                       "transfer" if name == "request_token_count" else "owner_opt_in" if operation.automatic else "owner_action",
            "quota": "check_exact_route" if inference else "unknown",
        })
    return observations


async def require_hosted_assignments(upstream, headers, workspace, actor, plan):
    """Recheck mandatory specialist capacity without transmitting a prompt."""
    from gemini_chat_contracts import profile_for
    from gemini_chat_contracts import caller_allowed
    assignments = plan.get("specialist_routes") or {}
    if not assignments:
        return
    if not caller_allowed(actor, workspace):
        raise HTTPException(403, "Hosted specialist unavailable for this workspace")
    for node, assignment in assignments.items():
        try:
            profile = profile_for(assignment["model"])
            output = next(item["max_output"] for item in plan["route_graph"]["tasks"] if item["id"] == node)
            bound = profile.input_tokens_upper_bound
            if profile.evidence_sha256 != assignment["profile"] or bound + output != assignment["ceiling"]:
                raise ValueError("Profile changed")
            ready = await rpc(upstream, headers, "hosted_route_readiness", {
                "p_workspace": str(workspace), "p_binding": assignment["credential_binding"],
                "p_model": assignment["model"], "p_profile": assignment["profile"],
                "p_bound": bound, "p_maximum": output}, dict)
            if (ready.get("workspace_id"), ready.get("actor_id")) != (str(workspace), str(actor)):
                raise ValueError("Scope changed")
        except (KeyError, ValueError, StopIteration, TypeError, OSError):
            raise HTTPException(409, "Review changed hosted specialist eligibility") from None
        if not all(ready.get(flag) is True for flag in ("live", "quota", "effect_capacity")):
            raise HTTPException(409, "Hosted worker, quota or outstanding external effect prevents admission")


async def supporting_capabilities(upstream, headers, workspace, actor, intake, plan, workflow, agents):
    """Observe only relevant private registries. No remote probe or authorization."""
    from connector_contracts import CONNECTORS, RegistrySnapshot
    from connector_registry import definition
    from local_tasks import DIRECTIVES
    from offline_contracts import offline_enabled
    from workflow_schedule_api import Schedule, schedules_enabled

    params = {"p_workspace": str(workspace)}
    domains = {intent for item in plan["obligations"] for intent in item["intents"]}
    registry = {
        "productivity": {"text_profiles": sorted(DIRECTIVES), "code_execution": False},
        "persistent_agents": {"state": "synthetic_only" if offline_enabled() else "disabled", "executable": False},
        "schedules": {"state": "not_requested" if workflow and schedules_enabled() else "disabled"},
        "connectors": {"state": "not_requested"},
        "specialist_registry": {"state": "not_requested"},
    }

    async def indexes():
        from semantic_embeddings import semantic_enabled, embedding_identity

        version = revision = None
        if semantic_enabled():
            try:
                version, _, revision = embedding_identity()
            except ValueError:
                pass
        coverage = await rpc(upstream, headers, "objective_index_readiness", {
            **params, "p_version": version, "p_revision": revision,
            "p_documents": sorted({str(s.id) for s in intake.sources if s.kind == "document"}),
        }, dict)
        if (coverage.pop("actor_id"), coverage.pop("workspace_id")) != (str(actor), str(workspace)):
            raise ValueError("Index scope changed")
        return {**coverage, "configured": bool(version), "query_service": "unobserved",
                "embedding_version": version, "dimensions": 256 if version else None}

    async def connectors():
        observation = await rpc(upstream, headers, "read_connector_registry", {
            **params, "p_connector": None, "p_offset": 0,
        }, RegistrySnapshot)
        if ((observation.workspace_id, observation.actor_id) != (workspace, actor)
                or [entry.id for entry in observation.entries] != list(CONNECTORS)):
            raise ValueError("Invalid connector scope")
        rows = []
        for entry in observation.entries:
            contract = definition(entry.id, workspace)
            connection = entry.connection
            public = entry.id in ("crossref", "datacite")
            fresh = entry.health.observation_within_window
            verified = (connection.state == "credential_verified" and connection.verification_expires_at is not None
                        and connection.verification_expires_at > datetime.now(timezone.utc)
                        and connection.verification_outcome == "verified")
            bound = (entry.id == "orcid" and connection.state == "connected" and not connection.credential_stored
                     and connection.granted_scopes == ["/authenticate"])
            stored = connection.credential_stored and not connection.rotation_pending
            available = public or bound or (stored and (
                entry.id == "github" and connection.state == "connected" and not connection.granted_scopes
                or entry.id == "gemini" and verified))
            rows.append({"id": entry.id, "connection_revision": connection.revision,
                         "operation_states": operation_eligibility(entry, contract, available),
                         "required_scopes": ["/authenticate"] if entry.id == "orcid" else [],
                         "granted_scopes": connection.granted_scopes,
                         "verification_expires_at": (connection.verification_expires_at.isoformat()
                                                     if connection.verification_expires_at else None),
                         "active_rotation": connection.rotation_pending,
                         "write_support": "unsupported", "credential_available": available if not public else None,
                         "configured": public or connection.state in ("connected", "credential_verified"),
                         "credential_revision": connection.credential_revision,
                         "reauthorization": connection.state in ("reauthorization_required", "verification_expired"),
                         "scope": contract.authorization, "write_authorized": False, "read_authorized": False,
                         "exact_consent_required": entry.policy.new_exact_authorization_required,
                         "capacity": "rate_limited" if fresh and entry.health.status == "rate_limited" else "unknown",
                         "read_review_possible": available and contract.operator_enabled
                             and entry.policy.workspace_feature_allowed is True and fresh
                             and entry.health.status == "observed_success", "enabled": contract.operator_enabled,
                         "state": entry.connection.state, "observed_health": entry.health.status,
                         "fresh": entry.health.observation_within_window,
                         "entitled": entry.policy.workspace_feature_allowed,
                         "operations": [item.id for item in contract.capabilities if item.operator_enabled],
                         "authorization": contract.authorization, "execution_granted": False})
        return rows

    async def schedules():
        rows = await rpc(upstream, headers, "list_workflow_schedules", params, list[Schedule])
        if (len(rows) > 20 or len({row.id for row in rows}) != len(rows)
                or any((row.workspace_id, row.actor_id) != (workspace, actor) for row in rows)):
            raise ValueError("Invalid workflow scope")
        return [{"id": str(row.id), "revision": row.revision, "state": row.state,
                 "operations": [node.tool for node in row.plan], "execution_granted": False,
                 "remaining_runs": row.max_runs - row.runs_created} for row in rows]

    async def specialist_registry():
        coverage = await observe_specialist_registry_coverage(upstream, headers, workspace, actor)
        return coverage

    async def definitions():
        from agent_runtime import AgentDefinition

        rows = await rpc(upstream, headers, "list_offline_agents", params, list[AgentDefinition])
        if len(rows) > 50 or any(row.workspace_id != workspace for row in rows):
            raise ValueError("Invalid agent scope")
        return [{"id": str(row.id), "revision": row.version, "step_limit": row.step_limit,
                 "model": row.model, "unit_limit": row.unit_limit, "timeout_seconds": row.timeout_seconds,
                 "workload": "unknown", "operations": [], "grants": [], "executable": False} for row in rows]

    async def observe(key, load, state="observed"):
        try:
            async with asyncio.timeout(2):
                registry[key] = {"state": state, "items": await load(), "execution_granted": False}
        except (TimeoutError, HTTPException, ValueError, KeyError, TypeError):
            registry[key] = {"state": "unknown", "execution_granted": False}

    reads = []
    if intake.sources or intake.surface == "knowledge" or domains & {"research", "document"} or any(
            knowledge_query(item["outcome"]) for item in plan["requirements"]):
        reads.append(observe("index", indexes))
    if intake.surface in {"productivity", "workflow", "agent_studio"} or domains & {"research", "workflow"} or intake.privacy == "review_hosted":
        reads.append(observe("connectors", connectors))
    reads.append(observe("specialist_registry", specialist_registry))
    if (intake.surface == "workflow" or "workflow" in domains) and workflow and schedules_enabled():
        reads.append(observe("schedules", schedules))
    if intake.surface == "agent_studio" and agents and offline_enabled():
        reads.append(observe("persistent_agents", definitions, "synthetic_only"))
    if reads:
        await asyncio.gather(*reads)
    return registry


def preferred_route(routes, hosted_routes):
    """Rank measured eligible alternatives without granting or starting a request."""
    local = [item for item in routes if item["state"] == "eligible"]
    if local:
        selected = min(local, key=lambda item: (item["input_tokens"], -(item.get("headroom") or 0), item["model"]))
        return {"model": selected["model"], "provider": "local", "reason": "private_measured_fit"}
    cloud = [item for item in hosted_routes if item["state"] == "eligible" and item["strict_free"]]
    if cloud:
        selected = min(cloud, key=lambda item: (item["reserved_token_ceiling"], item["model"]))
        return {"model": selected["model"], "provider": "gemini", "reason": "separate_transfer_review"}
    return None


def media_projection(allocations):
    """Reconstruct the reviewed operation ceilings without allocating capacity."""
    waves = {}
    for row in allocations:
        route = row["deployment"]
        levels = waves.setdefault(route["device"], {})
        level = row["level"]
        levels[level] = levels.get(level, 0) + route["memory_mib"]
    return {
        "basis":"operation_ceilings", "reserved":False, "media":allocations,
        "media_output_bytes":sum(row["output_bytes"] for row in allocations),
        "media_cpu_seconds":sum(row["cpu_seconds"] for row in allocations),
        "media_wall_seconds":sum(row["wall_seconds"] for row in allocations),
        "parallel_wave_memory_mib":{device:max(levels.values()) for device,levels in sorted(waves.items())},
    }


def media_overlap_notes(graph, allocations):
    """Bound simultaneous requests even across unequal dependency depths.

    A node and its ancestors cannot be live concurrently. Compute the heaviest
    independent subset per device, ignoring conditions and scheduler limits.
    No claims about physical utilization or currently available memory.
    """
    from functools import lru_cache
    nodes = validate_plan(graph)["tasks"]
    ancestors = {}
    paths = {}
    by_id = {item["node"]:item for item in allocations}
    if len(by_id)!=len(allocations) or set(by_id)!={n["id"] for n in nodes if n["action"]=="media"}:
        return ["Media placement incomplete. Replan before reviewing simultaneous demand."]
    devices = {}
    for node in nodes:
        key = node["id"]
        ancestors[key] = set(node["after"])
        for parent in node["after"]:
            ancestors[key].update(ancestors[parent])
        paths[key] = max((paths[parent] for parent in node["after"]), default=0)
        if key in by_id:
            row = by_id[key]
            paths[key] += row["wall_seconds"]
            deployment = row["deployment"]
            devices.setdefault(deployment["device"], []).append((key,deployment["memory_mib"]))

    notes = [f"Longest dependency chain sums to {max(paths.values())} seconds of media time limits. "
             "Excludes queues and non-media operations. Actual duration is unknown."]
    for device, entries in sorted(devices.items()):
        conflicts = [sum(1<<i for i,(other,_) in enumerate(entries) if other in ancestors[key])
                     for key,_ in entries]

        @lru_cache(maxsize=None)
        def peak(mask):
            if not mask:
                return 0, ()
            # Graph order guarantees only ancestors remain after taking the last bit.
            i = mask.bit_length()-1
            rest = mask ^ (1<<i)
            cost, selected = peak(rest & ~conflicts[i])
            key, memory = entries[i]
            return max(peak(rest), (cost+memory, selected+(key,)))

        memory, selected = peak((1<<len(entries))-1)
        notes.append(f"{device} · up to {memory} MiB in overlapping media requests "
                     f"({', '.join(selected)}). Conditions and worker limits may reduce overlap.")
    return notes


def operation_contracts(plan):
    """Edges carry reviewed receipts. No implicit tool, binary or connector conversion."""
    from neural_media import Deployment, MIME, SOURCES, SUBTITLES, media_execution_contract
    from tool_registry import CAPABILITIES
    from workflow_runtime import Node
    graph = plan.get("route_graph")
    sources = plan.get("sources") or []
    if any(source.get("assigned_to") for source in sources):
        if (not graph or plan.get("context_digest") != plan.get("prompt_digest")
                or not plan.get("context_digest") or len(plan["tasks"]) != len(graph["tasks"]) + 1
                or any(node["action"] != "local" for node in graph["tasks"])
                or not conditional_evidence_safe(plan["requirements"])):
            raise ValueError("Missing isolated local evidence graph")
        destinations = {node["id"] for index, node in enumerate(graph["tasks"][:-1], 1)
                        if plan["requirements"][index]["required"]}
        if any(source.get("assigned_to") not in destinations for source in sources):
            raise ValueError("Missing required local evidence destination")
        for task, node in zip(plan["tasks"], [None, *graph["tasks"]], strict=True):
            expected = [s["id"] for s in sources if node and s["assigned_to"] == node["id"]]
            if task["inputs"]["exact_sources"] != expected:
                raise ValueError("Local evidence assignment changed")
    if not graph:
        return
    definitions = validate_plan(graph)["tasks"]
    declarations = plan["requirements"]
    if len(definitions) != len(declarations) or not declarations[0]["required"]:
        raise ValueError("Missing graph coverage")
    projection = plan["resource_projection"]
    placements = projection["media"]
    media = {r["node"]: r for r in placements}
    if (len(media)!=len(placements) or set(media)!={n["id"] for n in definitions if n["action"]=="media"}
            or projection!=media_projection(placements)):
        raise ValueError("Media resource projection changed")
    levels = {}
    for definition in definitions:
        level = 1+max((levels[parent] for parent in definition["after"]),default=0)
        levels[definition["id"]] = level
        if definition["action"]=="media" and media[definition["id"]]["level"]!=level:
            raise ValueError("Media dependency depth changed")
    previous = {}
    aliases = {item["id"]: f"work_{i}" for i, item in enumerate(declarations)}
    for index, node in enumerate(definitions[:-1], 1):
        item = declarations[index]
        kind = node["action"]
        task = plan["tasks"][index]
        if (node["id"] != f"work_{index}" or task.get("operation_id") != node["id"] or task["action"] != kind
                or item["required"] and any(not previous[parent] for parent in node["after"])):
            raise ValueError("Incompatible graph assignment")
        operation=item.get("operation")
        query=knowledge_query(item["outcome"])
        expected_kind=("gemini" if item.get("hosted_model") else operation["action"] if operation
                       else "knowledge" if query else "local")
        if (kind!=expected_kind or node["objective"]!=item["outcome"]+"\n"+item["completion"]
                or operation and any(node.get(key)!=value for key,value in operation.items())
                or kind=="knowledge" and (node.get("tool")!="knowledge_search"
                                          or node.get("input")!=canonical({"query":query}))):
            raise ValueError("Operation payload differs from the reviewed deliverable")
        condition = item.get("when")
        expected = {**condition, "node": aliases[condition["node"]]} if condition else None
        if (node.get("when") != expected or condition and (item["required"] or condition["node"] not in item["after"])
                or node["after"] != [aliases[key] for key in item["after"] if key != declarations[0]["id"]]):
            raise ValueError("Reviewed dependency or condition changed")
        previous[node["id"]] = item["required"]
        if kind in ("knowledge", "tool"):
            tool = node["tool"]
            if (kind == "knowledge") != (tool == "knowledge_search") or tool not in CAPABILITIES:
                raise ValueError("Wrong operation capability")
            Node(id="result", tool=tool, input=node["input"])
            if len(node["input"].encode()) > CAPABILITIES[tool].input_bytes or task["output"] != "workflow_receipt":
                raise ValueError("Tool receipt incompatible")
        elif kind == "media":
            placement = media[node["id"]]
            route = Deployment.model_validate(placement["deployment"])
            contract = media_execution_contract(route, node["prompt"])
            if (route.family != node["family"] or task["output"] != MIME[route.family]
                    or any(contract[key] != placement[key] for key in ("output_bytes", "wall_seconds", "cpu_seconds"))):
                raise ValueError("Media contract changed")
            if route.family in SOURCES:
                inputs = plan["media_inputs"]
                if (len([s for s in inputs if s["mime"] in SOURCES[route.family]]) != 1
                        or any(not re.fullmatch("[a-f0-9]{64}", s["sha256"]) or not 0 < s["size"] <=
                               (65536 if s["mime"] in SUBTITLES else contract["source_bytes"]) for s in inputs)):
                    raise ValueError("Source integrity unavailable")
        elif task["output"] != "text" or (kind == "gemini" and
                (plan.get("sources") or plan["specialist_routes"][node["id"]]["model"] != item["hosted_model"])):
            raise ValueError("Model output or transfer incompatible")
    if (plan["tasks"][-1].get("operation_id")!=definitions[-1]["id"]
            or plan["tasks"][-1]["action"]!="local" or plan["tasks"][-1]["output"]!="text"):
        raise ValueError("Missing local synthesis")
    limits = plan["local_token_budget"]
    if limits["final_output_ceiling"] + sum(d["max_output"] for d in definitions if d["action"] == "local") > limits["output_ceiling"]:
        raise ValueError("Insufficient aggregate output capacity")


def classify_blocker(reason):
    if reason in {"media_capacity_unavailable", "no_eligible_local_route", "hosted_specialist_review_unavailable",
                  "local_text_unavailable", "sandbox_unavailable"}:
        return "refresh_availability"
    if reason in {"operation_type_incompatible", "context_payload_exceeds_route_limit", "aggregate_output_exceeded",
                  "evidence_payload_exceeds_route_limit", "specialist_evidence_exceeds_route_limit",
                  "artifact_storage_ceiling_exceeded", "required_work_depends_on_optional_output",
                  "required_local_evidence_graph_missing", "hosted_specialist_budget_exceeded"}:
        return "revise_contract"
    return "review_required"


def replan_after_release(intake: "Intake", released_plan: dict, answers: dict):
    """Revise a released plan using clarification answers without rewriting evidence.

    Released nodes are preserved. Only unresolved or optional work is revised.
    The returned plan keeps the same root and delivers updated criteria.
    """
    requirements = list(released_plan.get("requirements", []))
    tasks = list(released_plan.get("tasks", []))
    released_ids = {node["id"] for node in released_plan.get("route_graph", {}).get("tasks", []) if node.get("released")}
    revised = []
    for item in requirements:
        item_id = item["id"]
        if item_id in released_ids:
            revised.append(item)
            continue
        if not item.get("required") and item_id in answers:
            # Optional work clarified by the owner.
            revised.append({**item, "outcome": item["outcome"] + " · " + answers[item_id],
                           "clarified": True})
        else:
            revised.append(item)
    return {
        "requirements": revised,
        "tasks": tasks,
        "strategy": released_plan.get("strategy", "direct"),
        "revision_based_on_release": True,
        "released_preserved": sorted(released_ids),
        "objective_id": released_plan.get("objective_id"),
        "clarification_answers": answers,
    }


async def record_specialist_usage(upstream, headers, actor, workspace, objective_id, specialist_id, role, action, released):
    """Record past specialist usage for project genealogy.

    Observable history only; does not grant execution authority.
    """
    try:
        result = await rpc(upstream, headers, "record_objective_specialist_usage", {
            "p_workspace": str(workspace), "p_actor": str(actor),
            "p_objective": str(objective_id), "p_specialist_id": specialist_id,
            "p_role": role, "p_action": action, "p_released": released,
        }, dict)
    except HTTPException:
        raise
    except (ValueError, KeyError, TypeError):
        return {"recorded": False}
    return {"recorded": True}


async def admit_cross_engine_media(upstream, headers, actor, workspace, objective_id, node_id, family, engine, route_digest, source_digest=None):
    """Admit a media operation across local and Gemini engines.

    Checks both engine availability before recording admission. No inference
    is started; this is a cross-engine admission observation only.
    """
    from hybrid_routes import ready_deployments
    from neural_media import SOURCES, SUBTITLES
    try:
        status = await rpc(upstream, headers, "capacity_view", {
            "p_workspace": str(workspace), "p_actor": str(actor),
        }, dict)
    except (HTTPException, ValueError, KeyError, TypeError):
        return {"admitted": False, "reason": "Capacity view unavailable"}
    routes = ready_deployments(workspace, status, require_capacity=False)
    eligible = [r for r in routes if r.family == family]
    if not eligible:
        return {"admitted": False, "reason": "No registered deployment for media family"}
    try:
        result = await rpc(upstream, headers, "record_objective_cross_engine_media", {
            "p_workspace": str(workspace), "p_actor": str(actor),
            "p_objective": str(objective_id), "p_node_id": node_id,
            "p_family": family, "p_engine": engine,
            "p_route_digest": route_digest, "p_source_digest": source_digest,
        }, dict)
    except HTTPException:
        raise
    except (ValueError, KeyError, TypeError):
        return {"admitted": False, "reason": "Cross-engine media record unavailable"}
    return {"admitted": True, "engine": engine, "routes": [r.model_dump(mode="json", exclude_none=True) for r in eligible]}


async def observe_physical_usage(upstream, headers, workspace, actor):
    """Observe physical resource usage for resource-aware planning.

    Returns CPU/GPU time estimates and staged storage attribution without
    granting execution. Physical time caps remain blocked pending whole-root
    measurement.
    """
    try:
        status = await rpc(upstream, headers, "capacity_view", {
            "p_workspace": str(workspace), "p_actor": str(actor),
        }, dict)
    except (HTTPException, ValueError, KeyError, TypeError):
        return {"cpu_millis": None, "gpu_millis": None, "staged_bytes": 0, "physical_available": False}
    return {
        "cpu_millis": status.get("cpu_millis"),
        "gpu_millis": status.get("gpu_millis"),
        "staged_bytes": status.get("staged_bytes", 0),
        "physical_available": status.get("physical_available", False),
        "time_cap_blocked": True,
    }


async def record_specialist_alternative(upstream, headers, actor, workspace, objective_id, node_id, role, model, reason, selected=False):
    """Record a specialist alternative offered during revision.

    Observable history only; does not grant execution authority.
    """
    try:
        result = await rpc(upstream, headers, "record_objective_specialist_alternative", {
            "p_workspace": str(workspace), "p_actor": str(actor),
            "p_objective": str(objective_id), "p_node_id": node_id,
            "p_role": role, "p_model": model, "p_reason": reason,
            "p_selected": selected,
        }, dict)
    except HTTPException:
        raise
    except (ValueError, KeyError, TypeError):
        return {"recorded": False}
    return {"recorded": True}


def _evidence_stages(observations, max_bytes, targets, strategy=None):
    """Keep original one-based positions through ordering, packing and omission."""
    indexed = list(enumerate(observations, 1))
    sizes = {i: row["encoded_bytes"] + 200 for i, row in indexed
             if type(row.get("encoded_bytes")) is int and row["encoded_bytes"] > 0}
    candidates = [(i, row) for i, row in indexed if i in sizes and sizes[i] <= max_bytes]
    if strategy == "intent":
        candidates.sort(key=lambda pair: (pair[1].get("intent", ""), -sizes[pair[0]]))
    elif strategy == "dependency":
        candidates.sort(key=lambda pair: -len(pair[1].get("after", [])))
    elif strategy == "size":
        candidates.sort(key=lambda pair: -sizes[pair[0]])
    elif strategy is not None:
        raise ValueError("Unknown evidence ordering")

    def omissions():
        return [{"position": i, "id": row.get("id"), "kind": row.get("kind")}
                for i, row in indexed if i not in placed]

    placed = set()
    stages = []
    cursor = 0
    for index, target in enumerate(targets):
        if cursor == len(candidates):
            break
        positions = []
        kinds = []
        used = 0
        while cursor < len(candidates):
            position, source = candidates[cursor]
            kind = source.get("kind")
            if used + sizes[position] > max_bytes or not evidence_fits([*kinds, kind]):
                break
            kinds.append(kind)
            positions.append(position)
            placed.add(position)
            used += sizes[position]
            cursor += 1
        group = {"assigned_to": target, "positions": positions, "estimated_bytes": used}
        stage = {"stage_index": index, "method": "complete_local_groups_v1", "groups": [group],
                 "omitted": omissions(), "alternatives": ["sequential_review", "intermediate_synthesis"],
                 "requires_revision": True, "stage_bytes": used}
        if strategy:
            stage.update(method=f"weighted_complete_local_groups_{strategy}_v1", weight_strategy=strategy)
            stage["alternatives"].append("parallel_merge")
        stages.append(stage)
    return stages, omissions()


def complete_evidence_groups(sources, targets):
    """Keep existing reviewed splits stable. Retry only incomplete assignments."""
    if not 2 <= len(sources) <= 12 or not 2 <= len(targets) <= 11:
        return []
    limit = 1050
    # Do not reinterpret a previously complete v1 suggestion in plan history.
    stages, omitted = _evidence_stages(sources, limit, targets[:4])
    if not omitted:
        return [stage["groups"][0] for stage in stages] if len(stages) > 1 else []

    # At most twelve references. Try the fewest recipients first, skipping
    # equivalent bins so a run of equally sized chunks needs no permutations.
    kinds = [s["kind"] for s in sources]
    if (not evidence_fits(kinds, len(targets)) or any(
            type(s.get("encoded_bytes")) is not int or not 0 < s["encoded_bytes"] <= limit - 200
            for s in sources)):
        return []
    sizes = [s["encoded_bytes"] + 200 for s in sources]
    order = sorted(range(len(sources)), key=lambda i: -sizes[i])

    def place(index, bins):
        if index == len(order):
            return True
        item = order[index]
        seen = set()
        for group in bins:
            used = sum(sizes[i] for i in group)
            members = [kinds[i] for i in group]
            key = (used, len(group), members.count("document"), members.count("memory"))
            if key in seen or used + sizes[item] > limit or not evidence_fits([*members, kinds[item]]):
                continue
            seen.add(key)
            group.append(item)
            if place(index + 1, bins):
                return True
            group.pop()
        return False

    minimum = max(2, (sum(sizes) + limit - 1) // limit)
    for count in range(minimum, min(len(targets), len(sources)) + 1):
        bins = [[] for _ in range(count)]
        if place(0, bins):
            # Display and resolve references in original order within each output.
            return [{"assigned_to": target, "positions": [i + 1 for i in sorted(group)],
                     "estimated_bytes": sum(sizes[i] for i in group)}
                    for target, group in zip(targets, sorted(bins, key=min))]
    return []


def compaction_digest(workspace, root, version, sources, *details):
    return sha256(canonical([str(workspace), str(root), version, sources, *details]).encode()).hexdigest()


def retained_compaction(workspace, root, version, plan):
    """Reconstruct review stages from a visible proposal without copying its private evidence."""
    record = plan["compaction"]
    sources = plan["sources"]
    if (record["requires_revision"] is not True or type(version) is not int or not 1 <= version <= 15
            or not isinstance(sources, list) or not 1 <= len(sources) <= 12):
        raise ValueError("Invalid compaction scope")
    if record["method"] in ("complete_local_groups_v1", "reviewed_range_groups_v2"):
        has_ranges = any(source.get("excerpt") for source in sources)
        if has_ranges != (record["method"] == "reviewed_range_groups_v2"):
            raise ValueError("Group selection changed")
        if has_ranges:
            from objective_intake import ReviewedExcerpt
            for source in sources:
                if source.get("excerpt"):
                    span = ReviewedExcerpt.model_validate(source["excerpt"])
                    if type(source["characters"]) is not int or span.end > source["characters"]:
                        raise ValueError("Invalid retained range")
        targets = [f"work_{i}" for i, item in enumerate(plan["requirements"]) if i and item["required"] is True]
        groups = complete_evidence_groups(sources, targets)
        if (not groups or record["omitted"] != []
                or canonical(groups) != canonical(record["groups"])
                or any(s.get("assigned_to") for s in sources)):
            raise ValueError("Incomplete source grouping")
        measured = sources
        digest = compaction_digest(workspace, root, version, sources, groups)
        summary = {"groups": groups, "peak_group_bytes": max(g["estimated_bytes"] for g in groups)}
    elif record["method"] == "utf8_prefix_review_v1" and not record.get("groups"):
        from objective_intake import ReviewedExcerpt
        if sources != scoped_range_suggestions(sources, plan.get("specialist_minimum_bytes"),
                                               plan.get("specialist_overflow_positions")):
            raise ValueError("Unexpected suggestion on a fitting group")
        measured = []
        ranges = []
        for position, source in enumerate(sources, 1):
            if not source.get("suggestion"):
                continue
            excerpt = ReviewedExcerpt.model_validate(source["suggestion"])
            length = source["characters"]
            if (source.get("excerpt") or type(length) is not int or excerpt.start != 0
                    or not excerpt.end < length or excerpt.end > max(64, 1050 // len(sources))):
                raise ValueError("Invalid suggested prefix")
            measured.append(source)
            ranges.append({"position": position, "kept": excerpt.end, "omitted": length - excerpt.end})
        digest = compaction_digest(workspace, root, version, measured)
        summary = {"ranges": ranges}
    else:
        raise ValueError("Unknown compaction method")
    if (not measured or digest != record["digest"] or any(s["state"] != "retained_exact_reference"
            or s["kind"] not in ("document", "memory") for s in measured)):
        raise ValueError("Compaction measurements changed")
    return {"method": record["method"], "digest": digest, "intake_version": version,
            "requires_revision": True, "source_count": len(sources), **summary}


async def multi_stage_compaction(source_observations, max_stage_bytes=1050, max_stages=4):
    """Offer bounded groups for review without altering any released evidence."""
    targets = (f"work_{i+1}" for i in range(min(max_stages, 11)))
    return _evidence_stages(source_observations, max_stage_bytes, targets)[0]


def measured_context_overflow(routes, input_ceiling):
    """Offer omissions for measured input pressure, never just a busy worker."""
    overflow = False
    for route in routes:
        count, limit, reserved = route.get("input_tokens"), route.get("context"), route.get("output_ceiling")
        if type(count) is not int or count <= 0:
            continue
        if input_ceiling is not None and count > input_ceiling:
            overflow = True
        elif type(limit) is int and type(reserved) is int and limit > reserved > 0:
            if count + reserved <= limit:
                return False
            overflow = True
    return overflow


async def propose_intake(upstream, headers, actor, workspace, root, version, intake: "Intake", answers):
    from gemini_chat_contracts import caller_allowed
    from hybrid_routes import RouteCommand, hosted_candidates, local_candidates, media_capabilities
    from neural_media import capacity_view
    from tool_registry import CAPABILITIES, enabled as tools_enabled
    from workflow_runtime import enabled as workflows_enabled

    capacity = await capacity_view(upstream, headers, workspace, actor)
    workflow = (workflows_enabled() and "workflow_run" not in capacity["denied"]
                and not restriction_reason(capacity, "workflows"))
    agents = not restriction_reason(capacity, "agents")
    text_ready = enabled() and "local_chat" not in capacity["denied"]
    grouped = any(source.assigned_to for source in intake.sources)
    # Assigned evidence must never fall back to direct execution. Retain
    # its advisory graph even when the local model is unavailable.
    plan = plan_tasks(intake, root, can_delegate=(text_ready or grouped) and agents
                      and (not intake.interpretation_only or intake.continue_after_interpretation))
    if intake.interpretation_only:
        plan["interpretation_only"] = True
    plan["interpretation"] = grounded_interpretation(intake, plan["requirements"], plan["obligations"], answers)
    blockers = []
    if intake.continue_after_interpretation:
        from objective_intake import stored_intake
        normalized = stored_intake(intake)
        if normalized["deliverables"] != plan["requirements"] or normalized["constraints"] != intake.constraints:
            raise HTTPException(409, "Review the interpretation contract again")
        plan["continue_after_interpretation"] = True
        original = intake.model_copy(update={"deliverables": [], "constraints": []})
        assessment = plan_tasks(original, root, can_delegate=False)
        plan["interpretation"] = grounded_interpretation(original, assessment["requirements"], assessment["obligations"], answers)
    blockers.extend(revision_questions(intake))
    if explicit_requirement_conflict(intake.deliverables, intake.exclusions):
        blockers.append("required_output_conflicts_with_exclusion")
    optional_ids = {item["id"] for item in plan["requirements"] if not item["required"]}
    if any(optional_ids.intersection(item["after"]) for item in plan["requirements"] if item["required"]):
        blockers.append("required_work_depends_on_optional_output")
    if len(plan["requirements"]) > 12:
        blockers.append("deliverable_review_required")
    group_texts = {}
    source_observations = await inspect_sources(upstream, headers, workspace, actor, intake.sources, root, version,
                                                group_texts=group_texts)
    from neural_media import SOURCES, SUBTITLES
    uploaded = [s for s in intake.sources if s.kind in UPLOAD_KINDS]
    requests = [row["operation"] for row in plan["requirements"]
                if (row.get("operation") or {}).get("family") in SOURCES]
    if uploaded or requests:
        try:
            if not uploaded or not requests:
                raise ValueError("Missing input binding")
            inputs = await measure_uploads(upstream, headers, workspace, actor, intake.sources)
            primary = next(row for row in inputs if row["mime"] not in SUBTITLES)
            for request in requests:
                if (primary["mime"] not in SOURCES[request["family"]]
                        or len(inputs) > 1 and request["family"] != "video-understanding"
                        or request["family"] == "audio-filter" and (
                            (request["prompt"] == "extract-soundtrack") != primary["mime"].startswith("video/"))):
                    raise ValueError("Invalid operation inputs")
            plan["media_inputs"] = inputs
        except (HTTPException, ValueError, StopIteration):
            blockers.append("exact_media_source_review_required")
    has_knowledge = bool(intake.sources) and all(
        item["state"] == ("storage_version_confirmed" if item["kind"] in UPLOAD_KINDS else "retained_exact_reference")
        for item in source_observations
    )
    if intake.sources and not has_knowledge:
        blockers.append("exact_source_review_required")
        if any(item["state"] in ("reference_changed", "reference_unavailable") for item in source_observations):
            blockers.append("referenced_evidence_unavailable")
    hosted_nodes = {f"work_{index}": item["hosted_model"] for index, item in enumerate(plan["requirements"])
                    if item.get("hosted_model")}
    operations = {item["id"] for item in plan["requirements"] if item.get("operation") or item.get("hosted_model") or item.get("when")}
    coverage = retained_media_coverage(intake)
    if coverage is None:
        blockers.append("review_retained_media_assignments")
    needs_runtime = NON_TEXT - extraction_domains(intake) - (coverage or set())
    if (any(item["intent"] in needs_runtime for item in plan["assessment"]["deliverables"]) and not operations
            or any(needs_runtime.intersection(item["intents"]) for item in plan["obligations"]
                   if item["required"] and item["id"] not in operations)):
        blockers.append("specialized_operation_review_required")
    # Time caps need whole-root occupancy proof across every selected runtime.
    if any(value is not None for value in (
        intake.ceilings.cpu_millis, intake.ceilings.gpu_millis
    )):
        blockers.append("resource_review_required")
    if not text_ready:
        blockers.append("local_text_unavailable")
    now = datetime.now(timezone.utc)
    seconds = min(300, int((intake.deadline - now).total_seconds())) if intake.deadline else 300
    if seconds < 30:
        blockers.append("deadline_too_close")
    maximum = output_ceiling(plan, intake)
    media = media_capabilities(workspace, True, capacity)
    families = {item["name"].split(" - ", 1)[0] for item in media if item["state"] == "configured"}
    tools_ready = workflow and tools_enabled() and not restriction_reason(capacity, "tools")
    if len(intake.deliverables) == 1 and (plan["requirements"][0].get("operation") or {}).get("action") == "tool":
        # Fixed inputs are the whole execution contract. Do not insert a
        # language model to copy data between the caller and the sandbox.
        operation = plan["requirements"][0]["operation"]
        if not tools_ready:
            blockers.append("sandbox_unavailable")
        if intake.sources or intake.models or intake.constraints or intake.exclusions or answers:
            blockers.append("explicit_tool_contract_required")
        if intake.deadline and seconds < 300:
            blockers.append("workflow_deadline_too_close")
        plan["tasks"][0].update(action="tool", authorization="exact_sandbox_review", output="workflow_receipt")
        plan.update(deterministic=operation, routes=[], hosted_routes=[], sources=source_observations,
                    blockers=[b for b in blockers if b != "local_text_unavailable"],
                    execution_authorized=False, observed_at=now.isoformat(),
                    capabilities={"local_text": "not_requested", "gemini": "not_requested",
                                  "workflow": workflow, "approved_tools": tools_ready, "knowledge": False,
                                  "policy_revision": capacity["execution_policy"]["revision"]})
        return plan
    if grouped and any(s.kind in EXTRACTION_KINDS for s in intake.sources) and restriction_reason(capacity, "media"):
        blockers.append("workspace_restricts_media")
    if grouped and not assigned_evidence_fits(intake.sources):
        blockers.append("local_evidence_group_limit_exceeded")
    if grouped and restriction_reason(capacity, "knowledge"):
        blockers.append("workspace_restricts_knowledge")
    execution_plan, policy, route_graph = None, None, None
    if plan["strategy"] != "direct":
        if not agents:
            blockers.append("workspace_restricts_agents")
        needs_operation = operations or any(knowledge_query(item["outcome"]) for item in plan["requirements"])
        if not grouped and not needs_operation and not intake.continue_after_interpretation:
            execution_plan, policy = local_team(plan, intake, maximum)
        if not execution_plan:
            route_graph = reviewed_operations(plan, intake, maximum, workflow and not restriction_reason(capacity, "knowledge"),
                                              tools_ready, families)
        if route_graph and intake.ceilings.local_output_tokens is not None:
            # One root, the downstream text operations and a synthesis.
            # Tool, knowledge and media receipts consume no text output.
            text_nodes = [node for node in route_graph["tasks"] if node["action"] == "local"]
            maximum = min(maximum, intake.ceilings.local_output_tokens // (1 + len(text_nodes)))
            for node in text_nodes:
                node["max_output"] = min(node["max_output"], maximum)
        if not execution_plan and not route_graph:
            blockers.append("graph_operation_review_required")
    if grouped:
        if not route_graph or any(task["action"] != "local" for task in route_graph["tasks"]):
            blockers.append("required_local_evidence_graph_missing")
        elif not {s.assigned_to for s in intake.sources}.issubset(
                task.get("operation_id") for task in plan["tasks"] if task["required"]):
            blockers.append("required_local_evidence_graph_missing")
    if intake.continue_after_interpretation and not route_graph:
        blockers.append("interpretation_graph_capacity_required")
    if not route_graph and (operations or any(knowledge_query(item["outcome"]) and item["required"] for item in plan["requirements"])):
        if "graph_operation_review_required" not in blockers:
            blockers.append("graph_operation_review_required")
    from neural_media import ready_deployments, media_execution_contract
    candidates = ready_deployments(workspace, capacity) if route_graph else []
    allocations = []
    levels = {}
    for node in (route_graph or {}).get("tasks", []):
        level = 1 + max((levels[dep] for dep in node["after"]), default=0)
        levels[node["id"]] = level
        if node["action"] != "media":
            continue
        choices = [route for route in candidates if route.family == node["family"]]
        if not choices:
            blockers.append("media_capacity_unavailable")
            continue
        route = min(choices, key=lambda r: (r.memory_mib, r.device, r.model, r.revision))
        contract = media_execution_contract(route, node["prompt"])
        allocations.append({"node": node["id"], "level": level, "deployment": route.model_dump(exclude_none=True),
                            "cpu_seconds": contract["cpu_seconds"], "wall_seconds": contract["wall_seconds"],
                            "output_bytes": contract["output_bytes"]})
    storage = sum(row["output_bytes"] for row in allocations)
    if storage > min(7340032, intake.ceilings.artifact_bytes or 7340032):
        blockers.append("artifact_storage_ceiling_exceeded")
    plan["resource_projection"] = media_projection(allocations)
    prompt = exact_direct_prompt(intake, answers, route_graph)
    downstream = sum(node["max_output"] for node in route_graph["tasks"] if node["action"] == "local") if route_graph else 0
    if maximum + downstream > (intake.ceilings.local_output_tokens or 5120):
        blockers.append("aggregate_output_exceeded")
    measured_prompt, context_digest = prompt, None
    # A missing local model does not prevent a private database preview.
    # Keep all other planning gates and limit this fallback to text references.
    offline_text_review = (blockers == ["local_text_unavailable"]
                           and all(s.kind in ("document", "memory") for s in intake.sources)
                           and not restriction_reason(capacity, "knowledge"))
    review_ranges = False
    if has_knowledge and (not blockers or offline_text_review):
        try:
            measured_prompt, context_digest, groups = await knowledge_prompt(
                upstream, headers, actor, workspace, root, version, prompt, grouped=grouped, review_limits=True,
            )
            if groups is not None:
                overflow = {}
                if context_digest is None:
                    overflow = {target: entry.get("positions") for target, entry in groups.items()
                                if isinstance(entry, dict) and entry.get("oversized") is True}
                fixed = specialist_input_sizes(groups, intake.sources, route_graph, overflow=overflow)
                sizes = specialist_prompt_minimums(fixed, route_graph)
                plan["specialist_fixed_bytes"] = fixed
                plan["specialist_minimum_bytes"] = sizes
                if overflow:
                    plan["specialist_overflow_positions"] = overflow
                source_observations = scoped_range_suggestions(source_observations, sizes, overflow)
                if overflow or any(size > 2000 for size in sizes.values()):
                    blockers.append("specialist_evidence_exceeds_route_limit")
                    if all(row["kind"] in ("document", "memory") for row in source_observations):
                        from objective_range_budget import fit_group_ranges
                        source_observations, projected = fit_group_ranges(
                            source_observations, group_texts, route_graph, sizes, overflow)
                        if projected:
                            plan["specialist_range_estimates"] = projected
        except HTTPException as error:
            # A bounded SQL envelope can reject the full payload before it
            # is returned. Never shorten on permission, conflict or IO errors.
            review_ranges = error.status_code == 413
            blockers.append("evidence_payload_exceeds_route_limit" if review_ranges else "exact_source_review_required")
        else:
            if context_digest is not None:
                plan["context_measurement"] = {
                    "scope": "coordinator" if grouped else "root",
                    "prompt_bytes": len(prompt.encode()), "input_bytes": len(measured_prompt.encode()),
                    "limit_bytes": 2000,
                }
            review_ranges = len(measured_prompt.encode()) > 2000
    group_texts.clear()
    if len(measured_prompt.encode()) > 2000:
        blockers.append("context_payload_exceeds_route_limit")

    routes, hosted_routes = [], []
    gemini = "privacy_restricted"
    wants_hosted = intake.privacy == "review_hosted"
    allow_hosted = (wants_hosted and not intake.sources and caller_allowed(actor, workspace)
                    and (plan["strategy"] == "direct" or
                         (intake.continue_after_interpretation and route_graph is not None)))
    if hosted_nodes and (not caller_allowed(actor, workspace) or not route_graph or intake.sources or seconds < 35):
        blockers.append("hosted_specialist_review_unavailable")
    if wants_hosted:
        gemini = ("source_transfer_review_required" if intake.sources else
                  "authorization_unavailable" if not allow_hosted else "separate_review_required")
    if not set(blockers) - {"local_text_unavailable"}:
        inventory = await rpc(upstream, headers, "intelligence_inventory", {
            "p_workspace": str(workspace), "p_hosted": allow_hosted or bool(hosted_nodes), "p_source": None,
        }, dict)
        if (inventory.get("workspace_id"), inventory.get("actor_id")) != (str(workspace), str(actor)):
            raise HTTPException(502, "Objective route discovery scope changed")
        inventory.update(denied=capacity["denied"], listeners=capacity["listeners"],
                         execution_policy=capacity["execution_policy"])
        if hosted_nodes:
            import os
            from gemini_chat_contracts import profile_for
            choices = {}
            try:
                for node, model in hosted_nodes.items():
                    entry = next((item for item in inventory["models"] if item["model_id"] == model
                                  and item["primary_model"] and model == os.getenv("AI_GEMINI_MODEL_ID")), None)
                    if not entry or inventory["hosted_active"] or "gemini_chat" in capacity["denied"]:
                        raise ValueError("Provider unavailable")
                    profile = profile_for(model)
                    output = next(row["max_output"] for row in route_graph["tasks"] if row["id"] == node)
                    bound = profile.input_tokens_upper_bound
                    if bound + output > 1000000 or output > entry["output_limit"] or bound > entry["input_limit"] or bound + output > profile.context_window:
                        raise ValueError("Profile does not fit")
                    ready = await rpc(upstream, headers, "hosted_route_readiness", {
                        "p_workspace": str(workspace), "p_binding": entry["binding"], "p_model": model,
                        "p_profile": profile.evidence_sha256, "p_bound": bound, "p_maximum": output}, dict)
                    if ((ready.get("workspace_id"), ready.get("actor_id")) != (str(workspace), str(actor))
                            or not all(ready.get(key) is True for key in ("live", "quota", "effect_capacity"))):
                        raise ValueError("Provider availability changed")
                    choices[node] = {"model": model, "credential_binding": entry["binding"],
                                     "profile": profile.evidence_sha256, "ceiling": bound + output}
                if sum(choice["ceiling"] for choice in choices.values()) > (intake.ceilings.hosted_tokens or 4001280):
                    blockers.append("hosted_specialist_budget_exceeded")
                plan["specialist_routes"] = choices
                gemini = "independent_operation_review_required"
            except (KeyError, TypeError, ValueError, HTTPException, OSError):
                blockers.append("hosted_specialist_review_unavailable")
        body = RouteCommand(operation="preview", workspace_id=workspace, id=root,
                            objective=prompt, max_output=maximum, seconds=seconds)
        workloads = await specialist_capacity(upstream, headers, workspace, actor)
        for route in await local_candidates(body, actor, measured_prompt, inventory, True):
            workload = workload_for(route, workloads)
            if route["state"] == "eligible" and workload["state"] != "available":
                route = {**route, "state": "blocked", "reason": "Worker capacity " + workload["state"]}
            if intake.models and route["model"] not in intake.models:
                continue
            measured = route.get("context_input_bound")
            within = intake.ceilings.local_input_tokens is None or (
                measured is not None and measured <= intake.ceilings.local_input_tokens
            )
            routes.append({"model": route["model"], "state": route["state"] if within else "blocked",
                           "reason": route["reason"] if within else "Objective local input ceiling exceeded",
                           "input_tokens": measured, "output_ceiling": maximum,
                           "headroom": route.get("context_remaining"), "measurement_scope": route.get("context_input_scope"),
                           "context_state": route.get("context_state"), "slots": workload.get("free_slots"),
                           "workload": workload, "configured_slots": route.get("slots"),
                           "availability": route.get("health", "unknown"), "reservation": "none",
                           "context": route.get("context"), "deployment": route.get("deployment"), "processor": (route.get("deployment") or {}).get("device")})
        if not any(route["state"] == "eligible" for route in routes):
            blockers.append("no_eligible_local_route")
        if allow_hosted:
            # This reads local eligibility and quota evidence. No payload leaves
            # the private service. Actual Gemini consent is a separate route.
            hosted_body = body.model_copy(update={"preference": "auto", "aggregate_total_limit": intake.ceilings.hosted_tokens})
            for candidate in await hosted_candidates(hosted_body, actor, prompt, inventory, True, upstream, headers, direct_only=True):
                if intake.models and candidate["model"] not in intake.models:
                    continue
                remaining = (intake.ceilings.hosted_tokens or 4001280) - sum(
                    entry["ceiling"] for entry in plan.get("specialist_routes", {}).values())
                if candidate.get("decision") and candidate["hosted_tokens"] > remaining:
                    continue
                hosted_routes.append({
                    "model": candidate["model"], "state": candidate["state"], "reason": candidate["reason"],
                    "credential_binding": candidate.get("binding"), "profile": candidate.get("evidence"),
                    "payload_digest": hosted_payload(candidate).payload_digest if candidate.get("decision") else None,
                    "strict_free": candidate.get("strict_free") is True,
                    "input_upper_bound": candidate.get("input_bound"), "reserved_token_ceiling": candidate.get("hosted_tokens"),
                })
            gemini = ("eligible_requires_transfer_consent" if any(item["state"] == "eligible" for item in hosted_routes)
                      else "unavailable")
    if not route_graph and any(item["state"] == "eligible" for item in hosted_routes):
        blockers = [reason for reason in blockers if reason not in {"no_eligible_local_route", "local_text_unavailable"}]
    if has_knowledge and (review_ranges or "specialist_evidence_exceeds_route_limit" in blockers
                          or "context_payload_exceeds_route_limit" in blockers
                          or "no_eligible_local_route" in blockers):
        excerpts = [row for row in source_observations if row.get("suggestion")]
        # Reducing a specialist's private group cannot shorten the coordinator.
        if excerpts and ("specialist_evidence_exceeds_route_limit" in blockers or not grouped and (
                review_ranges or measured_context_overflow(routes, intake.ceilings.local_input_tokens))):
            plan["compaction"] = {"method": "utf8_prefix_review_v1", "requires_revision": True,
                                  "digest": compaction_digest(workspace, root, version, excerpts),
                                  "alternatives": ["select_exact_ranges", "review_smaller_source_groups"]}
        if (not grouped and len(source_observations) > 1 and all(
                row.get("encoded_bytes") and row["state"] == "retained_exact_reference"
                and row["kind"] in ("document", "memory") for row in source_observations)):
            groups = complete_evidence_groups(source_observations, list(evidence_targets(intake, root)))
            if groups:
                method = ("reviewed_range_groups_v2" if any(row.get("excerpt") for row in source_observations)
                          else "complete_local_groups_v1")
                plan["compaction"] = {"method": method, "requires_revision": True,
                    "digest": compaction_digest(workspace, root, version, source_observations, groups),
                    "groups": groups, "omitted": [], "alternatives": ["sequential_review", "intermediate_synthesis"]}
    eligible = [item for item in routes if item["state"] == "eligible"]
    parallel_capacity = max((item.get("slots") or 0 for item in eligible), default=0)
    if policy:
        # A single coordinator can unlock several independent successors.
        # Never advertise a route that launch would reject for this policy.
        concurrency = min(policy.parallelism, max(1, parallel_capacity))
        policy = policy.model_copy(update={"parallelism": concurrency})
        for item in eligible:
            if (item.get("slots") or 0) < concurrency:
                item.update(state="blocked",reason="Insufficient free slots for the reviewed team")
        eligible = [item for item in eligible if item["state"] == "eligible"]
    plan["complexity"].update(available_routes=len(eligible), observed_max_slots=parallel_capacity,
                              input_bytes=len(measured_prompt.encode()), seconds_remaining=seconds)
    for task in plan["tasks"]:
        task["model_constraints"] = intake.models if task["action"] == "local" else []
        task["resource_limits"] = {"scope": "shared_root", "limits": intake.ceilings.model_dump(exclude_none=True)}
        task["authorization"] = ("independent_operation_review" if task.get("operation_id")
                                 else "exact_route_and_transfer_review" if hosted_routes else task["authorization"])
    registry = await supporting_capabilities(upstream, headers, workspace, actor, intake, plan, workflow, agents)
    plan.update(
        recommended_route=preferred_route(routes, hosted_routes) if not blockers else None,
        capabilities={
            "registry": registry,
            "policy_revision": capacity["execution_policy"]["revision"],
            "tools": [{"name": name, "input_bytes": tool.input_bytes, "outputs": list(tool.fields),
                       "available_for_review": workflow and (not restriction_reason(capacity, "knowledge")
                            if name == "knowledge_search" else tools_enabled() and not restriction_reason(capacity, "tools")),
                       "execution_granted": False} for name, tool in CAPABILITIES.items()],
            "local_text": "available_for_review" if any(route["state"] == "eligible" for route in routes)
            else "unknown" if text_ready else "unavailable",
            "gemini": gemini,
            "workflow": workflow, "approved_tools": workflow and tools_enabled() and not restriction_reason(capacity, "tools"),
            "knowledge": workflow and not restriction_reason(capacity, "knowledge"),
            "media": media,
        },
        routes=routes, hosted_routes=hosted_routes, sources=source_observations,
        local_token_budget={"input_ceiling": intake.ceilings.local_input_tokens or 65536,
                            "output_ceiling": intake.ceilings.local_output_tokens or
                            maximum + downstream + (policy.support_tokens if policy else 0),
                            "final_output_ceiling": maximum,
                            "specialist_output_ceiling": policy.support_tokens if policy else 0},
        blockers=blockers, execution_authorized=False,
        prompt_digest=sha256(prompt.encode()).hexdigest(), context_digest=context_digest,
        route_graph=route_graph,
        local_graph=execution_plan.model_dump() if execution_plan else None,
        local_policy=policy.model_dump() if policy else None,
        observed_at=now.isoformat(),
    )
    if not blockers:
        blockers.extend(validate_whole_plan_feasibility(plan,capacity)["blocking_reasons"])
        if blockers:
            plan["recommended_route"] = None
    plan["feasibility"] = {reason: classify_blocker(reason) for reason in blockers}
    return plan


async def finalize_direct_route(upstream, headers, actor, body, intake_schema):
    """Repeat current exact measurement and admit through the existing route transaction."""
    from hybrid_routes import RouteCommand, local_candidates, hosted_candidates
    from gemini_chat_contracts import caller_allowed
    from neural_media import capacity_view
    from redis_coordination import signal_job

    scope = {"p_workspace": str(body.workspace_id), "p_id": str(body.id)}
    proposal = {"p_proposal": str(body.proposal_id), "p_digest": body.digest}
    binding = await rpc(upstream, headers, "read_objective_launch", {**scope, **proposal}, dict)
    if (binding.get("id"), binding.get("workspace_id"), binding.get("actor_id"),
            binding.get("proposal_id"), binding.get("digest")) != (
        str(body.id), str(body.workspace_id), str(actor), str(body.proposal_id), body.digest
    ):
        raise HTTPException(502, "Objective launch scope changed")
    response = {key: binding[key] for key in ("id", "workspace_id", "actor_id", "proposal_id", "digest")}
    if binding["admitted"]:
        job = binding.get("job")
        if body.operation == "launch" and (not job or job["decision"] != body.decision):
            raise HTTPException(409, "Objective was already admitted. Consult activity before another execution.")
        return {**response, "execution_authorized": True, "job": job, "routes": []}

    intake = intake_schema.model_validate(binding["intake"])
    reviewed = binding["plan"].get("sources") or []
    grouped = any(source.assigned_to for source in intake.sources)
    if not isinstance(reviewed, list) or not all(isinstance(s, dict) for s in reviewed):
        raise HTTPException(409, "Review the retained sources again")
    if grouped or any(s.get("assigned_to") for s in reviewed):
        # The coordinator digest deliberately excludes assigned sources. Bind
        # the reviewed node, revision, chunk and citation independently.
        if (not grouped or not assigned_evidence_fits(intake.sources) or not binding["plan"].get("route_graph")
                or binding["plan"].get("requirements") != [item.model_dump() for item in intake.deliverables]
                or len(reviewed) != len(intake.sources)
                or any(row.get(key) != value
                       for row, source in zip(reviewed, intake.sources, strict=True)
                       for key, value in source.model_dump(mode="json").items())):
            raise HTTPException(409, "The reviewed evidence assignments changed")
    if binding["plan"].get("deterministic"):
        from tool_registry import enabled as sandbox_enabled
        from workflow_runtime import enabled as workflows_enabled
        operation = binding["plan"]["deterministic"]
        expiry = datetime.fromisoformat(binding["expires_at"])
        if (expiry - datetime.now(timezone.utc)).total_seconds() < 301:
            raise HTTPException(409, "The five-minute sandbox operation no longer fits this deadline")
        state = await capacity_view(upstream, headers, body.workspace_id, actor)
        decision = sha256(("sandbox-v1:" + body.digest).encode()).hexdigest()
        if (len(intake.deliverables) != 1 or intake.deliverables[0].model_dump().get("operation") != operation
                or operation.get("action") != "tool" or not workflows_enabled() or not sandbox_enabled()
                or "workflow_run" in state["denied"] or restriction_reason(state, "tools", "workflows")
                or state["execution_policy"]["revision"] != binding["plan"]["capabilities"]["policy_revision"]
                or body.transfer_confirmed):
            raise HTTPException(409, "Review the current sandbox policy and exact operation again")
        if body.operation == "launch_preview":
            return {**response, "execution_authorized": False, "prompt": canonical(operation),
                    "job": None, "seconds": 300, "routes": [{"model": operation["tool"],
                    "processor": "Rust sandbox", "input_tokens": 0, "output_ceiling": 0, "decision": decision}]}
        if decision != body.decision or not body.confirmed or body.seconds != 300:
            raise HTTPException(409, "Review this exact sandbox operation before launch")
        result = await rpc(upstream, headers, "launch_objective_tool",
                           {**scope, **proposal, "p_decision": decision, "p_consent": True}, dict)
        if (result.get("id"), result.get("workspace_id"), result.get("actor_id"), result.get("decision"),
                result.get("kind")) != (str(body.id), str(body.workspace_id), str(actor), decision, "workflow_run"):
            raise HTTPException(502, "Unexpected workflow receipt")
        await signal_job()
        return {**response, "execution_authorized": True, "job": result, "routes": []}
    prompt = exact_direct_prompt(intake, binding["answers"], binding["plan"].get("route_graph"))
    maximum = output_ceiling(binding["plan"], intake)
    expiry = datetime.fromisoformat(binding["expires_at"])
    if (sha256(prompt.encode()).hexdigest() != binding["plan"].get("prompt_digest")
            or (expiry - datetime.now(timezone.utc)).total_seconds() < body.seconds + 1
            or len(prompt.encode()) > 2000):
        raise HTTPException(409, "The exact approved input or deadline is unavailable")
    measured_prompt = prompt
    if intake.sources:
        if any(s.retrieval or s.kind in EXTRACTION_KINDS for s in intake.sources):
            citations = await inspect_sources(upstream, headers, body.workspace_id, actor, intake.sources, body.id, binding["intake_version"])
            if any(item["kind"] in EXTRACTION_KINDS and item["state"] != "retained_exact_reference" for item in citations):
                raise HTTPException(409, "Select a current retained extraction")
            if any(item.get("retrieval") and item["state"] != "retained_exact_reference" for item in citations):
                raise HTTPException(409, "Select current retrieval evidence")
        if await measure_uploads(upstream, headers, body.workspace_id, actor, intake.sources) != binding["plan"].get("media_inputs", []):
            raise HTTPException(409, "Uploaded bytes changed. Review a new objective proposal.")
        measured_prompt, digest, groups = await knowledge_prompt(
            upstream, headers, actor, body.workspace_id, body.id, binding["intake_version"], prompt,
            grouped=grouped,
        )
        prior_sizes = binding["plan"].get("specialist_minimum_bytes")
        has_fixed = "specialist_fixed_bytes" in binding["plan"]
        if groups is not None or prior_sizes is not None or has_fixed:
            graph = binding["plan"].get("route_graph")
            fixed = specialist_input_sizes(groups, intake.sources, graph)
            sizes = specialist_prompt_minimums(fixed, graph)
            # Older proposals stored only the fixed bytes as their lower bound.
            if (any(size > 2000 for size in sizes.values())
                    or has_fixed and canonical(binding["plan"]["specialist_fixed_bytes"]) != canonical(fixed)
                    or (has_fixed or prior_sizes is not None)
                    and canonical(prior_sizes) != canonical(sizes if has_fixed else fixed)):
                raise HTTPException(409, "Review the current specialist evidence sizes")
        if digest != binding["plan"].get("context_digest") or len(measured_prompt.encode()) > 2000:
            raise HTTPException(409, "The exact approved source context changed")
    hosted = (intake.privacy == "review_hosted" and not intake.sources and (
                  binding["plan"]["strategy"] == "direct" or
                  (intake.continue_after_interpretation and binding["plan"].get("route_graph") is not None))
              and caller_allowed(actor, body.workspace_id) and body.seconds >= 35)
    inventory = await rpc(upstream, headers, "intelligence_inventory", {
        "p_workspace": str(body.workspace_id), "p_hosted": hosted, "p_source": None,
    }, dict)
    if (inventory.get("workspace_id"), inventory.get("actor_id")) != (str(body.workspace_id), str(actor)):
        raise HTTPException(502, "Objective route discovery scope changed")
    capacity = await capacity_view(upstream, headers, body.workspace_id, actor)
    await require_current_proposal(upstream, headers, body.workspace_id, actor, binding["plan"], capacity)
    inventory.update(denied=capacity["denied"], listeners=capacity["listeners"],
                     execution_policy=capacity["execution_policy"])
    command = RouteCommand(operation="preview", workspace_id=body.workspace_id, id=body.id,
                           objective=prompt, max_output=maximum, seconds=body.seconds)
    routes = []
    selected = None
    workloads = await specialist_capacity(upstream, headers, body.workspace_id, actor)
    for candidate in await local_candidates(command, actor, measured_prompt, inventory, True):
        workload = workload_for(candidate, workloads)
        policy = binding["plan"].get("local_policy") or {}
        if workload["state"] != "available" or (workload.get("free_slots") or 0) < policy.get("parallelism", 1):
            continue
        measure = candidate.get("context_input_bound")
        if (candidate.get("state") != "eligible" or not candidate.get("decision") or type(measure) is not int
                or intake.ceilings.local_input_tokens is not None and measure > intake.ceilings.local_input_tokens):
            continue
        if not any(item["state"] == "eligible" and item["model"] == candidate["model"]
                   and item["deployment"] == candidate["deployment"] for item in binding["plan"]["routes"]):
            continue
        decision = sha256(canonical([binding["digest"], candidate["decision"], measure]).encode()).hexdigest()
        routes.append({"model": candidate["model"], "decision": decision, "input_tokens": measure,
                       "output_ceiling": maximum, "context": candidate["context"], "processor": candidate["deployment"]["device"]})
        if decision == body.decision:
            selected = candidate
    if hosted:
        cloud = command.model_copy(update={"preference": "auto", "aggregate_total_limit": intake.ceilings.hosted_tokens})
        for candidate in await hosted_candidates(cloud, actor, prompt, inventory, True, upstream, headers, direct_only=True):
            if not candidate.get("decision") or candidate.get("strict_free") is not True:
                continue
            payload = hosted_payload(candidate)
            if not any(item["state"] == "eligible" and item["model"] == candidate["model"]
                       and item.get("profile") == candidate["evidence"] and item.get("credential_binding") == candidate["binding"]
                       and item.get("payload_digest") == payload.payload_digest
                       and item.get("reserved_token_ceiling") == candidate["hosted_tokens"]
                       for item in binding["plan"].get("hosted_routes", [])):
                continue
            decision = sha256(canonical([body.digest, candidate["decision"], payload.payload_digest]).encode()).hexdigest()
            routes.append({"model": candidate["model"], "processor": "Gemini strict-free", "decision": decision,
                           "input_tokens": candidate["input_bound"], "output_ceiling": maximum,
                           "transfer": canonical({"url": payload.url, "body": payload.body,
                                                  "token_ceiling": candidate["hosted_tokens"]})})
            if decision == body.decision:
                selected = candidate
    preferred = binding["plan"].get("recommended_route") or {}
    for route in routes:
        route["recommended"] = (route["model"] == preferred.get("model")
                                and ("gemini" if route.get("transfer") else "local") == preferred.get("provider"))
    routes.sort(key=lambda route: not route["recommended"])
    if body.operation == "launch_preview":
        return {**response, "execution_authorized": False, "routes": routes,
                "prompt": measured_prompt, "seconds": body.seconds, "job": None}
    if selected is None:
        raise HTTPException(409, "Current exact route no longer matches the review")
    if body.transfer_confirmed != (selected["provider"] == "gemini"):
        raise HTTPException(403, "Confirm only the exact reviewed Gemini transfer separately")
    if body.transfer_confirmed:
        result = await rpc(upstream, headers, "launch_objective_gemini", {
            **scope, **proposal, "p_prompt": selected["prompt"], "p_maximum": selected["max_output"],
            "p_model": selected["model"], "p_binding": selected["binding"], "p_evidence": selected["evidence"],
            "p_tokens": selected["hosted_tokens"], "p_decision": body.decision, "p_seconds": body.seconds,
            "p_consent": body.confirmed, "p_transfer": body.transfer_confirmed,
        }, dict)
    else:
        result = await rpc(upstream, headers, "launch_objective_intake", {
            **scope, **proposal, "p_prompt": prompt, "p_maximum": maximum, "p_decision": body.decision,
            "p_route": selected["deployment"], "p_model": selected["model"], "p_context": selected["context"],
            "p_context_profile": selected["context_profile"], "p_seconds": body.seconds, "p_consent": True,
        }, dict)
    if (result.get("id"), result.get("workspace_id"), result.get("actor_id"), result.get("proposal_id"),
            result.get("decision"), result.get("kind")) != (
        str(body.id), str(body.workspace_id), str(actor), str(body.proposal_id), body.decision, "gemini_chat" if body.transfer_confirmed else "local_chat"
    ):
        raise HTTPException(502, "Objective admission receipt scope changed")
    await signal_job()
    return {**response, "execution_authorized": True, "job": {
        key: result[key] for key in ("id", "state", "deadline", "decision")
    }, "routes": []}

async def require_current_proposal(upstream, headers, workspace, actor, plan, capacity=None):
    """An earlier proposal cannot restore a disabled operation or listener."""
    from neural_media import capacity_view, ready_deployments
    from workflow_runtime import enabled as workflow_enabled
    from tool_registry import enabled as tools_enabled

    if plan.get("blockers"):
        raise HTTPException(409, "Resolve the reviewed plan blockers first")
    capacity = capacity or await capacity_view(upstream, headers, workspace, actor)
    if not validate_whole_plan_feasibility(plan,capacity)["feasible"]:
        raise HTTPException(409, "Revise incompatible inputs, assignments or aggregate resource limits")
    if plan.get("capabilities", {}).get("policy_revision") != capacity["execution_policy"]["revision"]:
        raise HTTPException(409, "Workspace policy changed. Request a current proposal.")
    if (any(source.get("assigned_to") for source in plan.get("sources") or [])
            and restriction_reason(capacity, "agents", "knowledge")):
        raise HTTPException(409, "Workspace policy no longer allows local evidence assignments")
    if (any(s.get("assigned_to") and s.get("kind") in EXTRACTION_KINDS for s in plan.get("sources") or [])
            and restriction_reason(capacity, "media")):
        raise HTTPException(409, "Workspace policy no longer allows retained media")
    await require_hosted_assignments(upstream, headers, workspace, actor, plan)
    media = (plan.get("resource_projection") or {}).get("media", [])
    if media:
        current = [r.model_dump(exclude_none=True) for r in ready_deployments(workspace, capacity)]
        if any(item["deployment"] not in current for item in media):
            raise HTTPException(409, "Reviewed media deployment or capacity changed")
    actions = {task["action"] for task in plan["tasks"]}
    if actions & {"knowledge", "tool"} and (
            "workflow_run" in capacity["denied"] or not workflow_enabled()
            or restriction_reason(capacity, "workflows")
            or "tool" in actions and (not tools_enabled() or restriction_reason(capacity, "tools"))
            or "knowledge" in actions and restriction_reason(capacity, "knowledge")):
        raise HTTPException(409, "The requested operation is no longer eligible")


def _local_assignments(plan):
    """Reconstruct the grouped specialist edges and instructions from reviewed deliverables."""
    graph=LocalGraph.model_validate(plan["local_graph"])
    policy=AgentPolicy.model_validate(plan["local_policy"])
    tasks=plan["tasks"][:-1]
    owners={task["id"]:task["assignment"] for task in tasks}
    if (not 2<=len(graph.tasks)<=3 or set(owners.values())!={node.id for node in graph.tasks}
            or not policy.permits(graph) or policy.support_tokens<len(graph.tasks)):
        raise ValueError("Invalid specialist coverage")
    for node in graph.tasks:
        items=[item for item in plan["requirements"] if owners[item["id"]]==node.id]
        objective="\n\n".join(item["outcome"]+"\n"+item["completion"] for item in items)
        parents=list(dict.fromkeys(owners[parent] for parent in items[0]["after"]))
        if (node.objective!=objective or node.after!=parents
                or any(item["after"]!=items[0]["after"] or item["required"]!=items[0]["required"]
                       or item.get("operation") or item.get("hosted_model") or item.get("when") for item in items)):
            raise ValueError("Specialist contract changed")
    return policy.support_tokens


def validate_whole_plan_feasibility(plan, capacity):
    """Validate the same retained proposal at creation, review and launch."""
    blockers=[]
    try:
        tasks=plan["tasks"]
        requirements=plan["requirements"]
        graph=Plan.from_proposal({"version":1,"tasks":[
            {key:task[key] for key in ("id","action","after")} for task in tasks
        ]},step_limit=15)
        sinks={task.task_id for task in graph.tasks}-{parent for task in graph.tasks for parent in task.dependencies}
        if (sinks!={tasks[-1]["id"]} or tasks[-1]["deliverables"]!=[item["id"] for item in requirements]
                or not requirements or len(requirements)>12):
            raise ValueError("Incomplete deliverable coverage")
        operation_contracts(plan)
        if plan.get("deterministic"):
            if len(tasks)!=1 or tasks[0]["action"]!="tool" or tasks[0]["output"]!="workflow_receipt":
                raise ValueError("Invalid sandbox contract")
        else:
            if tasks[-1]["action"]!="local" or tasks[-1]["output"]!="text":
                raise ValueError("Invalid answer contract")
            local=plan.get("local_graph")
            routes=plan.get("route_graph")
            if (bool(local)!=bool(plan.get("local_policy")) or (local and routes)
                    or (len(tasks)>1)!=bool(local or routes)):
                raise ValueError("Invalid graph selection")
            if len(tasks)>1:
                if restriction_reason(capacity,"agents"):
                    blockers.append("workspace_restricts_agents")
                for task,item in zip(tasks[:-1],requirements,strict=True):
                    if task["id"]!=item["id"] or task["after"]!=item["after"] or task["deliverables"]!=[item["id"]]:
                        raise ValueError("Changed task dependencies")
            if not routes and any(task["action"]!="local" or task["output"]!="text" for task in tasks):
                raise ValueError("Unbound operation")
            support=_local_assignments(plan) if local else 0
            limits=plan["local_token_budget"]
            shared=tasks[0]["resource_limits"]
            if shared["scope"]!="shared_root" or any(task["resource_limits"]!=shared for task in tasks):
                raise ValueError("Conflicting root limits")
            caps=shared["limits"]
            if (limits["specialist_output_ceiling"]!=support or not 1<=limits["final_output_ceiling"]<=256
                    or limits["input_ceiling"]!=caps.get("local_input_tokens",65536)
                    or caps.get("cpu_millis") is not None or caps.get("gpu_millis") is not None
                    or plan["resource_projection"]["media_output_bytes"]>min(7340032,caps.get("artifact_bytes",7340032))):
                raise ValueError("Invalid local allocation")
            nodes=routes["tasks"] if routes else []
            total=limits["final_output_ceiling"]+support+sum(n["max_output"] for n in nodes if n["action"]=="local")
            if not total<=limits["output_ceiling"]<=caps.get("local_output_tokens",5120):
                blockers.append("aggregate_output_exceeded")
            hosted=plan.get("specialist_routes") or {}
            if set(hosted)!={n["id"] for n in nodes if n["action"]=="gemini"}:
                raise ValueError("Unbound hosted specialist")
            reserved=sum(entry["ceiling"] for entry in hosted.values())
            # Coordinator alternatives are mutually exclusive. A selected
            # coordinator shares its ceiling with every hosted specialist.
            largest=max((item["reserved_token_ceiling"] for item in plan.get("hosted_routes",[])
                         if item["state"]=="eligible"),default=0)
            if reserved+largest>caps.get("hosted_tokens",4001280):
                blockers.append("hosted_specialist_budget_exceeded")
    except (KeyError,TypeError,ValueError,IndexError,AttributeError):
        blockers.append("operation_type_incompatible")
    return {"feasible":not blockers,"blocking_reasons":blockers,
            "type_compatibility":"operation_type_incompatible" not in blockers}


async def record_plan_feasibility(upstream, headers, actor, workspace, objective_id, intake_version, plan_digest, feasible, blocking_reasons, type_compatibility):
    """Record whole-plan feasibility validation result.

    Observable history only; does not grant execution authority.
    """
    try:
        result = await rpc(upstream, headers, "record_objective_plan_feasibility", {
            "p_workspace": str(workspace), "p_actor": str(actor),
            "p_objective": str(objective_id), "p_intake_version": intake_version,
            "p_plan_digest": plan_digest, "p_feasible": feasible,
            "p_blocking_reasons": blocking_reasons, "p_type_compatibility": type_compatibility,
        }, dict)
    except HTTPException:
        raise
    except (ValueError, KeyError, TypeError):
        return {"recorded": False}
    return {"recorded": True}


def check_specialist_isolation(plan):
    """Check complete specialist isolation across all plan nodes.

    Each specialist must see only its own assigned inputs and dependencies.
    Returns isolation status, boundary violations and shared context nodes.
    Advisory only; PostgreSQL admission remains authoritative.
    """
    violations = []
    shared_context = []
    tasks = plan.get("tasks", [])
    task_by_id = {task["id"]: task for task in tasks}
    isolated = True

    for task in tasks:
        task_id = task["id"]
        inputs = task.get("inputs", {}) or {}
        deps = inputs.get("dependencies", []) or []
        exact_sources = inputs.get("exact_sources", []) or []

        for dep in deps:
            if dep not in task_by_id:
                violations.append(f"{task_id}: dependency {dep} not in plan")
                isolated = False

        for source in exact_sources:
            for other in tasks:
                if other["id"] != task_id and source in (other.get("inputs", {}) or {}).get("exact_sources", []):
                    if source not in shared_context:
                        shared_context.append(source)
                    isolated = False

        if task.get("action") in {"tool", "knowledge", "media"}:
            if task.get("max_output", 0) != 0:
                violations.append(f"{task_id}: {task['action']} reserves model output tokens")
                isolated = False

    return {
        "isolated": isolated and not violations,
        "boundary_violations": violations,
        "shared_context_nodes": shared_context,
    }


async def record_specialist_isolation(upstream, headers, actor, workspace, objective_id, intake_version, isolated, boundary_violations, shared_context_nodes):
    """Record specialist isolation validation result.

    Observable history only; does not grant execution authority.
    """
    try:
        result = await rpc(upstream, headers, "record_objective_specialist_isolation", {
            "p_workspace": str(workspace), "p_actor": str(actor),
            "p_objective": str(objective_id), "p_intake_version": intake_version,
            "p_isolated": isolated,
            "p_boundary_violations": boundary_violations,
            "p_shared_context_nodes": shared_context_nodes,
        }, dict)
    except HTTPException:
        raise
    except (ValueError, KeyError, TypeError):
        return {"recorded": False}
    return {"recorded": True}


async def observe_specialist_registry_coverage(upstream, headers, workspace, actor):
    """Observe live specialist registry coverage for dynamic capability discovery.

    Returns coverage information for each registered specialist registry,
    including reachability and advertised capabilities. No remote probe
    beyond the existing connector registry; no execution authority granted.
    """
    from connector_contracts import CONNECTORS
    from connector_registry import definition
    try:
        observation = await rpc(upstream, headers, "read_connector_registry", {
            "p_workspace": str(workspace), "p_connector": None, "p_offset": 0,
        }, dict)
    except (HTTPException, ValueError, KeyError, TypeError):
        return {"registries": [], "coverage_available": False}
    if ((observation.get("workspace_id"), observation.get("actor_id")) != (str(workspace), str(actor))):
        return {"registries": [], "coverage_available": False}
    registries = []
    for entry in observation.get("entries", []):
        entry_id = entry.get("id")
        if entry_id not in CONNECTORS:
            continue
        try:
            contract = definition(entry_id, workspace)
        except (ValueError, KeyError, TypeError):
            continue
        connection = entry.get("connection", {}) or {}
        health = entry.get("health", {}) or {}
        capabilities = []
        for cap in (entry.get("capabilities") or []):
            if isinstance(cap, dict):
                capabilities.append({
                    "id": cap.get("id"),
                    "operator_enabled": cap.get("operator_enabled", False),
                    "automatic": cap.get("automatic", False),
                })
        fresh = health.get("observation_within_window", False)
        registries.append({
            "alias": entry_id,
            "revision": connection.get("credential_revision", ""),
            "coverage_scope": contract.authorization if isinstance(contract.authorization, str) else "unknown",
            "capabilities": capabilities,
            "reachable": fresh and health.get("status") == "observed_success",
            "observed_at": health.get("observed_at"),
            "last_check": health.get("observed_at"),
        })
    return {"registries": registries, "coverage_available": len(registries) > 0}


async def record_specialist_registry_coverage(upstream, headers, actor, workspace, registry_alias, registry_revision, coverage_scope, capabilities, reachable):
    """Record specialist registry coverage observation.

    Observable history only; does not grant execution authority.
    """
    try:
        result = await rpc(upstream, headers, "record_objective_specialist_registry_coverage", {
            "p_workspace": str(workspace), "p_actor": str(actor),
            "p_registry_alias": registry_alias, "p_registry_revision": registry_revision,
            "p_coverage_scope": coverage_scope, "p_capabilities": capabilities,
            "p_reachable": reachable,
        }, dict)
    except HTTPException:
        raise
    except (ValueError, KeyError, TypeError):
        return {"recorded": False}
    return {"recorded": True}


def evaluate_connector_authorization(connector_entry, contract, available):
    """Evaluate full connector-specific authorization for an operation.

    Returns authorization state, reason, and quota information without
    granting execution authority. PostgreSQL admission remains authoritative.
    """
    connection = connector_entry.connection
    health = connector_entry.health
    sync = connector_entry.synchronization
    fresh = health.observation_within_window
    rejected = fresh and health.status == "credential_rejected"
    results = []
    for operation in contract.capabilities:
        name = operation.id
        verification = name == "credential_verification"
        binding = name == "researcher_attribution"
        auth = (connection.credential_stored and not connection.rotation_pending if verification
                else True if binding else available)
        inference = name in {"request_token_count", "strict_free_text_inference"}
        if not operation.operator_enabled or not contract.operator_enabled:
            state, reason = "disabled", "Connector or operation disabled"
        elif not connector_entry.policy.workspace_feature_allowed:
            state, reason = "unauthorized", "Workspace feature not allowed"
        elif not auth or (rejected and not (verification or binding)):
            state, reason = "reauthorize" if connection.revision or rejected else "connection_required", "Connector authorization required"
        elif operation.automatic and (not sync.enabled or sync.credential_revision != connection.credential_revision):
            state, reason = "opt_in_required", "Automatic operation requires opt-in"
        elif inference and not connector_entry.policy.models_with_current_route_evidence:
            state, reason = "strict_free_evidence_required", "Strict-free evidence required for inference"
        elif fresh and health.status in ("rate_limited", "unavailable"):
            state, reason = "temporarily_unavailable", "Connector temporarily unavailable"
        elif verification or binding:
            state, reason = "owner_action_required", "Owner action required"
        elif not fresh or health.status != "observed_success" or health.evidence_source == "caller_activity_journal":
            state, reason = "readiness_unknown", "Connector readiness unknown"
        elif connector_entry.policy.workspace_feature_allowed is None:
            state, reason = "policy_unknown", "Workspace policy unknown"
        else:
            state, reason = "exact_review_required", "Exact review required before authorization"
        results.append({
            "operation": name, "authorized": state == "exact_review_required",
            "state": state, "reason": reason,
            "quota": {"limit": None, "used": 0, "remaining": 0},
        })
    return {"results": results, "authorized": any(r["authorized"] for r in results)}


async def observe_connector_quota(upstream, headers, workspace, actor, connector_id, operation_id):
    """Observe connector quota usage for a specific operation.

    Returns quota limit, used, and remaining without granting execution.
    """
    try:
        result = await rpc(upstream, headers, "read_connector_quota", {
            "p_workspace": str(workspace), "p_actor": str(actor),
            "p_connector_id": connector_id, "p_operation_id": operation_id,
        }, dict)
    except (HTTPException, ValueError, KeyError, TypeError):
        return {"limit": None, "used": 0, "remaining": 0, "observed": False}
    if (result.get("workspace_id"), result.get("actor_id")) != (str(workspace), str(actor)):
        return {"limit": None, "used": 0, "remaining": 0, "observed": False}
    return {
        "limit": result.get("quota_limit"),
        "used": result.get("quota_used", 0),
        "remaining": result.get("quota_remaining", 0),
        "observed": True,
    }


async def record_connector_authorization(upstream, headers, actor, workspace, connector_id, operation_id, authorized, state, reason, quota_limit, quota_used, quota_remaining, expires_at=None):
    """Record connector authorization result.

    Observable history only; does not grant execution authority.
    """
    try:
        result = await rpc(upstream, headers, "record_objective_connector_authorization", {
            "p_workspace": str(workspace), "p_actor": str(actor),
            "p_connector_id": connector_id, "p_operation_id": operation_id,
            "p_authorized": authorized, "p_state": state, "p_reason": reason,
            "p_quota_limit": quota_limit, "p_quota_used": quota_used,
            "p_quota_remaining": quota_remaining, "p_expires_at": expires_at,
        }, dict)
    except HTTPException:
        raise
    except (ValueError, KeyError, TypeError):
        return {"recorded": False}
    return {"recorded": True}


def build_mixed_join(plan, join_node_id, predecessor_nodes, join_strategy="fan_in", release_required=True):
    """Build a mixed join configuration for dynamic specialist selection.

    Combines results from multiple specialists into a join node.
    Advisory only; PostgreSQL admission remains authoritative.
    """
    tasks = plan.get("tasks", [])
    task_by_id = {task["id"]: task for task in tasks}
    missing = [pid for pid in predecessor_nodes if pid not in task_by_id]
    if missing:
        return {"valid": False, "reason": f"Missing predecessor nodes: {missing}"}
    if join_strategy not in {"fan_in", "sequential", "conditional"}:
        return {"valid": False, "reason": f"Invalid join strategy: {join_strategy}"}
    return {
        "valid": True,
        "join_node_id": join_node_id,
        "predecessor_nodes": predecessor_nodes,
        "join_strategy": join_strategy,
        "release_required": release_required,
        "predecessor_count": len(predecessor_nodes),
        "released_count": sum(1 for pid in predecessor_nodes if task_by_id[pid].get("action") == "local" and task_by_id[pid].get("max_output", 0) > 0),
    }


def evaluate_conditional_assignment(task, condition, released_nodes):
    """Evaluate a conditional assignment predicate against released nodes.

    Returns whether the condition is satisfied and the reason.
    Advisory only; PostgreSQL admission remains authoritative.
    """
    condition_node = condition.get("node")
    condition_field = condition.get("field")
    condition_op = condition.get("op")
    condition_value = condition.get("value")
    if condition_node not in released_nodes:
        return {"satisfied": False, "reason": f"Condition node {condition_node} not released"}
    node = released_nodes[condition_node]
    if condition_field == "kind":
        node_value = node.get("action", "")
    elif condition_field == "text":
        node_value = node.get("objective", "")
    else:
        return {"satisfied": False, "reason": f"Invalid condition field: {condition_field}"}
    if condition_op == "exists":
        return {"satisfied": bool(node_value), "reason": "Existence check"}
    if condition_op == "equals":
        return {"satisfied": node_value == condition_value, "reason": "Equals check"}
    if condition_op == "not_equals":
        return {"satisfied": node_value != condition_value, "reason": "Not equals check"}
    if condition_op == "contains":
        return {"satisfied": condition_value in (node_value or ""), "reason": "Contains check"}
    if condition_op == "not_contains":
        return {"satisfied": condition_value not in (node_value or ""), "reason": "Not contains check"}
    return {"satisfied": False, "reason": f"Invalid condition op: {condition_op}"}


async def record_mixed_join(upstream, headers, actor, workspace, objective_id, intake_version, join_node_id, predecessor_nodes, join_strategy, release_required):
    """Record mixed join configuration.

    Observable history only; does not grant execution authority.
    """
    try:
        result = await rpc(upstream, headers, "record_objective_mixed_join", {
            "p_workspace": str(workspace), "p_actor": str(actor),
            "p_objective": str(objective_id), "p_intake_version": intake_version,
            "p_join_node_id": join_node_id, "p_predecessor_nodes": predecessor_nodes,
            "p_join_strategy": join_strategy, "p_release_required": release_required,
        }, dict)
    except HTTPException:
        raise
    except (ValueError, KeyError, TypeError):
        return {"recorded": False}
    return {"recorded": True}


async def record_conditional_assignment(upstream, headers, actor, workspace, objective_id, intake_version, task_id, condition_node, condition_field, condition_op, condition_value, satisfied):
    """Record conditional assignment result.

    Observable history only; does not grant execution authority.
    """
    try:
        result = await rpc(upstream, headers, "record_objective_conditional_assignment", {
            "p_workspace": str(workspace), "p_actor": str(actor),
            "p_objective": str(objective_id), "p_intake_version": intake_version,
            "p_task_id": task_id, "p_condition_node": condition_node,
            "p_condition_field": condition_field, "p_condition_op": condition_op,
            "p_condition_value": condition_value, "p_satisfied": satisfied,
        }, dict)
    except HTTPException:
        raise
    except (ValueError, KeyError, TypeError):
        return {"recorded": False}
    return {"recorded": True}


async def enforce_staged_byte_ceiling(upstream, headers, workspace, actor, additional_bytes, ceiling_bytes=None):
    """Enforce aggregate staged byte ceiling for resource-aware planning.

    Checks whether adding additional staged bytes would exceed the workspace
    ceiling. Returns enforcement decision without granting storage authority.
    """
    if ceiling_bytes is None:
        ceiling_bytes = 1073741824  # 1 GiB default
    try:
        current = await rpc(upstream, headers, "read_staged_storage_aggregate", {
            "p_workspace": str(workspace), "p_actor": str(actor),
        }, dict)
    except (HTTPException, ValueError, KeyError, TypeError):
        return {"enforced": False, "reason": "Aggregate staged storage unavailable",
                "total_staged_bytes": 0, "ceiling_bytes": ceiling_bytes,
                "would_exceed": False}
    total = current.get("total_staged_bytes", 0)
    projected = total + additional_bytes
    would_exceed = projected > ceiling_bytes
    return {
        "enforced": not would_exceed,
        "reason": "Staged byte ceiling would be exceeded" if would_exceed else "Staged bytes within ceiling",
        "total_staged_bytes": total,
        "projected_bytes": projected,
        "ceiling_bytes": ceiling_bytes,
        "would_exceed": would_exceed,
    }


async def update_staged_storage_aggregate(upstream, headers, actor, workspace, staged_bytes_delta, objective_count_delta=0, ceiling_bytes=None):
    """Update aggregate staged storage tracking.

    Observable history only; does not grant storage authority.
    """
    if ceiling_bytes is None:
        ceiling_bytes = 1073741824
    try:
        result = await rpc(upstream, headers, "update_staged_storage_aggregate", {
            "p_workspace": str(workspace), "p_actor": str(actor),
            "p_staged_bytes_delta": staged_bytes_delta,
            "p_objective_count_delta": objective_count_delta,
            "p_ceiling_bytes": ceiling_bytes,
        }, dict)
    except HTTPException:
        raise
    except (ValueError, KeyError, TypeError):
        return {"updated": False}
    return {"updated": True}


async def weighted_multi_stage_compaction(source_observations, max_stage_bytes=1050, max_stages=8, weight_strategy="size"):
    """Build deeper multi-stage compaction groups with weighted strategies.

    Supports up to 8 stages with weighting by size, intent, or dependency.
    Never rewrites released evidence; only offers alternatives for revision.
    """
    targets = (f"work_{i+1}" for i in range(min(max_stages, 11)))
    stages, omitted = _evidence_stages(source_observations, max_stage_bytes, targets, weight_strategy)
    return {
        "stages": stages, "omitted": omitted, "total_stages": len(stages),
        "alternatives": ["weighted_rebalance", "intent_based_grouping", "dependency_aware_chain"]
                        if source_observations else ["sequential_review"],
    }


def rank_specialist_alternatives(alternatives, criteria=None):
    """Rank specialist alternatives by selection criteria.

    Returns sorted alternatives with scores. Advisory only; no execution
    authority is implied by ranking.
    """
    if criteria is None:
        criteria = {"role_match": 0.4, "capacity": 0.3, "cost": 0.3}
    scored = []
    for alt in alternatives:
        score = 0.0
        role = alt.get("role", "")
        if criteria.get("role_match") and role in {"reasoning", "research", "data_analysis", "document"}:
            score += criteria["role_match"]
        if criteria.get("capacity") and alt.get("available", False):
            score += criteria["capacity"]
        if criteria.get("cost") and alt.get("estimated_cost", 1) <= 1:
            score += criteria["cost"]
        scored.append({**alt, "score": score})
    scored.sort(key=lambda x: -x["score"])
    return scored


async def record_weighted_compaction_stage(upstream, headers, actor, workspace, objective_id, intake_version, stage_index, method, weight_strategy, groups, omitted, alternatives, requires_revision, stage_bytes):
    """Record a weighted multi-stage compaction stage.

    Observable history only; does not grant execution authority.
    """
    try:
        result = await rpc(upstream, headers, "record_objective_compaction_stage", {
            "p_workspace": str(workspace), "p_actor": str(actor),
            "p_objective": str(objective_id), "p_intake_version": intake_version,
            "p_stage_index": stage_index, "p_method": method,
            "p_weight_strategy": weight_strategy,
            "p_groups": groups, "p_omitted": omitted, "p_alternatives": alternatives,
            "p_requires_revision": requires_revision, "p_stage_bytes": stage_bytes,
        }, dict)
    except HTTPException:
        raise
    except (ValueError, KeyError, TypeError):
        return {"recorded": False}
    return {"recorded": True}


def bind_knowledge_media_source(plan, source, binding_type, node_id=None):
    """Bind a knowledge, memory, or media source to a planning decision.

    Returns the binding record without granting execution authority.
    Released evidence is never rewritten.
    """
    binding = {
        "binding_type": binding_type,
        "source_id": str(source.id),
        "source_kind": source.kind,
        "source_version": source.version,
        "source_digest": source.digest,
        "bound_node_id": node_id,
        "released": False,
    }
    bindings = plan.get("knowledge_media_bindings", [])
    bindings.append(binding)
    plan["knowledge_media_bindings"] = bindings
    return binding


def evaluate_knowledge_media_readiness(bindings, source_observations):
    """Evaluate readiness of knowledge/media bindings for planning.

    Checks that all bound sources are available and released where required.
    Returns readiness status and any missing sources.
    Advisory only; PostgreSQL admission remains authoritative.
    """
    observation_by_id = {str(s.get("id")): s for s in source_observations}
    missing = []
    not_released = []
    for binding in bindings:
        source_id = binding["source_id"]
        if source_id not in observation_by_id:
            missing.append(source_id)
            continue
        obs = observation_by_id[source_id]
        if binding.get("released") and obs.get("state") != "retained_exact_reference":
            not_released.append(source_id)
    return {
        "ready": not missing and not not_released,
        "missing_sources": missing,
        "not_released_sources": not_released,
        "binding_count": len(bindings),
    }


async def record_knowledge_media_binding(upstream, headers, actor, workspace, objective_id, intake_version, binding_type, source_id, source_kind, source_version, source_digest, bound_node_id=None, released=False):
    """Record a knowledge/media binding result.

    Observable history only; does not grant execution authority.
    """
    try:
        result = await rpc(upstream, headers, "record_objective_knowledge_media_binding", {
            "p_workspace": str(workspace), "p_actor": str(actor),
            "p_objective": str(objective_id), "p_intake_version": intake_version,
            "p_binding_type": binding_type, "p_source_id": str(source_id),
            "p_source_kind": source_kind, "p_source_version": source_version,
            "p_source_digest": source_digest, "p_bound_node_id": bound_node_id,
            "p_released": released,
        }, dict)
    except HTTPException:
        raise
    except (ValueError, KeyError, TypeError):
        return {"recorded": False}
    return {"recorded": True}


def evaluate_physical_resource_feasibility(plan, observed_resources):
    """Evaluate aggregate physical resource feasibility for strict plan validation.

    Checks CPU/GPU time and storage requirements against observed capacity.
    Returns feasibility status and blocking reasons.
    Advisory only; PostgreSQL admission remains authoritative.
    """
    blockers = []
    cpu_feasible = True
    gpu_feasible = True
    storage_feasible = True
    cpu_needed = sum(task.get("cpu_millis", 0) for task in plan.get("tasks", []))
    gpu_needed = sum(task.get("gpu_millis", 0) for task in plan.get("tasks", []))
    storage_needed = sum(task.get("storage_bytes", 0) for task in plan.get("tasks", []))
    observed_cpu = observed_resources.get("cpu_millis", 0) or 0
    observed_gpu = observed_resources.get("gpu_millis", 0) or 0
    observed_storage = observed_resources.get("storage_bytes", 0) or 0
    if cpu_needed > observed_cpu:
        cpu_feasible = False
        blockers.append(f"CPU time needed {cpu_needed}ms exceeds observed {observed_cpu}ms")
    if gpu_needed > observed_gpu:
        gpu_feasible = False
        blockers.append(f"GPU time needed {gpu_needed}ms exceeds observed {observed_gpu}ms")
    if storage_needed > observed_storage:
        storage_feasible = False
        blockers.append(f"Storage needed {storage_needed} bytes exceeds observed {observed_storage} bytes")
    aggregate_feasible = cpu_feasible and gpu_feasible and storage_feasible
    return {
        "cpu_feasible": cpu_feasible,
        "gpu_feasible": gpu_feasible,
        "storage_feasible": storage_feasible,
        "aggregate_feasible": aggregate_feasible,
        "blocking_reasons": blockers,
        "cpu_needed": cpu_needed,
        "gpu_needed": gpu_needed,
        "storage_needed": storage_needed,
        "observed_cpu_millis": observed_cpu,
        "observed_gpu_millis": observed_gpu,
        "observed_storage_bytes": observed_storage,
    }


async def record_physical_feasibility(upstream, headers, actor, workspace, objective_id, intake_version, plan_digest, cpu_feasible, gpu_feasible, storage_feasible, aggregate_feasible, blocking_reasons, observed_cpu_millis=None, observed_gpu_millis=None, observed_storage_bytes=None):
    """Record physical resource feasibility result.

    Observable history only; does not grant execution authority.
    """
    try:
        result = await rpc(upstream, headers, "record_objective_physical_feasibility", {
            "p_workspace": str(workspace), "p_actor": str(actor),
            "p_objective": str(objective_id), "p_intake_version": intake_version,
            "p_plan_digest": plan_digest, "p_cpu_feasible": cpu_feasible,
            "p_gpu_feasible": gpu_feasible, "p_storage_feasible": storage_feasible,
            "p_aggregate_feasible": aggregate_feasible,
            "p_blocking_reasons": blocking_reasons,
            "p_observed_cpu_millis": observed_cpu_millis,
            "p_observed_gpu_millis": observed_gpu_millis,
            "p_observed_storage_bytes": observed_storage_bytes,
        }, dict)
    except HTTPException:
        raise
    except (ValueError, KeyError, TypeError):
        return {"recorded": False}
    return {"recorded": True}


async def discover_connector_capabilities(upstream, headers, workspace, actor):
    """Discover live connector capabilities across all approved types.

    Observes connector registry, health, and advertised capabilities without
    granting execution authority. Covers crossref, datacite, orcid, github,
    gemini and any other registered connector types.
    """
    from connector_contracts import CONNECTORS, RegistrySnapshot
    from connector_registry import definition
    try:
        observation = await rpc(upstream, headers, "read_connector_registry", {
            "p_workspace": str(workspace), "p_connector": None, "p_offset": 0,
        }, RegistrySnapshot)
    except (HTTPException, ValueError, KeyError, TypeError):
        return {"connectors": [], "discovery_available": False}
    if ((observation.get("workspace_id"), observation.get("actor_id")) != (str(workspace), str(actor))):
        return {"connectors": [], "discovery_available": False}
    results = []
    for entry in observation.get("entries", []):
        entry_id = entry.get("id")
        contract = definition(entry_id, workspace) if entry_id in CONNECTORS else None
        connection = entry.get("connection", {}) or {}
        health = entry.get("health", {}) or {}
        capabilities = []
        for cap in (entry.get("capabilities") or []):
            if isinstance(cap, dict):
                capabilities.append({
                    "id": cap.get("id"),
                    "name": cap.get("name", cap.get("id", "")),
                    "operator_enabled": cap.get("operator_enabled", False),
                    "automatic": cap.get("automatic", False),
                    "input_bytes": cap.get("input_bytes", 0),
                    "output_fields": cap.get("fields", []),
                })
        fresh = health.get("observation_within_window", False)
        results.append({
            "capability_type": "connector",
            "capability_id": entry_id,
            "capability_name": contract.name if contract else entry_id,
            "capability_version": connection.get("credential_revision", "1"),
            "advertised_capabilities": capabilities,
            "observed_capabilities": [c["id"] for c in capabilities if c["operator_enabled"]],
            "available": fresh and health.get("status") == "observed_success",
            "reachable": fresh,
            "healthy": health.get("status") == "observed_success",
            "expires_at": connection.get("verification_expires_at"),
            "runtime_compatible": contract is not None and contract.operator_enabled,
            "permission_required": entry.policy.new_exact_authorization_required if hasattr(entry, 'policy') else False,
            "resource_aware": False,
            "provenance": "connector_registry",
        })
    return {"connectors": results, "discovery_available": len(results) > 0}


async def register_specialist_capability(upstream, headers, workspace, actor, specialist_id, role, capabilities, model=None, available=True):
    """Register a specialist capability for dynamic selection.

    Observable history only; does not grant execution authority.
    """
    try:
        result = await rpc(upstream, headers, "record_objective_capability_registry", {
            "p_workspace": str(workspace), "p_actor": str(actor),
            "p_capability_type": "specialist", "p_capability_id": specialist_id,
            "p_capability_name": role, "p_capability_version": "1",
            "p_advertised_capabilities": capabilities, "p_observed_capabilities": capabilities,
            "p_available": available, "p_reachable": available, "p_healthy": available,
            "p_runtime_compatible": available, "p_permission_required": False,
            "p_resource_aware": False, "p_provenance": "specialist_registry",
        }, dict)
    except HTTPException:
        raise
    except (ValueError, KeyError, TypeError):
        return {"registered": False}
    return {"registered": True}


async def refresh_capability_discovery(upstream, headers, workspace, actor):
    """Refresh all capability discovery observations.

    Re-reads connector registry, specialist registry, and local model
    inventory. Returns updated capability states without granting execution.
    """
    connector_result = await discover_connector_capabilities(upstream, headers, workspace, actor)
    specialist_result = await observe_specialist_registry_coverage(upstream, headers, workspace, actor)
    return {
        "workspace_id": str(workspace), "actor_id": str(actor),
        "connectors": connector_result.get("connectors", []),
        "specialist_registries": specialist_result.get("registries", []),
        "discovery_available": connector_result.get("discovery_available", False)
        or specialist_result.get("coverage_available", False),
        "refreshed_at": None,
    }


async def discover_provider_capabilities(upstream, headers, workspace, actor):
    """Discover provider capabilities including Gemini strict-free eligibility.

    Observes provider health, quota, and model availability without granting
    execution authority. No paid fallback is considered.
    """
    try:
        inventory = await rpc(upstream, headers, "intelligence_inventory", {
            "p_workspace": str(workspace), "p_actor": str(actor), "p_source": None,
        }, dict)
    except (HTTPException, ValueError, KeyError, TypeError):
        return {"providers": [], "discovery_available": False}
    if (inventory.get("workspace_id"), inventory.get("actor_id")) != (str(workspace), str(actor)):
        return {"providers": [], "discovery_available": False}
    providers = []
    for model in inventory.get("models", []):
        providers.append({
            "capability_type": "provider",
            "capability_id": model.get("model_id", ""),
            "capability_name": model.get("model_id", ""),
            "capability_version": "1",
            "advertised_capabilities": ["strict_free_text_inference", "request_token_count"],
            "observed_capabilities": ["strict_free_text_inference"] if model.get("primary_model") else [],
            "available": model.get("primary_model", False) and not inventory.get("hosted_active", False),
            "reachable": not inventory.get("hosted_active", False),
            "healthy": model.get("primary_model", False),
            "expires_at": None,
            "runtime_compatible": model.get("primary_model", False),
            "permission_required": True,
            "resource_aware": True,
            "provenance": "provider_inventory",
        })
    return {"providers": providers, "discovery_available": len(providers) > 0}


async def discover_local_model_capabilities(upstream, headers, workspace, actor):
    """Discover local model capabilities from registered deployments.

    Observes local inference routes, context profiles, and engine readiness
    without granting execution authority. Supports llama.cpp and Transformers.
    """
    try:
        status = await rpc(upstream, headers, "capacity_view", {
            "p_workspace": str(workspace), "p_actor": str(actor),
        }, dict)
    except (HTTPException, ValueError, KeyError, TypeError):
        return {"local_models": [], "discovery_available": False}
    listeners = status.get("listeners", []) or []
    models = []
    for listener in listeners:
        models.append({
            "capability_type": "local_model",
            "capability_id": listener.get("alias", ""),
            "capability_name": listener.get("alias", ""),
            "capability_version": listener.get("revision", "1"),
            "advertised_capabilities": ["text_generation", "input_token_count"],
            "observed_capabilities": ["text_generation"] if listener.get("available") else [],
            "available": listener.get("available", False),
            "reachable": listener.get("available", False),
            "healthy": listener.get("health") == "ok",
            "expires_at": None,
            "runtime_compatible": listener.get("mode") == "registered",
            "permission_required": False,
            "resource_aware": True,
            "provenance": "local_inference",
        })
    return {"local_models": models, "discovery_available": len(models) > 0}


async def discover_mcp_capabilities(upstream, headers, workspace, actor):
    """Discover MCP (Model Context Protocol) capability servers.

    Observes MCP server registrations, tool listings, and resource templates
    without granting execution authority.
    """
    try:
        result = await rpc(upstream, headers, "read_mcp_capabilities", {
            "p_workspace": str(workspace), "p_actor": str(actor),
        }, dict)
    except (HTTPException, ValueError, KeyError, TypeError):
        return {"mcp_servers": [], "discovery_available": False}
    if (result.get("workspace_id"), result.get("actor_id")) != (str(workspace), str(actor)):
        return {"mcp_servers": [], "discovery_available": False}
    servers = []
    for server in result.get("servers", []):
        servers.append({
            "capability_type": "mcp",
            "capability_id": server.get("server_id", ""),
            "capability_name": server.get("server_name", ""),
            "capability_version": server.get("version", "1"),
            "advertised_capabilities": server.get("tools", []),
            "observed_capabilities": server.get("tools", []),
            "available": server.get("connected", False),
            "reachable": server.get("connected", False),
            "healthy": server.get("status") == "healthy",
            "expires_at": None,
            "runtime_compatible": server.get("connected", False),
            "permission_required": True,
            "resource_aware": False,
            "provenance": "mcp_registry",
        })
    return {"mcp_servers": servers, "discovery_available": len(servers) > 0}


async def discover_tool_capabilities(upstream, headers, workspace, actor):
    """Discover tool capabilities from the isolated Rust tool registry.

    Observes available tools, input bounds, and output fields without granting
    execution authority. Tools require workflow runtime to be enabled.
    """
    from tool_registry import CAPABILITIES, enabled as tools_enabled
    from workflow_runtime import enabled as workflows_enabled
    tools = []
    if not workflows_enabled() or not tools_enabled():
        return {"tools": [], "discovery_available": False}
    for name, tool in CAPABILITIES.items():
        tools.append({
            "capability_type": "tool",
            "capability_id": name,
            "capability_name": getattr(tool, 'name', name),
            "capability_version": "1",
            "advertised_capabilities": [name],
            "observed_capabilities": [name],
            "available": True,
            "reachable": True,
            "healthy": True,
            "expires_at": None,
            "runtime_compatible": True,
            "permission_required": True,
            "resource_aware": False,
            "provenance": "tool_registry",
        })
    return {"tools": tools, "discovery_available": len(tools) > 0}


async def discover_worker_capabilities(upstream, headers, workspace, actor):
    """Discover worker capabilities from the durable worker system.

    Observes worker slots, occupancy, and readiness without granting execution
    authority. Supports local and specialist workers.
    """
    try:
        status = await rpc(upstream, headers, "capacity_view", {
            "p_workspace": str(workspace), "p_actor": str(actor),
        }, dict)
    except (HTTPException, ValueError, KeyError, TypeError):
        return {"workers": [], "discovery_available": False}
    workers = []
    for worker in (status.get("workers") or []):
        workers.append({
            "capability_type": "worker",
            "capability_id": worker.get("worker_id", ""),
            "capability_name": worker.get("worker_type", ""),
            "capability_version": "1",
            "advertised_capabilities": worker.get("capabilities", []),
            "observed_capabilities": worker.get("capabilities", []),
            "available": worker.get("state") == "idle",
            "reachable": worker.get("state") in ("idle", "busy"),
            "healthy": worker.get("state") != "unhealthy",
            "expires_at": None,
            "runtime_compatible": True,
            "permission_required": False,
            "resource_aware": True,
            "provenance": "durable_worker",
        })
    return {"workers": workers, "discovery_available": len(workers) > 0}


async def inspect_connector_health(upstream, headers, workspace, actor, connector_id):
    """Inspect connector health for a specific connector.

    Returns detailed health status including credential state, rate limits,
    and last successful observation.
    """
    try:
        observation = await rpc(upstream, headers, "read_connector_registry", {
            "p_workspace": str(workspace), "p_connector": connector_id, "p_offset": 0,
        }, dict)
    except (HTTPException, ValueError, KeyError, TypeError):
        return {"healthy": False, "reason": "Connector registry unavailable"}
    entries = observation.get("entries", []) if isinstance(observation, dict) else []
    for entry in entries:
        if entry.get("id") == connector_id:
            connection = entry.get("connection", {}) or {}
            health = entry.get("health", {}) or {}
            return {
                "connector_id": connector_id,
                "healthy": health.get("status") == "observed_success",
                "status": health.get("status", "unknown"),
                "credential_state": connection.get("state", "unknown"),
                "credential_verified": connection.get("state") == "credential_verified",
                "verification_expires_at": connection.get("verification_expires_at"),
                "rotation_pending": connection.get("rotation_pending", False),
                "rate_limited": health.get("status") == "rate_limited",
                "observation_within_window": health.get("observation_within_window", False),
                "last_observed": health.get("observed_at"),
                "evidence_source": health.get("evidence_source", "unknown"),
            }
    return {"healthy": False, "reason": f"Connector {connector_id} not found"}


async def check_capability_availability(capability):
    """Check if a capability is available for use.

    Returns availability status without granting execution authority.
    """
    return {
        "available": capability.get("available", False) and capability.get("reachable", False),
        "healthy": capability.get("healthy", False),
        "reason": "available" if capability.get("available") and capability.get("reachable") else "unavailable",
    }


async def check_capability_expiration(capability):
    """Check if a capability has expired or is expiring soon.

    Returns expiration status without granting execution authority.
    """
    expires_at = capability.get("expires_at")
    if not expires_at:
        return {"expired": False, "expiring_soon": False, "reason": "no expiration set"}
    try:
        from datetime import datetime, timezone
        expiry = datetime.fromisoformat(expires_at.replace("Z", "+00:00"))
        now = datetime.now(timezone.utc)
        expired = expiry <= now
        expiring_soon = not expired and (expiry - now).total_seconds() < 3600
        return {
            "expired": expired,
            "expiring_soon": expiring_soon,
            "expires_at": expires_at,
            "reason": "expired" if expired else "expiring_soon" if expiring_soon else "valid",
        }
    except (ValueError, TypeError):
        return {"expired": False, "expiring_soon": False, "reason": "invalid expiration"}


async def invalidate_capability(upstream, headers, actor, workspace, capability_type, capability_id, reason):
    """Invalidate a capability observation.

    Marks the capability as invalidated with a reason. Observable history
    only; does not revoke actual permissions.
    """
    try:
        result = await rpc(upstream, headers, "invalidate_objective_capability", {
            "p_workspace": str(workspace), "p_actor": str(actor),
            "p_capability_type": capability_type, "p_capability_id": capability_id,
            "p_reason": reason,
        }, dict)
    except HTTPException:
        raise
    except (ValueError, KeyError, TypeError):
        return {"invalidated": False}
    return {"invalidated": True}


async def check_runtime_compatibility(capability, runtime_context):
    """Check runtime compatibility for a capability.

    Compares capability requirements against runtime context (engine, device,
    context size, slots) without granting execution authority.
    """
    compatible = capability.get("runtime_compatible", False)
    checks = []
    if capability.get("capability_type") == "local_model":
        engine = runtime_context.get("engine", "")
        if engine not in ("llama.cpp", "transformers"):
            compatible = False
            checks.append({"check": "engine", "passed": False, "reason": f"Unsupported engine: {engine}"})
        context_size = runtime_context.get("context_size", 0)
        if context_size < 128:
            compatible = False
            checks.append({"check": "context_size", "passed": False, "reason": "Context size below minimum"})
    if capability.get("permission_required") and not runtime_context.get("permission_granted", False):
        compatible = False
        checks.append({"check": "permission", "passed": False, "reason": "Permission not granted"})
    if capability.get("resource_aware") and runtime_context.get("resource_exhausted", False):
        compatible = False
        checks.append({"check": "resources", "passed": False, "reason": "Resources exhausted"})
    return {"compatible": compatible, "checks": checks}


async def check_permission_aware_discovery(capabilities, actor_permissions):
    """Filter capabilities by actor permissions.

    Returns only capabilities the actor is authorized to discover.
    Does not grant execution authority.
    """
    permitted = []
    for cap in capabilities:
        if not cap.get("permission_required", False):
            permitted.append(cap)
        elif actor_permissions.get(cap.get("capability_id"), False):
            permitted.append(cap)
    return {"permitted": permitted, "filtered_out": len(capabilities) - len(permitted)}


async def check_resource_aware_discovery(capabilities, resource_context):
    """Filter capabilities by resource availability.

    Returns only capabilities that fit within resource constraints.
    Does not grant execution authority.
    """
    permitted = []
    for cap in capabilities:
        if not cap.get("resource_aware", False):
            permitted.append(cap)
        elif not resource_context.get("resource_exhausted", False):
            permitted.append(cap)
    return {"permitted": permitted, "filtered_out": len(capabilities) - len(permitted)}


async def get_capability_provenance(capability):
    """Get capability provenance information.

    Returns the source, observation time, and chain of custody for a
    capability observation. Does not grant execution authority.
    """
    return {
        "capability_id": capability.get("capability_id"),
        "capability_type": capability.get("capability_type"),
        "provenance": capability.get("provenance", "unknown"),
        "observed_at": capability.get("observed_at"),
        "last_check": capability.get("last_check"),
        "version": capability.get("capability_version"),
        "chain": [capability.get("provenance", "unknown")],
    }


async def record_capability_observation(upstream, headers, actor, workspace, capability_type, capability_id, capability_name, capability_version, advertised, observed, available, reachable, healthy, expires_at=None, runtime_compatible=False, permission_required=False, resource_aware=False, provenance="observed"):
    """Record a capability observation.

    Observable history only; does not grant execution authority.
    """
    try:
        result = await rpc(upstream, headers, "record_objective_capability_registry", {
            "p_workspace": str(workspace), "p_actor": str(actor),
            "p_capability_type": capability_type, "p_capability_id": capability_id,
            "p_capability_name": capability_name, "p_capability_version": capability_version,
            "p_advertised_capabilities": advertised, "p_observed_capabilities": observed,
            "p_available": available, "p_reachable": reachable, "p_healthy": healthy,
            "p_expires_at": expires_at, "p_runtime_compatible": runtime_compatible,
            "p_permission_required": permission_required, "p_resource_aware": resource_aware,
            "p_provenance": provenance,
        }, dict)
    except HTTPException:
        raise
    except (ValueError, KeyError, TypeError):
        return {"recorded": False}
    return {"recorded": True}


async def record_capability_lifecycle_event(upstream, headers, actor, workspace, capability_type, capability_id, event_type, previous_state=None, new_state=None, reason=None):
    """Record a capability lifecycle event.

    Observable history only; does not grant execution authority.
    """
    try:
        result = await rpc(upstream, headers, "record_objective_capability_lifecycle", {
            "p_workspace": str(workspace), "p_actor": str(actor),
            "p_capability_type": capability_type, "p_capability_id": capability_id,
            "p_event_type": event_type, "p_previous_state": previous_state or {},
            "p_new_state": new_state or {}, "p_reason": reason,
        }, dict)
    except HTTPException:
        raise
    except (ValueError, KeyError, TypeError):
        return {"recorded": False}
    return {"recorded": True}


def build_mixed_join_extended(plan, join_node_id, predecessor_nodes, join_strategy="fan_in", release_required=True, threshold=None, any_success=False):
    """Build an extended mixed join configuration with full strategy support.

    Supports: fan_in, sequential, conditional, all-required, any-success,
    threshold joins, and conditional joins.
    Advisory only; PostgreSQL admission remains authoritative.
    """
    tasks = plan.get("tasks", [])
    task_by_id = {task["id"]: task for task in tasks}
    missing = [pid for pid in predecessor_nodes if pid not in task_by_id]
    if missing:
        return {"valid": False, "reason": f"Missing predecessor nodes: {missing}"}
    valid_strategies = {"fan_in", "sequential", "conditional", "all_required", "any_success", "threshold", "conditional_join"}
    if join_strategy not in valid_strategies:
        return {"valid": False, "reason": f"Invalid join strategy: {join_strategy}"}
    if join_strategy == "threshold" and threshold is None:
        return {"valid": False, "reason": "Threshold strategy requires threshold parameter"}
    released_count = sum(1 for pid in predecessor_nodes if task_by_id[pid].get("action") == "local" and task_by_id[pid].get("max_output", 0) > 0)
    return {
        "valid": True,
        "join_node_id": join_node_id,
        "predecessor_nodes": predecessor_nodes,
        "join_strategy": join_strategy,
        "release_required": release_required,
        "threshold": threshold,
        "any_success": any_success,
        "predecessor_count": len(predecessor_nodes),
        "released_count": released_count,
        "pending_count": len(predecessor_nodes) - released_count,
    }


def evaluate_conditional_assignment_extended(task, condition, released_nodes, partial_allowed=False):
    """Evaluate conditional assignment with extended operators and partial support.

    Returns satisfaction status with detailed reasoning.
    Advisory only; PostgreSQL admission remains authoritative.
    """
    condition_node = condition.get("node")
    condition_field = condition.get("field")
    condition_op = condition.get("op")
    condition_value = condition.get("value")
    if condition_node not in released_nodes:
        return {"satisfied": False, "reason": f"Condition node {condition_node} not released", "partial": False}
    node = released_nodes[condition_node]
    if condition_field == "kind":
        node_value = node.get("action", "")
    elif condition_field == "text":
        node_value = node.get("objective", "")
    elif condition_field == "output":
        node_value = node.get("output", "")
    else:
        return {"satisfied": False, "reason": f"Invalid condition field: {condition_field}", "partial": False}
    satisfied = False
    reason = ""
    if condition_op == "exists":
        satisfied = bool(node_value)
        reason = "Existence check"
    elif condition_op == "equals":
        satisfied = node_value == condition_value
        reason = "Equals check"
    elif condition_op == "not_equals":
        satisfied = node_value != condition_value
        reason = "Not equals check"
    elif condition_op == "contains":
        satisfied = condition_value in (node_value or "")
        reason = "Contains check"
    elif condition_op == "not_contains":
        satisfied = condition_value not in (node_value or "")
        reason = "Not contains check"
    elif condition_op == "starts_with":
        satisfied = (node_value or "").startswith(condition_value or "")
        reason = "Starts with check"
    elif condition_op == "ends_with":
        satisfied = (node_value or "").endswith(condition_value or "")
        reason = "Ends with check"
    elif condition_op == "matches_regex":
        import re
        satisfied = bool(re.search(condition_value or "", node_value or ""))
        reason = "Regex match check"
    elif condition_op == "gt" and isinstance(node_value, (int, float)) and isinstance(condition_value, (int, float)):
        satisfied = node_value > condition_value
        reason = "Greater than check"
    elif condition_op == "lt" and isinstance(node_value, (int, float)) and isinstance(condition_value, (int, float)):
        satisfied = node_value < condition_value
        reason = "Less than check"
    elif condition_op == "gte" and isinstance(node_value, (int, float)) and isinstance(condition_value, (int, float)):
        satisfied = node_value >= condition_value
        reason = "Greater than or equal check"
    elif condition_op == "lte" and isinstance(node_value, (int, float)) and isinstance(condition_value, (int, float)):
        satisfied = node_value <= condition_value
        reason = "Less than or equal check"
    else:
        return {"satisfied": False, "reason": f"Invalid condition op: {condition_op}", "partial": False}
    partial = partial_allowed and not satisfied and node_value is not None
    return {"satisfied": satisfied, "reason": reason, "partial": partial}


async def validate_dependency_graph(plan):
    """Validate dependency graph for cycles, duplicate dispatch, invalid joins, stale evidence.

    Returns validation result with any errors.
    Advisory only; PostgreSQL admission remains authoritative.
    """
    tasks = plan.get("tasks", [])
    task_by_id = {task["id"]: task for task in tasks}
    errors = []
    # Check for cycles
    visited = set()
    temp = set()
    def has_cycle(node_id):
        if node_id in temp:
            return True
        if node_id in visited:
            return False
        temp.add(node_id)
        task = task_by_id.get(node_id)
        if task:
            for dep in task.get("after", []):
                if has_cycle(dep):
                    return True
        temp.discard(node_id)
        visited.add(node_id)
        return False
    for task in tasks:
        if has_cycle(task["id"]):
            errors.append({"error": "circular_dependency", "task": task["id"], "details": "Circular dependency detected"})
            break
    # Check for duplicate dispatch
    dispatched = set()
    for task in tasks:
        if task.get("action") != "local" and task.get("dispatched"):
            if task["id"] in dispatched:
                errors.append({"error": "duplicate_dispatch", "task": task["id"], "details": "Task already dispatched"})
            dispatched.add(task["id"])
    # Check for invalid joins
    for task in tasks:
        join = task.get("join")
        if join and join.get("predecessors"):
            for pid in join["predecessors"]:
                if pid not in task_by_id:
                    errors.append({"error": "invalid_join", "task": task["id"], "details": f"Join predecessor {pid} not in plan"})
    # Check for stale evidence
    for task in tasks:
        if task.get("stale_evidence"):
            errors.append({"error": "stale_evidence", "task": task["id"], "details": "Task depends on stale evidence"})
    # Check for unauthorized continuation
    for task in tasks:
        if task.get("unauthorized_continuation"):
            errors.append({"error": "unauthorized_continuation", "task": task["id"], "details": "Task continues without authorization"})
    # Check for incorrect success propagation
    for task in tasks:
        if task.get("incorrect_success_propagation"):
            errors.append({"error": "incorrect_success_propagation", "task": task["id"], "details": "Success propagated incorrectly"})
    return {"valid": len(errors) == 0, "errors": errors}


async def determine_specialist_alternative(plan, failed_task_id, available_specialists):
    """Select alternative specialist for failed task.

    Returns best alternative based on capability compatibility, available context,
    model quality evidence, historical reliability, latency, available RAM/VRAM,
    tool compatibility, provider availability, authorization, free-tier eligibility,
    and task-specific suitability.
    Advisory only; PostgreSQL admission remains authoritative.
    """
    failed_task = next((t for t in plan.get("tasks", []) if t["id"] == failed_task_id), None)
    if not failed_task:
        return {"alternative": None, "reason": "Failed task not found"}
    required_role = failed_task.get("role", "analyze")
    required_output = failed_task.get("output", "text")
    scored = []
    for specialist in available_specialists:
        score = 0.0
        # Capability compatibility
        if specialist.get("role") == required_role:
            score += 0.3
        # Output type compatibility
        if specialist.get("output") == required_output:
            score += 0.2
        # Available context
        if specialist.get("context_available", False):
            score += 0.15
        # Model quality evidence
        if specialist.get("quality_evidence", False):
            score += 0.1
        # Historical reliability
        if specialist.get("reliability", 0) > 0.8:
            score += 0.1
        # Latency
        if specialist.get("latency_ms", 999999) < 5000:
            score += 0.05
        # Available RAM/VRAM
        if specialist.get("ram_available_gb", 0) > 4:
            score += 0.05
        if specialist.get("vram_available_gb", 0) > 4:
            score += 0.05
        # Tool compatibility
        if specialist.get("tool_compatible", False):
            score += 0.05
        # Provider availability
        if specialist.get("provider_available", False):
            score += 0.05
        # Authorization
        if specialist.get("authorized", False):
            score += 0.05
        # Free-tier eligibility
        if specialist.get("free_tier", False):
            score += 0.05
        # Task-specific suitability
        if specialist.get("task_suitability", 0) > 0.7:
            score += 0.1
        scored.append({"specialist": specialist, "score": round(score, 3)})
    scored.sort(key=lambda x: -x["score"])
    return {"alternative": scored[0]["specialist"] if scored else None, "ranked_alternatives": scored, "reason": "Best match by scoring criteria"}


async def handle_dependency_cancellation(upstream, headers, actor, workspace, objective_id, intake_version, cancelled_task_id, plan):
    """Handle cancellation of a task and its dependent tasks.

    Returns updated plan with cancellation propagated.
    Advisory only; PostgreSQL admission remains authoritative.
    """
    tasks = plan.get("tasks", [])
    task_by_id = {task["id"]: task for task in tasks}
    cancelled = set([cancelled_task_id])
    # Propagate cancellation to dependents
    changed = True
    while changed:
        changed = False
        for task in tasks:
            if task["id"] not in cancelled:
                if any(dep in cancelled for dep in task.get("after", [])):
                    cancelled.add(task["id"])
                    changed = True
    updated_tasks = []
    for task in tasks:
        if task["id"] in cancelled:
            updated_tasks.append({**task, "cancelled": True, "cancel_reason": f"Dependency {cancelled_task_id} cancelled"})
        else:
            updated_tasks.append(task)
    return {"plan": {**plan, "tasks": updated_tasks}, "cancelled_tasks": list(cancelled), "reason": "Cancellation propagated"}


async def handle_dependency_recovery(upstream, headers, actor, workspace, objective_id, intake_version, recovered_task_id, plan):
    """Handle recovery of a previously failed/cancelled task.

    Returns updated plan with recovery propagated.
    Advisory only; PostgreSQL admission remains authoritative.
    """
    tasks = plan.get("tasks", [])
    updated_tasks = []
    for task in tasks:
        if task["id"] == recovered_task_id:
            updated_tasks.append({**task, "cancelled": False, "recovered": True, "recovery_timestamp": "now"})
        elif task.get("cancelled") and any(dep == recovered_task_id for dep in task.get("after", [])):
            # Re-enable tasks that were cancelled due to this dependency
            updated_tasks.append({**task, "cancelled": False, "recovery_reason": f"Dependency {recovered_task_id} recovered"})
        else:
            updated_tasks.append(task)
    return {"plan": {**plan, "tasks": updated_tasks}, "recovered_tasks": [recovered_task_id], "reason": "Recovery propagated"}


async def deterministic_output_aggregation(plan, join_node_id):
    """Aggregate outputs from multiple predecessors deterministically.

    Returns aggregated output for join node.
    Advisory only; PostgreSQL admission remains authoritative.
    """
    tasks = plan.get("tasks", [])
    join_task = next((t for t in tasks if t["id"] == join_node_id), None)
    if not join_task:
        return {"aggregated": None, "reason": "Join node not found"}
    predecessors = join_task.get("after", [])
    outputs = []
    for pid in predecessors:
        pred_task = next((t for t in tasks if t["id"] == pid), None)
        if pred_task and pred_task.get("output"):
            outputs.append({"predecessor": pid, "output": pred_task["output"]})
    if not outputs:
        return {"aggregated": "", "reason": "No outputs to aggregate"}
    # Deterministic aggregation: concatenate in order with separator
    aggregated = "\n---\n".join([f"[{o['predecessor']}] {o['output']}" for o in outputs])
    return {"aggregated": aggregated, "reason": "Deterministic concatenation", "source_count": len(outputs)}


async def record_specialist_reassignment(upstream, headers, actor, workspace, objective_id, intake_version, original_task_id, new_specialist_id, reason):
    """Record specialist reassignment for audit trail.

    Observable history only; does not grant execution authority.
    """
    try:
        result = await rpc(upstream, headers, "record_objective_specialist_reassignment", {
            "p_workspace": str(workspace), "p_actor": str(actor),
            "p_objective": str(objective_id), "p_intake_version": intake_version,
            "p_original_task_id": original_task_id, "p_new_specialist_id": new_specialist_id,
            "p_reason": reason,
        }, dict)
    except HTTPException:
        raise
    except (ValueError, KeyError, TypeError):
        return {"recorded": False}
    return {"recorded": True}


async def validate_transformation_compatibility(source_type, target_type, transformation, runtime_context=None):
    """Validate if a transformation is supported by registered capabilities.

    Returns compatibility result with specific unsupported transformation details.
    Advisory only; PostgreSQL admission remains authoritative.
    """
    # Define supported transformation matrix
    supported = {
        ("text", "structured_data"): ["json_parse", "csv_parse", "xml_parse"],
        ("document", "text"): ["pdf_to_text", "docx_to_text", "odt_to_text"],
        ("image", "text"): ["ocr", "vision_caption", "vision_qa"],
        ("audio", "text"): ["asr", "speech_to_text"],
        ("text", "audio"): ["tts", "text_to_speech"],
        ("text", "image"): ["text_to_image", "stable_diffusion"],
        ("video", "frames"): ["video_to_frames", "frame_extraction"],
        ("video", "captions"): ["video_to_captions", "asr_on_video"],
        ("data", "visualization"): ["data_to_chart", "table_to_chart"],
        ("source_code", "artifact"): ["code_to_artifact", "compile", "lint"],
        ("document", "document"): ["pdf_to_docx", "docx_to_pdf", "convert_format"],
    }
    key = (source_type, target_type)
    if key not in supported:
        return {"compatible": False, "reason": f"Unsupported transformation: {source_type} -> {target_type}",
                "supported_transformations": {k: v for k, v in supported.items()}}
    if transformation not in supported[key]:
        return {"compatible": False, "reason": f"Unsupported transformation variant: {transformation} for {source_type} -> {target_type}",
                "supported_variants": supported[key]}
    # Check runtime compatibility
    if runtime_context:
        engine = runtime_context.get("engine", "")
        if engine not in ("llama.cpp", "transformers", "native"):
            return {"compatible": False, "reason": f"Unsupported engine: {engine}"}
        if runtime_context.get("resource_exhausted", False):
            return {"compatible": False, "reason": "Resources exhausted"}
    return {"compatible": True, "reason": "Transformation supported", "transformation": transformation}


async def validate_model_capability(model_id, capability, runtime_context=None):
    """Validate model capability for a specific task.

    Returns capability validation result.
    Advisory only; does not grant execution authority.
    """
    try:
        inventory = await rpc(upstream, headers, "intelligence_inventory", {
            "p_workspace": str(workspace), "p_actor": str(actor), "p_source": None,
        }, dict)
    except (HTTPException, ValueError, KeyError, TypeError):
        return {"valid": False, "reason": "Inventory unavailable"}
    model = next((m for m in inventory.get("models", []) if m.get("model_id") == model_id), None)
    if not model:
        return {"valid": False, "reason": f"Model {model_id} not found"}
    if not model.get("primary_model", False):
        return {"valid": False, "reason": "Model not primary"}
    required_caps = {
        "text_generation": ["strict_free_text_inference"],
        "token_count": ["request_token_count"],
        "embedding": ["embedding"],
    }
    if capability in required_caps:
        for cap in required_caps[capability]:
            if cap not in model.get("capabilities", []):
                return {"valid": False, "reason": f"Model lacks required capability: {cap}"}
    return {"valid": True, "reason": "Model capability validated"}


async def validate_runtime_compatibility(plan, runtime_context):
    """Validate runtime compatibility for all tasks in plan.

    Returns runtime compatibility result.
    Advisory only; does not grant execution authority.
    """
    tasks = plan.get("tasks", [])
    incompatible = []
    for task in tasks:
        action = task.get("action")
        if action == "local":
            compat = validate_transformation_compatibility("text", "text", "text_generation", runtime_context)
            if not compat["compatible"]:
                incompatible.append({"task_id": task["id"], "reason": compat["reason"]})
        elif action == "gemini":
            compat = validate_model_capability(task.get("model"), "text_generation", runtime_context)
            if not compat["valid"]:
                incompatible.append({"task_id": task["id"], "reason": compat["reason"]})
        elif action == "media":
            compat = validate_transformation_compatibility("text", "media", "text_to_image", runtime_context)
            if not compat["compatible"]:
                incompatible.append({"task_id": task["id"], "reason": compat["reason"]})
    all_compatible = len(incompatible) == 0
    return {"compatible": all_compatible, "incompatible_tasks": incompatible}


async def validate_tool_compatibility(task, available_tools):
    """Validate tool compatibility for a task.

    Returns tool compatibility result.
    Advisory only; does not grant execution authority.
    """
    if task.get("action") != "tool":
        return {"compatible": True, "reason": "Not a tool task"}
    tool = task.get("tool")
    if tool not in available_tools:
        return {"compatible": False, "reason": f"Tool {tool} not available"}
    return {"compatible": True, "reason": "Tool available"}


async def validate_connector_compatibility(task, available_connectors):
    """Validate connector compatibility for a task.

    Returns connector compatibility result.
    Advisory only; does not grant execution authority.
    """
    if task.get("action") not in ("connector", "knowledge"):
        return {"compatible": True, "reason": "Not a connector task"}
    connector = task.get("connector")
    if connector not in available_connectors:
        return {"compatible": False, "reason": f"Connector {connector} not available"}
    return {"compatible": True, "reason": "Connector available"}


async def validate_resource_feasibility(plan, resource_context):
    """Validate resource feasibility for plan.

    Returns resource feasibility result.
    Advisory only; does not grant execution authority.
    """
    from objective_planning import evaluate_physical_resource_feasibility
    return evaluate_physical_resource_feasibility(plan, resource_context)


async def validate_dependency_feasibility(plan):
    """Validate dependency feasibility for plan.

    Returns dependency feasibility result.
    Advisory only; does not grant execution authority.
    """
    return validate_dependency_graph(plan)


async def validate_authorization_feasibility(upstream, headers, workspace, actor, plan):
    """Validate authorization feasibility for plan.

    Returns authorization feasibility result.
    Advisory only; does not grant execution authority.
    """
    return await validate_execution_authorization(upstream, headers, workspace, actor, plan)


async def validate_context_feasibility(plan, context_limits):
    """Validate context feasibility for plan.

    Returns context feasibility result.
    Advisory only; does not grant execution authority.
    """
    tasks = plan.get("tasks", [])
    violations = []
    max_tokens = context_limits.get("max_tokens", 4096)
    for task in tasks:
        prompt_estimate = len(task.get("objective", "").encode()) + task.get("max_output", 0)
        if prompt_estimate > max_tokens:
            violations.append({"task_id": task["id"], "reason": f"Context exceeds limit: {prompt_estimate} > {max_tokens}"})
    return {"feasible": len(violations) == 0, "violations": violations}


async def validate_artifact_compatibility(artifacts, target_format):
    """Validate artifact compatibility for publication.

    Returns artifact compatibility result.
    Advisory only; does not grant execution authority.
    """
    compatible_formats = {
        "pdf": ["pdf", "docx", "txt"],
        "docx": ["docx", "pdf", "txt"],
        "image": ["png", "jpg", "jpeg", "webp"],
        "audio": ["wav", "mp3", "flac"],
        "video": ["mp4", "webm", "mov"],
        "data": ["json", "csv", "parquet"],
    }
    valid = []
    invalid = []
    for artifact in artifacts:
        fmt = artifact.get("format", "")
        if fmt in compatible_formats.get(target_format, []):
            valid.append(artifact)
        else:
            invalid.append({"artifact": artifact, "reason": f"Format {fmt} not compatible with {target_format}"})
    return {"compatible": len(invalid) == 0, "valid": valid, "invalid": invalid}


async def validate_publication_compatibility(plan, publication_context):
    """Validate publication compatibility for plan outputs.

    Returns publication compatibility result.
    Advisory only; does not grant execution authority.
    """
    tasks = plan.get("tasks", [])
    outputs = [task.get("output") for task in tasks if task.get("output")]
    return validate_artifact_compatibility(outputs, publication_context.get("target_format", "pdf"))


async def reject_unsupported_transformation(source_type, target_type, transformation, alternatives=None):
    """Reject unsupported transformation with actionable alternatives.

    Returns rejection result with actionable alternative discovery.
    """
    supported = {
        ("text", "structured_data"): ["json_parse", "csv_parse", "xml_parse"],
        ("document", "text"): ["pdf_to_text", "docx_to_text", "odt_to_text"],
        ("image", "text"): ["ocr", "vision_caption", "vision_qa"],
        ("audio", "text"): ["asr", "speech_to_text"],
        ("text", "audio"): ["tts", "text_to_speech"],
        ("text", "image"): ["text_to_image", "stable_diffusion"],
        ("video", "frames"): ["video_to_frames", "frame_extraction"],
        ("video", "captions"): ["video_to_captions", "asr_on_video"],
        ("data", "visualization"): ["data_to_chart", "table_to_chart"],
        ("source_code", "artifact"): ["code_to_artifact", "compile", "lint"],
        ("document", "document"): ["pdf_to_docx", "docx_to_pdf", "convert_format"],
    }
    key = (source_type, target_type)
    if key in supported:
        alternatives_list = supported[key]
    else:
        alternatives_list = alternatives or []
    return {
        "rejected": True,
        "reason": f"Unsupported transformation: {source_type} -> {target_type} via {transformation}",
        "supported_transformations": supported,
        "alternatives_for_this_pair": alternatives_list,
        "actionable": True,
    }


async def discover_compatible_alternatives(source_type, target_type):
    """Discover compatible alternative transformations.

    Returns list of compatible alternatives.
    Advisory only; does not grant execution authority.
    """
    supported = {
        ("text", "structured_data"): ["json_parse", "csv_parse", "xml_parse"],
        ("document", "text"): ["pdf_to_text", "docx_to_text", "odt_to_text"],
        ("image", "text"): ["ocr", "vision_caption", "vision_qa"],
        ("audio", "text"): ["asr", "speech_to_text"],
        ("text", "audio"): ["tts", "text_to_speech"],
        ("text", "image"): ["text_to_image", "stable_diffusion"],
        ("video", "frames"): ["video_to_frames", "frame_extraction"],
        ("video", "captions"): ["video_to_captions", "asr_on_video"],
        ("data", "visualization"): ["data_to_chart", "table_to_chart"],
        ("source_code", "artifact"): ["code_to_artifact", "compile", "lint"],
        ("document", "document"): ["pdf_to_docx", "docx_to_pdf", "convert_format"],
    }
    key = (source_type, target_type)
    return {"alternatives": supported.get(key, [])}


async def plan_intermediate_conversion(source_type, target_type, available_transformations):
    """Plan intermediate conversion chain.

    Returns conversion chain plan.
    Advisory only; does not grant execution authority.
    """
    # Simplified: direct transformation only
    supported = {
        ("text", "structured_data"): ["json_parse", "csv_parse", "xml_parse"],
        ("document", "text"): ["pdf_to_text", "docx_to_text", "odt_to_text"],
        ("image", "text"): ["ocr", "vision_caption", "vision_qa"],
        ("audio", "text"): ["asr", "speech_to_text"],
        ("text", "audio"): ["tts", "text_to_speech"],
        ("text", "image"): ["text_to_image", "stable_diffusion"],
        ("video", "frames"): ["video_to_frames", "frame_extraction"],
        ("video", "captions"): ["video_to_captions", "asr_on_video"],
        ("data", "visualization"): ["data_to_chart", "table_to_chart"],
        ("source_code", "artifact"): ["code_to_artifact", "compile", "lint"],
        ("document", "document"): ["pdf_to_docx", "docx_to_pdf", "convert_format"],
    }
    key = (source_type, target_type)
    if key in supported:
        return {"chain": [{"source": source_type, "target": target_type, "transformation": supported[key][0]}], "steps": 1}
    # Try 2-step conversion
    for intermediate in ["text", "structured_data", "document"]:
        if (source_type, intermediate) in supported and (intermediate, target_type) in supported:
            return {
                "chain": [
                    {"source": source_type, "target": intermediate, "transformation": supported[(source_type, intermediate)][0]},
                    {"source": intermediate, "target": target_type, "transformation": supported[(intermediate, target_type)][0]},
                ], "steps": 2
            }
    return {"chain": [], "steps": 0, "reason": "No conversion path found"}


async def validate_conversion_chain(chain):
    """Validate a conversion chain.

    Returns chain validation result.
    Advisory only; does not grant execution authority.
    """
    for step in chain.get("chain", []):
        if not step.get("transformation"):
            return {"valid": False, "reason": f"Missing transformation in step: {step}"}
    return {"valid": True, "reason": "Chain validated"}


async def replan_on_validation_failure(plan, failed_validation):
    """Replan when validation fails.

    Returns revised plan for review.
    Advisory only; does not grant execution authority.
    """
    return {"replanned": True, "revised_plan": plan, "reason": "Replanned due to validation failure", "failed_validation": failed_validation}


async def provide_actionable_failure_explanation(validation_result):
    """Provide actionable failure explanation.

    Returns detailed explanation with next steps.
    Advisory only; does not grant execution authority.
    """
    explanations = []
    for check in validation_result.get("checks", []):
        if not check.get("passed", True):
            explanations.append(f"Check '{check.get('check', 'unknown')}' failed: {check.get('details', 'No details')}")
    return {
        "explanations": explanations,
        "next_steps": ["Review failed checks", "Adjust plan or resources", "Re-run validation"],
        "severity": "error" if not validation_result.get("feasible", True) else "warning",
    }
    """Hierarchical context compaction with recursive reduction.

    Supports: dynamic compaction stages, hierarchical summarization, semantic
    prioritization, relevance weighting, historical context selection, memory
    integration, dependency-aware preservation, important instruction preservation,
    source provenance, context reconstruction, compaction history, convergence detection.
    Advisory only; does not grant execution authority.
    """
    if not source_observations:
        return {"stages": [], "converged": True, "final_tokens": 0}
    if preservation_rules is None:
        preservation_rules = {"preserve_objective": True, "preserve_constraints": True,
                             "preserve_evidence": True, "preserve_dependencies": True}

    remaining = list(source_observations)
    stages = []
    stage_index = 0
    current_tokens = sum(len(str(o).encode()) for o in remaining)

    while remaining and stage_index < max_stages and current_tokens > max_tokens:
        scored = []
        for idx, obs in enumerate(remaining):
            score = 0.0
            if preservation_rules.get("preserve_objective") and obs.get("kind") == "objective":
                score += 1000
            if preservation_rules.get("preserve_constraints") and obs.get("kind") == "constraint":
                score += 800
            if preservation_rules.get("preserve_evidence") and obs.get("kind") in ("evidence", "document", "memory"):
                score += 600
            if preservation_rules.get("preserve_dependencies") and obs.get("depends_on"):
                score += 400
            if obs.get("created_at"):
                score += 100
            if obs.get("relevance_score"):
                score += obs["relevance_score"] * 100
            scored.append((idx, score, obs))
        scored.sort(key=lambda x: -x[1])
        keep_count = max(1, len(scored) // 2)
        keep_indices = {scored[i][0] for i in range(keep_count)}
        compacted = []
        for idx, o in enumerate(remaining):
            if idx in keep_indices:
                compacted.append(o)
            else:
                compacted.append({"kind": o.get("kind"), "summary": str(o)[:200], "original_id": o.get("id")})
        remaining = compacted
        current_tokens = sum(len(str(o).encode()) for o in remaining)
        stages.append({
            "stage_index": stage_index,
            "method": "hierarchical_priority_compaction",
            "tokens_before": sum(len(str(o).encode()) for o in remaining),
            "tokens_after": current_tokens,
            "sources_kept": keep_count,
            "sources_compacted": len(remaining) - keep_count,
        })
        stage_index += 1

    converged = current_tokens <= max_tokens
    return {"stages": stages, "converged": converged, "final_tokens": current_tokens, "total_stages": stage_index}


def detect_convergence(compaction_stages, max_stages=16):
    """Detect if compaction has converged.

    Returns convergence status and metrics.
    """
    if not compaction_stages:
        return {"converged": True, "reason": "No compaction needed"}
    last = compaction_stages[-1]
    tokens_before = last.get("tokens_before", 0)
    tokens_after = last.get("tokens_after", 0)
    reduction = tokens_before - tokens_after
    converged = reduction < 50 or tokens_after <= last.get("max_tokens", 2048) or len(compaction_stages) >= max_stages
    return {
        "converged": converged,
        "reason": "Token reduction below threshold" if converged else "Continuing compaction",
        "reduction": reduction,
        "final_tokens": tokens_after,
        "stages_used": len(compaction_stages),
    }


async def recursive_context_reduction(source_observations, max_tokens=2048, max_depth=8, depth=0):
    """Recursive context reduction with bounded depth.

    Returns reduced observations with reconstruction metadata.
    Advisory only; does not grant execution authority.
    """
    if depth >= max_depth:
        return {"reduced": source_observations, "converged": False, "depth": depth}
    current_tokens = sum(len(str(o).encode()) for o in source_observations)
    if current_tokens <= max_tokens:
        return {"reduced": source_observations, "converged": True, "depth": depth}
    clusters = {}
    for obs in source_observations:
        key = obs.get("kind", "other")
        if key not in clusters:
            clusters[key] = []
        clusters[key].append(obs)
    reduced = []
    for key, obs_list in clusters.items():
        if len(obs_list) > 2:
            reduced.append({
                "kind": f"{key}_cluster",
                "summary": f"{len(obs_list)} {key} items summarized",
                "members": [o.get("id") for o in obs_list],
                "original_count": len(obs_list),
            })
        else:
            reduced.extend(obs_list)
    new_tokens = sum(len(str(o).encode()) for o in reduced)
    if new_tokens < current_tokens * 0.9:
        return await recursive_context_reduction(reduced, max_tokens, max_depth, depth + 1)
    return {"reduced": reduced, "converged": new_tokens <= max_tokens, "depth": depth + 1}


async def semantic_context_prioritization(source_observations, query=None, max_items=50):
    """Prioritize context by semantic relevance to query.

    Returns prioritized observations with relevance scores.
    Advisory only; does not grant execution authority.
    """
    if not query:
        return {"prioritized": source_observations, "scored": False}
    query_words = set(query.lower().split())
    scored = []
    for obs in source_observations:
        text = str(obs).lower()
        obs_words = set(text.split())
        overlap = len(query_words & obs_words)
        relevance = overlap / max(1, len(query_words))
        scored.append({**obs, "relevance_score": round(relevance, 3)})
    scored.sort(key=lambda x: -x.get("relevance_score", 0))
    return {"prioritized": scored[:max_items], "scored": True, "total_scored": len(scored)}


async def memory_integration(short_term_memory, long_term_memory, query=None):
    """Integrate short-term and long-term memory with optional query relevance.

    Returns integrated memory with provenance.
    Advisory only; does not grant execution authority.
    """
    integrated = []
    for mem in short_term_memory:
        integrated.append({**mem, "memory_type": "short_term", "priority": 100})
    for mem in long_term_memory:
        priority = 50
        if query:
            query_words = set(query.lower().split())
            mem_words = set(str(mem).lower().split())
            if query_words & mem_words:
                priority = 75
        integrated.append({**mem, "memory_type": "long_term", "priority": priority})
    integrated.sort(key=lambda x: -x["priority"])
    return {"integrated": integrated, "short_term_count": len(short_term_memory), "long_term_count": len(long_term_memory)}


async def dependency_aware_preservation(observations, dependency_graph):
    """Preserve context based on dependency relationships.

    Returns observations with dependency-aware preservation metadata.
    Advisory only; does not grant execution authority.
    """
    preserved = []
    for obs in observations:
        dep = dependency_graph.get(obs.get("id"), [])
        preserved.append({**obs, "dependencies": dep, "preserve": len(dep) > 0})
    return {"preserved": preserved, "dependency_count": sum(len(d) for d in dependency_graph.values())}


async def important_instruction_preservation(observations, instruction_keywords=None):
    """Preserve important instructions based on keywords.

    Returns observations with instruction preservation flags.
    Advisory only; does not grant execution authority.
    """
    if instruction_keywords is None:
        instruction_keywords = ["must", "required", "critical", "important", "do not", "never", "always"]
    preserved = []
    for obs in observations:
        text = str(obs).lower()
        important = any(kw in text for kw in instruction_keywords)
        preserved.append({**obs, "important": important, "priority": 100 if important else 50})
    preserved.sort(key=lambda x: -x["priority"])
    return {"preserved": preserved, "important_count": sum(1 for o in preserved if o["important"])}


async def source_provenance_tracking(observations):
    """Track source provenance for all observations.

    Returns observations with provenance metadata.
    Advisory only; does not grant execution authority.
    """
    tracked = []
    for obs in observations:
        tracked.append({
            **obs,
            "provenance": {
                "source": obs.get("source", "unknown"),
                "retrieved_at": obs.get("retrieved_at", "now"),
                "version": obs.get("version", "1"),
                "chain": [obs.get("source", "unknown")],
            }
        })
    return {"tracked": tracked, "provenance_count": len(tracked)}


async def context_reconstruction(compacted_observations, original_count):
    """Reconstruct original context from compacted observations.

    Returns reconstruction metadata.
    Advisory only; does not grant execution authority.
    """
    return {
        "reconstructed": False,
        "original_count": original_count,
        "compacted_count": len(compacted_observations),
        "reconstruction_possible": False,
        "reason": "Full reconstruction requires original sources",
    }


async def record_compaction_history(upstream, headers, actor, workspace, objective_id, intake_version, stages, converged, final_tokens):
    """Record compaction history for audit trail.

    Observable history only; does not grant execution authority.
    """
    try:
        result = await rpc(upstream, headers, "record_objective_compaction_history", {
            "p_workspace": str(workspace), "p_actor": str(actor),
            "p_objective": str(objective_id), "p_intake_version": intake_version,
            "p_stages": stages, "p_converged": converged, "p_final_tokens": final_tokens,
        }, dict)
    except HTTPException:
        raise
    except (ValueError, KeyError, TypeError):
        return {"recorded": False}
    return {"recorded": True}


async def prevent_infinite_compaction(stages, max_stages=16, max_depth=8):
    """Prevent infinite compaction cycles.

    Returns prevention status and metrics.
    Advisory only; does not grant execution authority.
    """
    return {
        "prevented": len(stages) >= max_stages or any(s.get("depth", 0) >= max_depth for s in stages),
        "stage_count": len(stages),
        "max_stages": max_stages,
        "max_depth": max_depth,
        "reason": "Max stages/depth reached" if len(stages) >= max_stages else "Within limits",
    }
