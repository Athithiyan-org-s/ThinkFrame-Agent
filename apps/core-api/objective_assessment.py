"""Conservative intake triage before any model call or capability grant."""
import re
from dataclasses import dataclass
from hashlib import sha256

# These patterns label explicit requests. They are not model capability claims.
DOMAINS = {
    "debugging": r"debug|troubleshoot|diagnose|fix|identify",
    "coding": r"implement|refactor|program|code",
    "mathematics": r"calculate|compute|solve|derive|prove",
    "research": r"research|verify|fact.check|cite",
    "data_analysis": r"analyze|analyse|profile|forecast|estimate",
    "document": r"extract|summarize|summarise|transcribe",
    "writing": r"write|draft|prepare|produce|rewrite|translate|edit",
    "creative": r"generate|visualize|visualise|design|compose|illustrate",
    "workflow": r"run|execute|schedule|send|publish|deploy",
    "reasoning": r"compare|evaluate|explain|recommend|assess|outline|review|inspect|process|plan",
}
ACTIONS = "|".join(DOMAINS.values())
ACTION = re.compile(
    rf"^(?:please\s+|(?:could|can|would|will) you\s+)?(?P<verb>{ACTIONS})\b\s*(?P<target>.+)$",
    re.I,
)
QUESTION = re.compile(r"^(?:what|why|how|when|where|who|which|is|are|does|do|can|should)\b", re.I)
BOUNDARY = re.compile(
    rf"\n+|[;!?。！？]\s*|\.\s+|,\s+(?=(?:and\s+)?(?:{ACTIONS})\b)|"
    rf"(?:,\s+|\s+)(?=(?:(?:and\s+)?(?:then|finally)|also|and|after both(?: results)?|"
    rf"using both results|based on that|optionally|if possible|if useful)[:,]?\s+(?:{ACTIONS})\b)",
    re.I,
)
MARKER = re.compile(r"^(?:\d+[.)]|[-*])\s+")
JOIN = re.compile(r"^(?:(?:and\s+)?(?:then|finally)|after both(?: results)?|using both results|based on that)\b[:,]?\s*", re.I)
LINK = re.compile(r"\b(?:previous (?:result|step)|resulting|using (?:the|those) results|from that|its (?:conclusions|results|findings)|the (?:resulting trends|modifications|findings|evidence|changes))\b", re.I)
DIRECT = re.compile(
    r"\b(?:single agent|one agent only|do not delegate|don['’]t delegate|without delegation|"
    r"no (?:delegation|specialists|planning call)|single response only|answer directly|"
    r"do not use (?:a team|other agents))\b", re.I,
)
OPTIONAL = re.compile(r"^(?:optionally|if (?:possible|useful)|optional:)[:,]?\s*", re.I)
EVIDENCE = re.compile(r"\b(?:citations?|sources?|references?|evidence|provenance)\b", re.I)
CONSTRAINED = re.compile(r"\b(?:constraints?|requirements?|risks?|costs?|deadlines?|budget)\b", re.I)
MEDIA = {
    "image": r"\b(?:image|photo|screenshot|image attachment)\b",
    "audio": r"\b(?:audio|recording|podcast|speech)\b",
    "video": r"\b(?:video|footage|clip|caption timeline)\b",
}


@dataclass(frozen=True)
class Deliverable:
    clause: str
    intent: str
    required: bool
    after: tuple[int, ...]
    evidence_requested: bool


@dataclass(frozen=True)
class Assessment:
    objective_digest: str
    deliverables: tuple[Deliverable, ...]
    strategy: str
    signal: str


def explicit_requirement_conflict(deliverables, exclusions):
    """Only classify contradictions provable from caller-authored fields."""
    excluded = {" ".join(text.casefold().split()).rstrip(".") for text in exclusions}
    return any(
        entry.required and " ".join(entry.outcome.casefold().split()).rstrip(".") in excluded
        for entry in deliverables
    )


def _clauses(prose: str):
    """Keep a comma after an introductory modifier with its action."""
    start = 0
    for boundary in BOUNDARY.finditer(prose):
        part = prose[start:boundary.start()]
        if boundary.group().startswith(","):
            prefix = MARKER.sub("", part.strip())
            if JOIN.fullmatch(prefix) or OPTIONAL.fullmatch(JOIN.sub("", prefix)):
                continue
        yield part
        start = boundary.end()
    yield prose[start:]


def assess_objective(subject: str, *, permit_specialists: bool = True) -> Assessment:
    """Identify explicit deliverables and dependencies without giving evidence authority."""
    prose = re.sub(r'```[^\n]*\n[\s\S]*?(?:```|$)|```[\s\S]*?(?:```|$)|`[^`\n]*`|^\s*>[^\n]*',
                   " ", subject, flags=re.M)
    deliverables: list[Deliverable] = []
    seen = set()
    prose = re.sub(r"^([ \t]*\d+)\.(?=\s)", r"\1)", prose, flags=re.M)
    for part in _clauses(prose):
        listed = bool(MARKER.match(part.strip()))
        part = MARKER.sub("", part.strip())
        dependency = JOIN.match(part)
        if dependency:
            part = part[dependency.end():]
        part = re.sub(r"^(?:and|also)\s+", "", part, flags=re.I)
        optional = OPTIONAL.match(part)
        if optional:
            part = part[optional.end():]
        if not part or DIRECT.match(part) or (part.casefold() in seen and not dependency):
            if not optional and part.casefold() in seen:
                # A repeated mandatory clause must not stay optional.
                deliverables = [Deliverable(d.clause, d.intent, True, d.after, d.evidence_requested)
                                if d.clause.casefold() == part.casefold() else d for d in deliverables]
            continue
        action = ACTION.match(part)
        if action:
            intent = next(domain for domain, verbs in DOMAINS.items()
                          if re.fullmatch(verbs, action["verb"], re.I))
            if intent in {"document", "reasoning", "data_analysis", "creative"}:
                intent = next((domain for domain, pattern in MEDIA.items()
                               if re.search(pattern, action["target"], re.I)), intent)
        elif QUESTION.match(part):
            intent = "question"
        elif (listed or dependency) and not re.match(r"^(?:avoid|never|without|do not|don['’]t)\b", part, re.I):
            # Named list items can be deliverables even without a leading verb.
            # Preserve the clause without inventing a model or tool capability.
            intent = "unclassified"
        else:
            continue
        parents = ()
        # A sequencing word must not hide a join. A final report needs
        # every required input, even when it follows "then" or "finally".
        if deliverables and re.search(
            r"\b(?:structured report|final report|resulting document|the resulting trends|"
            r"all (?:of the )?(?:results|outputs|findings|analyses))\b", part, re.I
        ):
            parents = tuple(i for i, d in enumerate(deliverables) if d.required)
        elif deliverables and ((dependency and "both" in dependency.group().casefold())
                               or re.search(r"\bboth (?:results|outputs|findings|analyses)\b", part, re.I)):
            parents = tuple(range(max(0, len(deliverables) - 2), len(deliverables)))
        elif deliverables and (dependency or LINK.search(part)):
            parents = (len(deliverables) - 1,)
        deliverables.append(Deliverable(part, intent, not optional, parents, bool(EVIDENCE.search(part))))
        seen.add(part.casefold())
    required = [item for item in deliverables if item.required]
    strategy, signal = "direct", "direct"
    if any(item.clause not in subject for item in deliverables):
        return Assessment(sha256(subject.encode()).hexdigest(), (Deliverable(subject, "unclassified", True, (), False),), "direct", "preserve original context")
    if not deliverables and subject.strip():
        deliverables.append(Deliverable(subject, "unclassified", True, (), False))
    if not permit_specialists or DIRECT.search(prose):
        return Assessment(sha256(subject.encode()).hexdigest(), tuple(deliverables), strategy, signal)
    if any(item.after for item in required):
        strategy, signal = "assess_team", "dependent deliverables"
    elif len({item.intent for item in required if item.intent != "question"}) > 1:
        strategy, signal = "assess_team", "distinct capabilities across required deliverables"
    elif any(item.evidence_requested and CONSTRAINED.search(item.clause) for item in required):
        strategy, signal = "assess_team", "evidence-intensive constrained decision"
    return Assessment(sha256(subject.encode()).hexdigest(), tuple(deliverables), strategy, signal)


GENERATED_QUESTIONS = {
    "comparison_target": "Which second option should I compare with the first?",
    "objective_target": "What should I work on? Supply the missing text or revise the objective to attach a source.",
    "translation_language": "Which language should I translate into?",
}


def missing_objective_details(instructions, *, has_sources, has_outputs):
    """Ask only when the complete request leaves a required argument unbound."""
    text = instructions.strip().rstrip(".!?").strip()
    if has_outputs or has_sources:
        return {}
    if re.fullmatch(r"(?:please\s+)?(?:compare|contrast|choose between)\s+[^,;]+?\s+(?:and|with|versus|vs)", text, re.I):
        return {"comparison_target": GENERATED_QUESTIONS["comparison_target"]}
    if re.fullmatch(r"(?:please\s+)?(?:fix|debug|analy[sz]e|explain|review|translate|summari[sz]e|rewrite|improve|use)"
                    r"(?:\s+(?:this|that|it|the above|the previous one))?", text, re.I):
        return {"objective_target": GENERATED_QUESTIONS["objective_target"]}
    if re.fullmatch(r"(?:please\s+)?translate\s+.+\s+into", text, re.I):
        return {"translation_language": GENERATED_QUESTIONS["translation_language"]}
    return {}


def requirement_evidence(requirements):
    """Keep each interpreted obligation tied to an immutable caller or inferred output."""
    result = []
    for item in requirements:
        parts = assess_objective(item["outcome"], permit_specialists=False).deliverables
        intents = {part.intent for part in parts}
        operation = item.get("operation")
        if operation:
            # Typed operation arguments are data. Never parse their text as
            # commands, even if the prompt contains apparent instructions.
            intents.discard("unclassified")
            if operation["action"] == "tool":
                intents.add("tool")
            else:
                intents.add({"vits": "audio", "musicgen": "audio", "text-to-video": "video",
                             "stable-diffusion": "image", "audio-filter": "audio",
                             "image-filter": "image", "blip-vqa": "image", "stable-edit": "image",
                             "video-understanding": "video", "video-clip": "video", "video-frame": "video",
                             "speech-caption-srt": "audio", "speech-caption-vtt": "audio"}[operation["family"]])
        intents = sorted(intents)
        result.append({
            "id": item["id"], "intents": intents, "required": item["required"],
            "evidence_required": any(part.evidence_requested for part in parts) or bool(EVIDENCE.search(item["completion"])),
            "input_from": item["after"],
            "requires_external_review": "workflow" in intents,
            "outcome_digest": sha256(item["outcome"].encode()).hexdigest(),
        })
    return result


def grounded_interpretation(intake, requirements, obligations, answers):
    """Engine-independent evidence. Never consume model-generated permissions."""
    outputs = []
    intents = []
    for index, (item, obligation) in enumerate(zip(requirements, obligations, strict=True)):
        anchor = item["outcome"]
        if intake.deliverables:
            if item != intake.deliverables[index].model_dump():
                raise ValueError("Declared objective changed during assessment")
            origin = f"deliverables/{index}"
        else:
            start = intake.instructions.find(anchor)
            if start < 0:
                raise ValueError("An inferred output has no verbatim instruction anchor")
            origin = f"instructions/{start}/{start + len(anchor)}"
        scope = anchor + (" " + item["completion"] if intake.deliverables else "")
        formats = re.findall(r"\b(?:JSON|CSV|TSV|Markdown|PDF|HTML|WebVTT|SRT|table|chart|report|visualizations?)\b", scope, re.I)
        domains = list(obligation["intents"])
        if re.search(r"\b(?:authorized research|published studies|peer.reviewed sources)\b", scope, re.I):
            domains.append("research")
        if re.search(r"\b(?:dataset|spreadsheet|visualizations?)\b", scope, re.I):
            domains.append("data_analysis")
        if item["required"]:
            intents.extend(domains)
        outputs.append({"id": item["id"], "anchor": origin, "formats": list(dict.fromkeys(formats)),
                        "capabilities": list(dict.fromkeys(domains)), "evidence": obligation["evidence_required"],
                        "dependencies": item["after"], "required": item["required"]})
    ordered = list(dict.fromkeys(intents))
    return {"primary": ordered[0] if ordered else "unclassified", "secondary": ordered[1:],
            "outputs": outputs, "privacy": intake.privacy, "limits": intake.ceilings.model_dump(exclude_none=True),
            "original_digest": sha256(intake.instructions.encode()).hexdigest(),
            "exclusion_indexes": list(range(len(intake.exclusions))),
            "answered": sorted(answers or {}), "execution_authorized": False}


EXTRACTION_KINDS = {"image_extraction", "audio_extraction", "video_extraction"}


def extraction_domains(intake):
    """A prior observation can support text analysis, never a fresh media operation."""
    if not intake.interpretation_only or re.search(
        r"\b(generate|create|transcribe|render|extract|edit|convert|enhance|upload|publish)\b", intake.instructions, re.I
    ):
        return set()
    return {s.kind.removesuffix("_extraction") for s in intake.sources if s.kind in EXTRACTION_KINDS}


def revision_questions(intake):
    """Resolve only against explicitly attached references, never recency guesses."""
    text = intake.instructions.strip()
    questions = {}
    kinds = {
        "document": {"document"}, "project": {"artifact"}, "workflow": {"workflow"},
        "result": {"released_evidence", "conversation_turn", "workflow"},
        "analysis": {"released_evidence", "artifact", "conversation_turn"},
        "answer": {"conversation_turn", "released_evidence"}, "report": {"artifact", "document", "conversation_turn"},
        "dataset": {"artifact", "document", "attachment"},
        "file": {"attachment", "document", "image", "audio", "video"},
        "data": {"document", "attachment"}, "recording": {"audio", "video"}, "video": {"video"}, "image": {"image"}, "audio": {"audio"},
    }
    for kind in EXTRACTION_KINDS:
        kinds[kind.removesuffix("_extraction")].add(kind)
        kinds["file"].add(kind)
    pattern = (r"\b(this|that|the previous|the earlier|the current|the latest|my latest|my previous|the first|the second|the selected|"
               r"an?|the|my)\s+(?:(attached|uploaded)\s+)?(document|project|workflow|result|analysis|file|video|image|audio|data|dataset|report|answer|recording)\b")
    for match in re.finditer(pattern, text, re.I):
        qualifier, uploaded, noun = match.groups()
        if qualifier.lower() in {"the", "my", "a", "an"} and not uploaded:
            continue
        refs = {(s.id, s.version) for s in intake.sources if s.kind in kinds[noun.lower()]}
        if intake.conversation_anchor and noun.lower() in ("answer", "analysis", "result"):
            refs = {(s.id, s.version) for s in intake.sources if s.kind == "conversation_turn"}
        ordinal = qualifier.lower() == "the second"
        if len(refs) != (2 if ordinal else 1):
            questions["source_evidence"] = (
                "Select exactly two ordered references for the second document, or revise the wording."
                if ordinal else f"Select one exact {noun.lower()} for “{match[0]}” or revise the reference.")
            break
    versions = {}
    for ref in intake.sources:
        versions.setdefault((ref.kind, ref.id), set()).add(ref.version)
    if any(len(values) > 1 for values in versions.values()):
        questions["source_evidence"] = "Choose one revision per source before planning."
    if re.search(r"\b(?:the|this|my) previous version\b", text, re.I) and len(intake.sources) != 1:
        questions["source_evidence"] = "Select the exact earlier revision. A current version cannot stand in for it."
    if re.search(r"^(?:please )?(?:use|run|delegate to) (?:the|my) existing agent\b", text, re.I):
        questions["objective_conflict"] = "A saved fixture cannot run a live objective. Revise the assignment or choose a supported operation."
    if not intake.deliverables:
        parts = assess_objective(text).deliverables
        if any(item.required and any(not parts[i].required for i in item.after) for item in parts):
            questions["objective_conflict"] = (
                "A required output depends on optional work. Make its input required or revise the dependency."
            )
    policy = "\n".join([text, *intake.constraints])
    for label, cap in (("input tokens", intake.ceilings.local_input_tokens),
                       ("output tokens", intake.ceilings.local_output_tokens),
                       ("artifact bytes", intake.ceilings.artifact_bytes)):
        minimum = re.search(r"\bat least ([0-9]{1,12}) " + label + r"\b", policy, re.I)
        if minimum and cap is not None and int(minimum[1]) > cap:
            questions["objective_conflict"] = f"Reduce the requested minimum or revise the ceiling for {label}."
    for metric in ("input tokens", "output tokens", "artifact bytes", "seconds", "minutes", "words"):
        bounds = re.findall(r"\b(at least|at most|no more than|exactly) (\d{1,12}) " + metric + r"\b", policy, re.I)
        lower = [int(n) for term, n in bounds if term.lower() in {"at least", "exactly"}]
        upper = [int(n) for term, n in bounds if term.lower() != "at least"]
        if lower and upper and max(lower) > min(upper) and (not intake.deliverables or intake.continue_after_interpretation):
            questions["objective_conflict"] = f"Specify compatible {metric} limits or assign separate limits to each deliverable."
    for action in ("publish", "send", "deploy", "upload", "delegate", "execute", "modify", "delete", "share", "translate"):
        if (re.search(r"(?:^|[.;\n])\s*(?:please )?" + action + r"\b", policy, re.I)
                and re.search(r"\b(?:never|do not|don't) " + action + r"\b", policy, re.I)):
            questions["objective_conflict"] = f"Resolve contradictory instructions about whether to {action}."

    local = re.search(r"\b(?:local[- ]only|offline only|no cloud|never (?:upload|transfer)|do not use gemini)\b", policy, re.I)
    hosted = re.search(r"(?:^|\n)\s*(?:please )?(?:use|require) (?:only )?gemini\b", policy, re.I)
    if intake.interpretation_only and re.search(r"\b(?:no planning call|answer directly|do not (?:delegate|interpret))\b", policy, re.I):
        questions["objective_conflict"] = "Remove the interpretation step or revise the direct execution instruction."
    if intake.continue_after_interpretation and re.search(r"\b(?:gemini only|only gemini|no local (?:models?|inference))\b", policy, re.I):
        questions["objective_conflict"] = "This interpretation graph needs local inference. Choose a compatible route or revise the restriction."
    for item in intake.deliverables:
        if not item.required:
            continue
        formats = set(re.findall(r"\b(json|csv|pdf|markdown|html|tsv) only\b",
                                 (item.outcome + " " + item.completion).casefold()))
        if len(formats) > 1:
            questions["objective_conflict"] = f"Choose one exclusive format for {item.id} or split the output."
    conflict = (local and intake.privacy != "local_only") or (hosted and intake.privacy == "local_only")
    if conflict:
        questions["objective_conflict"] = "Revise the privacy setting or conflicting model instruction. No hosted transfer is authorized."
    elif explicit_requirement_conflict(intake.deliverables, intake.exclusions) or (
            {t.casefold().strip() for t in intake.constraints} & {t.casefold().strip() for t in intake.exclusions}):
        questions["objective_conflict"] = "Revise the requirement that is also excluded."
    elif len(set(re.findall(r"\b(json|csv|pdf|markdown|html) only\b", policy.casefold()))) > 1 and (not intake.deliverables or intake.continue_after_interpretation):
        questions["objective_conflict"] = "Specify separate deliverables or choose one exclusive output format."
    return questions


def followup_reference(subject):
    raw = subject.encode()
    if len(raw) <= 200:
        return subject
    return "Perform the full retained instructions SHA256 " + sha256(raw).hexdigest()


def interpretation_constraint(subject):
    assessment = assess_objective(subject)
    parts = assessment.deliverables
    if assessment.strategy != "assess_team" or not 2 <= len(parts) <= 12:
        return None
    spans = []
    cursor = 0
    for part in parts:
        start = subject.find(part.clause, cursor)
        if start < 0:
            return None
        cursor = start + len(part.clause)
        spans.append([start, cursor])
    if len(parts) > 6:
        return ('Interpret. JSON {"v":1,"rows":[[start,end,"intent",[parent indexes],false]]}. '
                'Per span, 0-based. Flag ambiguity. ' +
                ",".join([*DOMAINS, *MEDIA, "question", "unclassified"]) + " " + str(spans).replace(" ", ""))
    return ("Interpret only, no execution. JSON: "
            '{"v":1,"rows":[[start,end,"intent",[earlier row indexes],false]]}. '
            "Row per span in order. Flag ambiguity. "
            "Zero based. Intent: " +
            ",".join([*DOMAINS, *MEDIA, "question", "unclassified"]) + ". Spans " + str(spans).replace(" ", ""))


def post_release_clarification_questions(intake, plan):
    """Identify clarification targets after release without rewriting evidence.

    Returns a dict of clarification key to question text for unresolved or
    optional deliverables. Released evidence is never a clarification target.
    """
    questions = {}
    deliverables = intake.deliverables or []
    for index, item in enumerate(deliverables):
        if item.required:
            continue
        key = f"optional_{item.id}"
        questions[key] = f"Clarify optional deliverable '{item.outcome}': {item.completion[:200]}"
    requirements = plan.get("requirements", [])
    for item in requirements:
        if item.get("required"):
            continue
        when = item.get("when")
        if when:
            key = f"conditional_{item['id']}"
            questions[key] = f"Conditional work '{item['outcome']}' depends on released condition: {when.get('field', '')} {when.get('op', '')}"
    if plan.get("compaction"):
        groups = plan["compaction"].get("groups", [])
        if groups:
            questions["compaction_review"] = "Review staged local evidence groups before final synthesis."
    if plan.get("blockers"):
        for blocker in plan["blockers"]:
            if blocker in {"operation_clarification_required", "graph_operation_review_required"}:
                questions[f"blocker_{blocker}"] = f"Resolve reviewed blocker: {blocker.replace('_', ' ')}."
    return questions


def validate_interpretation(subject, output):
    import json

    def unique(pairs):
        if len(dict(pairs)) != len(pairs):
            raise ValueError("Repeated field")
        return dict(pairs)

    if not interpretation_constraint(subject) or len(output.encode()) > 4096:
        raise ValueError("Unsupported interpretation scope")
    data = json.loads(output, object_pairs_hook=unique)
    parts = assess_objective(subject).deliverables
    if (type(data) is not dict or set(data) != {"v", "rows"} or type(data["v"]) is not int
            or data["v"] != 1 or type(data["rows"]) is not list or len(data["rows"]) != len(parts)):
        raise ValueError("Incomplete interpretation")
    result = []
    cursor = 0
    for index, (part, row) in enumerate(zip(parts, data["rows"], strict=True)):
        if type(row) is not list or len(row) != 5:
            raise ValueError("Invalid interpretation row")
        start, end, intent, deps, ambiguous = row
        if (type(start) is not int or type(end) is not int or start != subject.find(part.clause, cursor)
                or end != start + len(part.clause) or not isinstance(intent, str)
                or intent not in {*DOMAINS, *MEDIA, "question", "unclassified"}
                or type(ambiguous) is not bool or type(deps) is not list
                or any(type(d) is not int or not 0 <= d < index or
                       (part.required and not parts[d].required) for d in deps)
                or len(set(deps)) != len(deps) or not set(part.after).issubset(deps)):
            raise ValueError("Changed scope or dependencies")
        cursor = end
        result.append({"anchor": [start, end], "intent": intent, "required": part.required,
                       "after": deps, "ambiguous": ambiguous, "evidence": part.evidence_requested})
    return result
