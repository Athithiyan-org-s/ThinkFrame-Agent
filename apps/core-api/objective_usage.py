"""Read-only observations for the admitted objective, outside its reviewed plan."""
from typing import Annotated, Literal
from uuid import UUID

from fastapi import HTTPException
from pydantic import AwareDatetime, BaseModel, ConfigDict, Field, StrictInt, field_validator, model_validator

from offline_api import rpc

Count = Annotated[StrictInt, Field(ge=0, le=2**53 - 1)]


class RetainedUsage(BaseModel):
    model_config = ConfigDict(extra="forbid")

    id: UUID
    workspace_id: UUID
    actor_id: UUID
    proposal_id: UUID
    observed_at: AwareDatetime
    known_attempts: Count
    timed_attempts: Count
    recorded_worker_ms: Count | None
    lease_ms: Count | None
    open_holds: Count
    open_speech_holds: Count
    closed_hold_ms: Count | None
    measured_cpu_ms: None
    gpu_utilization: None
    result_json_bytes: Count
    specialist_json_bytes: Count
    checkpoint_bytes: Count
    media_bytes: Count
    caption_revision_bytes: Count
    media_reserved_bytes: Count | None
    media_limit_bytes: Count | None

    @field_validator("observed_at", mode="before")
    @classmethod
    def timestamp(cls, value):
        if not isinstance(value, str) or "T" not in value:
            raise ValueError("Expected observation timestamp")
        return value

    @model_validator(mode="after")
    def coherent(self):
        if (self.timed_attempts > self.known_attempts or self.open_speech_holds > self.open_holds
                or (self.recorded_worker_ms is None) != (self.timed_attempts == 0)
                or (self.media_reserved_bytes is None) != (self.media_limit_bytes is None)
                or self.media_reserved_bytes is not None and self.media_reserved_bytes > self.media_limit_bytes):
            raise ValueError("Inconsistent retained usage")
        return self

    def notes(self):
        notes = [
            f"Retained result JSON {self.result_json_bytes} bytes · specialist results "
            f"{self.specialist_json_bytes} bytes · media {self.media_bytes} bytes · "
            f"checkpoints {self.checkpoint_bytes} bytes · caption revisions {self.caption_revision_bytes} bytes"
        ]
        if self.media_reserved_bytes is not None:
            notes.append(f"Media ledger reserves {self.media_reserved_bytes} of {self.media_limit_bytes} bytes. "
                         "Reservations overlap retained bytes.")
        notes.append(f"Open compute holds {self.open_holds} including speech {self.open_speech_holds} · "
                     f"timed attempts {self.timed_attempts} of {self.known_attempts} retained · "
                     + (f"{self.recorded_worker_ms} ms recorded worker time"
                        if self.recorded_worker_ms is not None else "worker time unknown"))
        notes.append(f"Lease time {duration(self.lease_ms)} · closed holds {duration(self.closed_hold_ms)} · "
                     "physical CPU time and GPU utilization unavailable")
        return notes


def duration(ms):
    return "unknown" if ms is None else f"{ms} ms"


async def attach_usage(proposals, upstream, headers, scope, actor):
    for entry in proposals:
        entry.pop("resource_observation", None)
        entry.pop("evidence_usage", None)
        entry.pop("evidence_summary", None)
    if not proposals:
        return
    proposal = proposals[-1]  # objective_plan_review orders by increasing revision
    if proposal.get("state") != "accepted" or not proposal.get("plan"):
        return
    try:
        raw = await rpc(upstream, headers, "objective_retained_usage", scope, dict)
        if not raw:  # Acceptance alone does not admit work.
            return
        usage = RetainedUsage.model_validate(raw)
        if (str(usage.id), str(usage.workspace_id), str(usage.actor_id), str(usage.proposal_id)) != (
                scope["p_id"], scope["p_workspace"], str(actor), proposal["id"]):
            raise ValueError("Usage scope changed")
    except (ValueError, HTTPException):
        proposal["review_notes"].append("Resource observations unavailable.")
        return
    proposal["resource_observation"] = usage.model_dump(mode="json", exclude={"actor_id", "id", "workspace_id"})
    proposal["review_notes"].extend(usage.notes())
    if proposal["plan"].get("sources") and proposal["plan"].get("context_digest"):
        try:
            raw = await rpc(upstream, headers, "objective_evidence_usage", {
                **scope, "p_proposal": proposal["id"], "p_digest": proposal["digest"],
            }, dict)
            trace = EvidenceUsage.model_validate(raw)
            summary, notes = trace.describe(usage, proposals)
        except (KeyError, ValueError, AttributeError, IndexError, TypeError, HTTPException):
            proposal["review_notes"].append("Local evidence measurements unavailable.")
            return
        proposal["evidence_usage"] = trace.model_dump(mode="json", exclude={"actor_id", "workspace_id", "id"})
        proposal["evidence_summary"] = summary
        proposal["review_notes"].extend(notes)


class Prompt(BaseModel, extra="forbid"):
    state: Literal["reserved", "published", "preflight", "dispatched", "settled", "uncertain"]
    input_tokens: StrictInt = Field(ge=1, le=4096)
    output_reserved: StrictInt = Field(ge=1, le=512)
    output_tokens: StrictInt | None = Field(ge=1, le=512)

    @model_validator(mode="after")
    def settlement(self):
        if ((self.state == "settled") != (self.output_tokens is not None)
                or self.output_tokens is not None and self.output_tokens > self.output_reserved):
            raise ValueError("Inconsistent prompt settlement")
        return self


class Receipt(BaseModel, extra="forbid"):
    node: str = Field(pattern=r"^(root|work_([1-9]|10|11))$")
    positions: list[StrictInt] = Field(min_length=1, max_length=12)
    prompt: Prompt | None


class Edit(BaseModel, extra="forbid"):
    proposal_id: UUID
    applied_version: StrictInt = Field(ge=2, le=15)


class Release(BaseModel, extra="forbid"):
    node: str = Field(pattern=r"^(finish|work_([1-9]|10|11))$")
    parents: list[str] = Field(min_length=1, max_length=11)
    prompt: Prompt


class EvidenceUsage(BaseModel, extra="forbid"):
    workspace_id: UUID
    actor_id: UUID
    id: UUID
    proposal_id: UUID
    digest: str = Field(pattern="^[0-9a-f]{64}$")
    intake_version: StrictInt = Field(ge=1, le=16)
    edits: list[Edit] = Field(max_length=6)
    receipts: list[Receipt] = Field(min_length=1, max_length=12)

    release_chain: list[Release] | None = Field(default=None, max_length=12)

    def released_coverage(self, plan, targets):
        """Follow confirmed inputs, never inferred edges from the planned DAG."""
        definitions = plan["route_graph"]["tasks"]
        order = {item["id"]: index for index, item in enumerate(definitions)}
        if (not definitions or len(order) != len(definitions) or definitions[-1]["id"] != "finish"
                or "root" in targets or not set(targets).issubset(order)):
            raise ValueError("Unexpected local release graph")
        inputs = {receipt.node: receipt.prompt for receipt in self.receipts}
        coverage = {"planner": set()}
        previous = -1
        notes = []
        for release in self.release_chain:
            index = order[release.node]
            definition = definitions[index]
            parents = release.parents
            expected = definition["after"] or ["planner"]
            if (index <= previous or definition["action"] != "local" or release.prompt.state != "settled"
                    or len(set(parents)) != len(parents) or not set(parents).issubset(coverage)
                    or [name for name in expected if name in parents] != parents
                    or release.node != "finish" and parents != expected
                    or release.node in inputs and inputs[release.node] != release.prompt):
                raise ValueError("Inconsistent released evidence")
            previous = index
            covered = set(targets.get(release.node, []))
            for parent in parents:
                covered.update(coverage[parent])
            coverage[release.node] = covered
            position_text = ", ".join(map(str, sorted(covered))) or "none"
            notes.append(f"{release.node} released · received from {', '.join(parents)} · "
                         f"linked source positions {position_text} · {release.prompt.input_tokens} input and "
                         f"{release.prompt.output_tokens} output tokens")
        if "finish" not in coverage:
            return "no confirmed synthesis chain", notes
        missing = set().union(*targets.values()) - coverage["finish"]
        if missing:
            notes.append("No confirmed path to synthesis for positions " + ", ".join(map(str, sorted(missing))))
        notes.append("Links show which released results reached synthesis. They do not establish factual accuracy.")
        return f"{len(coverage['finish'])} of {len(plan['sources'])} sources linked to synthesis", notes

    def describe(self, usage, proposals):
        latest = proposals[-1]
        if (self.id, self.workspace_id, self.actor_id, self.proposal_id, self.digest, self.intake_version) != (
                usage.id, usage.workspace_id, usage.actor_id, usage.proposal_id, latest["digest"], latest["intake_version"]):
            raise ValueError("Changed evidence scope")
        sources = latest["plan"]["sources"]
        targets = {}
        for pos, source in enumerate(sources, 1):
            targets.setdefault(source.get("assigned_to") or "root", []).append(pos)
        if ("root" in targets and len(targets) > 1
                or list(targets.items()) != [(r.node, r.positions) for r in self.receipts]):
            raise ValueError("Changed evidence assignments")

        notes = []
        previous = 0
        for edit in self.edits:
            prior = next((p for p in proposals[:-1] if p["id"] == str(edit.proposal_id)), None)
            if (not prior or prior["state"] != "superseded" or prior["applied_version"] != edit.applied_version
                    or prior["intake_version"] + 1 != edit.applied_version
                    or not previous < edit.applied_version <= self.intake_version):
                raise ValueError("Missing applied edit")
            previous = edit.applied_version
            stage = prior["compaction_review"]
            for original, current in zip(prior["plan"]["sources"], sources, strict=True):
                if any(original.get(k) != current.get(k)
                       for k in ("id", "kind", "version", "digest", "ordinal", "retrieval")):
                    raise ValueError("Edited source replaced")
            if "groups" in stage:
                if {g["assigned_to"]: g["positions"] for g in stage["groups"]} != targets:
                    raise ValueError("Changed group assignments")
                label = "source assignments"
            else:
                for span in stage["ranges"]:
                    index = span["position"] - 1
                    if sources[index]["excerpt"] != prior["plan"]["sources"][index]["suggestion"]:
                        raise ValueError("Changed reviewed excerpt")
                label = "reviewed excerpts"
            notes.append(f"Intake version {previous} · {label} retained from plan {prior['revision']}.")

        settled = []
        for receipt in self.receipts:
            label = f"{receipt.node} · source positions {', '.join(map(str, receipt.positions))}"
            prompt = receipt.prompt
            if prompt is None:
                notes.append(f"{label} · no current prompt receipt")
                continue
            if prompt.state == "settled":
                settled.append(prompt)
            observed = str(prompt.output_tokens) if prompt.output_tokens is not None else "unknown"
            notes.append(f"{label} · {prompt.state} · measured input {prompt.input_tokens} tokens · "
                         f"reserved output {prompt.output_reserved} tokens · observed output {observed}")
        summary = f"Local evidence · {len(settled)} of {len(targets)} prompts settled"
        if settled:
            summary += (f" · {sum(p.input_tokens for p in settled)} input and "
                        f"{sum(p.output_tokens for p in settled)} output tokens settled")
        notes.append("Counts cover whole local prompts. Settlement alone does not confirm a released result.")
        if self.release_chain is not None:
            coverage, details = self.released_coverage(latest["plan"], targets)
            summary += " · " + coverage
            notes.extend(details)
        return summary, notes
