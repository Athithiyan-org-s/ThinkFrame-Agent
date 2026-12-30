"""Prepare offline migration sources without changing a database or source history.

Duplicate identities require an explicit empty-database declaration or a current,
complete, operator-supplied history snapshot. This utility never applies SQL.
"""
from __future__ import annotations

import argparse
from collections import defaultdict
from dataclasses import dataclass, field
from datetime import UTC, datetime, timedelta
import hashlib
import json
from pathlib import Path
import re

SOURCE = Path(__file__).resolve().parents[1] / "supabase"
HISTORICAL_REPAIRS = {
    "20261214028000_private_media_formats.sql": (
        "e36f4e3913f827457b0db03fb1dff86ba4fbfe74", "20261214042000_private_formats_repair.sql"),
    "20261214029000_objective_aggregate_caps.sql": (
        "1784b1ef15882a4d1f6d0e3e44cf9c8f31dc9ba8", "20261214040000_hosted_budget_repair.sql"),
    "20261214062000_gemini_token_count_evidence.sql": (
        "324155125b6fc4743f361f34cb4b9e63eb7e2fdf", "20261215000700_gemini_count_contract_repair.sql"),
}
REPAIRED_BLOBS = {
    "20261214028000_private_media_formats.sql": "4e6eba59f228a2f2559e58abe1c45b14c8069d81",
    "20261214029000_objective_aggregate_caps.sql": "960ca096b679873e89d1b92084b71b19e7904fb5",
}
# Apply each repair only to an unapplied offline copy. The complete
# original blob must match before touching bytes.
WORKSPACE_REPLAY_SOURCES = {
    "20261216011200_objective_specialist_registry_coverage.sql": "b29534db474f36d967649272b9e09887de037c6a",
    "20261216011300_objective_connector_authorization.sql": "3618d7d262cf345d91cc16d27b12b7b93b143fb8",
    "20261216011500_objective_staged_storage_aggregate.sql": "1545d7fa82cf9bc45762a28c9c5141ac9b3092f9",
    "20261216012000_objective_capability_registry.sql": "d29d52d5137585fb6a33f671460f180f9a0deaaf",
    "20261216012800_agent_team_coordination.sql": "12e1711e2f07533cfdab186a485f0d33253e138e",
    "20261216012900_hf_model_registry.sql": "64a1cb1c65ac5e219ad709a3a0ddf028bd1aeb0a",
    "20261216013000_compute_optimizer_hardware.sql": "29e7d6172d8ccf987ec78b252ade9a0906f827ad",
    "20261216013100_model_router_routing.sql": "3afec2ca32dcb3c8f39ca52eebb134fcdee32d37",
    "20261216013200_autonomous_execution.sql": "c8cf8285ed204fefa36e64fcfd3e6544567cef2b",
    "20261216013300_persistent_memory_system.sql": "c97017ff2c267106b3748add3aec0e3fb1e1492f",
    "20261216013400_context_engineering.sql": "6fc6c34802b38f9a4e43034b4039eb263edefead",
    "20261216013500_workflow_scheduler.sql": "fc63e2d4ad202193c54a818eabcad8e11afe41fc",
    "20261216013600_document_intelligence_artifacts.sql": "c464b446c714a2a6152463d72aa3b83c34afec5c",
    "20261216013700_data_analysis_visualization.sql": "4ed87ecd5fd2f0811b7acc470aac3fd3c0902461",
    "20261216013800_image_intelligence_vision.sql": "c716e367b82b3cefc848ea7795f54f5620c56541",
    "20261216013900_audio_intelligence_voice.sql": "0002eb7656e6ec3f5c38674c1902f464414d5239",
    "20261216014000_video_intelligence.sql": "051f4b94b59412b3035f32e2885dc53b666269f0",
    "20261216014100_mcp_tools_integration.sql": "40459c399fda4d5bbcdb978ab7fdbfc9358a193d",
    "20261216014300_aai_pipeline.sql": "bc97b614e6f26a39903df8a70b9a242c71dd1e9c",
    "20261216014400_aai_execution.sql": "abb81b2138ffbd0c5b16027c4d65f06ee9d7460e",
    "20261216014500_autonomous_execution_lifecycle.sql": "a3beb2cd6758b32b4ba88da9987416b5e8847cb1",
}

# PostgreSQL 17 reserves AUTHORIZATION. Match only the local declarations,
# assignments and reads identified in these exact sources. Keep wire keys,
# messages, function signatures and grant statements byte-identical.
AUTHORIZATION_LOCAL = re.compile(rb"\bauthorization(?=:=|->|#>>| is null| text;| jsonb;|[,)])")
PLPGSQL_SOURCES = {
    "20261215000600_graph_media_authorization.sql": ("5873e03215cc5b658b03dce8c9da906a57a18c1b", 11),
    "20261215000900_graph_model_authorization.sql": ("0296a43a1fb60abcc5ae6f6e917cd92f05bb3731", 4),
    "20261215001000_caption_revisions.sql": ("247974aaa5fc29e5bc06a755112a4586f85fb1ca", 0),
    "20261215001300_workspace_entitlements.sql": ("ec9bb1e4d1ee69a42f87540e9d90fc963ddd76b6", 0),
    "20261215001400_longform_media_chunks.sql": ("8b2696bd176eecdcff5222d43e2b2947ab4d97d7", 5),
    "20261215001700_video_intervals.sql": ("7f0d150b283649b26c14740952565e745bfae900", 5),
    "20261215002100_caption_regeneration.sql": ("a2bd5425cdab3ca35d902840d84ff2185cfeb3a5", 0),
    "20261215002200_managed_model_training.sql": ("262413c4eb56367737ab2ea0c29bf7bafc74484c", 0),
    "20261215002600_longform_pcm_streaming.sql": ("e76386dc3278791ebca8a3dc11d43f7846b46a5b", 5),
    "20261216004200_graph_neural_checkpoint_reuse.sql": ("e549ff1ee152b5fd3b55655983c83e3564341645", 15),
    "20261216017400_evidence_release_chain.sql": ("76100c1937da3839680e005b0589024e3d80b369", 12),
}

# Group CASE so PL/pgSQL does not consume its THEN as the end of IF.
CAPTION_MIME = b"is distinct from case format when 'srt' then 'application/x-subrip' else 'text/vtt' end"
ORIGINAL_MIME = CAPTION_MIME.replace(b"case format", b"case original_format")
MEDIA_CONTAINER = b"is distinct from case p_source->>'mime' when 'audio/wav' then 'wav' else 'aiff' end"
RUNNING_JOB_OFFSET = b"case when exists(select 1 from private.durable_jobs where id=p_id and state='running') then 1 else 0 end"
PLPGSQL_CONDITIONS = {
    "20261215000900_graph_model_authorization.sql": (
        b"case when node_action='gemini' then 35 else 30 end",
        b"case when node->>'action'='gemini' then 35 else 30 end",
    ),
    "20261215001000_caption_revisions.sql": (ORIGINAL_MIME,),
    "20261215001300_workspace_entitlements.sql": (
        RUNNING_JOB_OFFSET,
        b"case key\n"
        b"      when 'daily_jobs' then 100000 when 'monthly_jobs' then 3100000 when 'member_daily_jobs' then 100000\n"
        b"      when 'concurrent_jobs' then 128 when 'media_jobs_monthly' then 3100000\n"
        b"      when 'local_input_tokens_monthly' then 9007199254740991 when 'local_output_tokens_monthly' then 9007199254740991\n"
        b"      when 'gemini_tokens_monthly' then 9007199254740991 else 9007199254740991 end",
    ),
    "20261215001400_longform_media_chunks.sql": (MEDIA_CONTAINER,),
    "20261215002100_caption_regeneration.sql": (CAPTION_MIME, ORIGINAL_MIME),
    "20261215002200_managed_model_training.sql": (RUNNING_JOB_OFFSET,),
    "20261215002600_longform_pcm_streaming.sql": (
        MEDIA_CONTAINER, CAPTION_MIME, ORIGINAL_MIME,
        b"case when p_manifest->>'container'='wav' then 44 else 54 end",
        b"case when limits->'version'='2'::jsonb then 1048576 else 131072 end",
    ),
}

HISTORICAL_SOURCE_PATCHES = {
    "20261214061000_specialist_prompt_dispatch.sql": (
        "2ebc3a5caedd4c1a1afd8d7502b96808a28475a0",
        "local-prompt-budget-delimiters-v1",
        (
            (b"set search_path='' as $\ndeclare r private.local_ai_runs%rowtype; root uuid;",
             b"set search_path='' as $$\ndeclare r private.local_ai_runs%rowtype; root uuid;"),
            (b"end\n$;\nrevoke all on function public.read_local_prompt_budget(uuid,uuid,bigint)",
             b"end\n$$;\nrevoke all on function public.read_local_prompt_budget(uuid,uuid,bigint)"),
        ),
    ),
    "20261215002300_internal_invoice_adjustments.sql": (
        "11f26ec9c90c367ceab076f09359b1cfdbfa055f",
        "invoice-condition-v1",
        (
            (b"case when key='note' then 240 else 80 end", b"(case when key='note' then 240 else 80 end)"),
        ),
    ),
    "20261216000100_neural_invocation_reconciliation.sql": (
        "af03765d5d137ef2c92ac00410bd4209dfadc1c9",
        "neural-reconciliation-wrapper-v1",
        (
            # Settlement already installed the private base. Replace only
            # its public wrapper, retaining the explicit revoke/grant below.
            (b"alter function public.neural_jobs(uuid,text,uuid,jsonb,text,integer,boolean)\n"
             b"  rename to neural_jobs_before_invocation_reconciliation;\n"
             b"alter function public.neural_jobs_before_invocation_reconciliation(uuid,text,uuid,jsonb,text,integer,boolean)\n"
             b"  set schema private;\n"
             b"alter function private.neural_jobs_before_invocation_reconciliation(uuid,text,uuid,jsonb,text,integer,boolean)\n"
             b"  rename to neural_jobs_before_invocation_settlement;\n", b""),
            (b"create function public.neural_jobs(", b"create or replace function public.neural_jobs("),
        ),
    ),
    "20261216000500_graph_cancellation_revision_continuity.sql": (
        "ea66a708d0e0cfcd20300f687cf89a00dec2ecb4",
        "graph-revision-alias-v1",
        (
            (b'graph_revisions) revision', b'graph_revisions) as revisions(revision_json)'),
            (b"revision->'plan'", b"revision_json->'plan'"),
            (b"revision->>'graph_digest'", b"revision_json->>'graph_digest'"),
        ),
    ),
    "20261216004900_neural_pretransfer_settlement.sql": (
        "3a3b6376aa51bd07e7ee458a08141a4136569bce",
        "neural-prevention-join-v1",
        (
            (b'stopped using (dispatch_id)', b'stopped on stopped.dispatch_id=h.dispatch_id'),
        ),
    ),
}
# Original SQL stays at its historical repository path. Only an offline copy is
# remapped, after the target's applied identity has been explicitly established.
COLLISION_VERSION = "20261214066000"
COLLISION_SOURCES = {
    "20261214066000_graph_media_nodes.sql": "a6077c874408bfb8053f8fb7f4a29bd499733b0a",
    "20261214066000_gemini_credential_verification.sql": "cc5eac2b6037067887adce0dbd8c8312468af42f",
}
COLLISION_FORWARD_VERSION = "20261215000100"
FILENAME = re.compile(r"(?P<version>[0-9]{14})_(?P<name>[a-zA-Z0-9_]+)[.]sql")
HISTORY_SCHEMA = "thinkframe.migration-history.v1"
CONTENT_HISTORY_SCHEMA = "thinkframe.migration-history.v2"
# Recorded version -> original workspace migration number. The fourth
# migration was recorded after the eighth, so order alone cannot identify it.
WORKSPACE_ALIASES = {
    "20261128090539": 1, "20261128090547": 2, "20261128090551": 3,
    "20261128090615": 5, "20261128090717": 6, "20261128091046": 7,
    "20261128091323": 8, "20261128093019": 4, "20261128093220": 9,
    "20261128093521": 10, "20261128094131": 11, "20261128094808": 12,
    "20261128095232": 13, "20261128100327": 14,
}


def sql_digest(data: bytes) -> str:
    """Match read_migration_history.sql without changing any internal whitespace."""
    return hashlib.sha256(data.replace(b"\r\n", b"\n").strip(b" \t\r\n")).hexdigest()


def git_blob(data: bytes) -> str:
    normalized = data.replace(b"\r\n", b"\n")
    framed = b"blob %d\0" % len(normalized) + normalized
    return hashlib.sha1(framed, usedforsecurity=False).hexdigest()


def unique_pairs(items: list[tuple[str, object]]) -> dict[str, object]:
    result: dict[str, object] = {}
    for key, value in items:
        if key in result:
            raise ValueError("Repeated history field")
        result[key] = value
    return result


def read_regular(path: Path, maximum: int = 4 * 1024 * 1024) -> bytes:
    if path.is_symlink() or not path.is_file():
        raise ValueError(f"Expected a regular source file: {path.name}")
    with path.open("rb") as stream:
        data = stream.read(maximum + 1)
    if len(data) > maximum:
        raise ValueError(f"Source file exceeds preparation bound: {path.name}")
    return data


@dataclass(frozen=True)
class History:
    rows: dict[str, dict[str, object]]
    digest: str
    observed_at: str


def read_history(path: Path, pending_for: str | None = None) -> History:
    raw = read_regular(path, 2 * 1024 * 1024)
    value = json.loads(raw, object_pairs_hook=unique_pairs)
    fields = {"schema", "target", "observed_at", "complete", "migrations"}
    row_fields = {"version", "name", "source_git_blob_sha"}
    schema = HISTORY_SCHEMA
    if pending_for is not None:
        schema = CONTENT_HISTORY_SCHEMA
        fields.add("row_count")
        row_fields.add("normalized_sha256")
    if (not isinstance(value, dict)
            or set(value) != fields
            or value["schema"] != schema or value["complete"] is not True
            or not isinstance(value["target"], str) or not 1 <= len(value["target"]) <= 200
            or not isinstance(value["observed_at"], str)
            or not isinstance(value["migrations"], list) or len(value["migrations"]) > 5000):
        raise ValueError("A complete, target-specific migration-history snapshot is required")
    if pending_for is not None:
        if not pending_for.strip() or value["target"] != pending_for:
            raise ValueError("History target does not match --pending-for")
        if (type(value["row_count"]) is not int or value["row_count"] != len(value["migrations"])
                or not value["migrations"]):
            raise ValueError("Expected a nonempty history with the complete recorded row count")
    observed = datetime.fromisoformat(value["observed_at"].replace("Z", "+00:00"))
    now = datetime.now(UTC)
    if (observed.tzinfo is None or not now - timedelta(hours=24) <= observed <= now + timedelta(minutes=5)):
        raise ValueError("Migration-history evidence is stale or has no timezone")
    rows: dict[str, dict[str, object]] = {}
    for row in value["migrations"]:
        if (not isinstance(row, dict) or not {"version", "name"} <= row.keys()
                or row.keys() - row_fields
                or not isinstance(row["version"], str) or not re.fullmatch(r"[0-9]{14}", row["version"])
                or not isinstance(row["name"], str) or not 1 <= len(row["name"]) <= 256
                or row["version"] in rows):
            raise ValueError("Invalid or repeated migration-history identity")
        if pending_for is not None:
            digest = row.get("normalized_sha256")
            if not isinstance(digest, str) or not re.fullmatch(r"[a-f0-9]{64}", digest):
                raise ValueError(f"Missing single-statement SQL evidence for {row['version']}")
        blob = row.get("source_git_blob_sha")
        if blob is not None and (not isinstance(blob, str) or not re.fullmatch(r"[a-f0-9]{40}", blob)):
            raise ValueError("Invalid migration-history source digest")
        rows[row["version"]] = row
    return History(rows, hashlib.sha256(raw).hexdigest(), value["observed_at"])


def collision_names(sources: dict[str, bytes], history: History | None, empty: bool) -> dict[str, str]:
    versions: dict[str, list[str]] = defaultdict(list)
    for name in sources:
        match = FILENAME.fullmatch(name)
        if match is None:
            raise ValueError(f"Unrecognized migration filename: {name}")
        versions[match["version"]].append(name)
    duplicates = {version: names for version, names in versions.items() if len(names) > 1}
    if not duplicates:
        return {}
    if (set(duplicates) != {COLLISION_VERSION}
            or set(duplicates[COLLISION_VERSION]) != set(COLLISION_SOURCES)):
        raise ValueError("Unrecognized duplicate migration identity; preserve it and reconcile explicitly")
    if any(git_blob(sources[name]) != digest for name, digest in COLLISION_SOURCES.items()):
        raise ValueError("Collision SQL changed; reconcile source digests before staging")
    if COLLISION_FORWARD_VERSION in versions:
        raise ValueError("Reserved collision output version is occupied by another source")
    if not empty and history is None:
        raise ValueError("66000 is ambiguous: supply --empty-database or --history; no source was renamed")

    applied = history.rows.get(COLLISION_VERSION) if history else None
    if applied is None:
        keep = "20261214066000_graph_media_nodes.sql"
        if history and COLLISION_FORWARD_VERSION in history.rows:
            raise ValueError("Forward collision identity exists without its original migration")
    else:
        candidates = [name for name, digest in COLLISION_SOURCES.items()
                      if applied.get("source_git_blob_sha") == digest]
        if len(candidates) != 1:
            raise ValueError("Applied 66000 needs its independently established original SQL blob; name alone is insufficient")
        keep = candidates[0]
        short_name = keep.split("_", 1)[1][:-4]
        if applied["name"] not in (short_name, keep[:-4]):
            raise ValueError("Applied collision name and SQL identity disagree")
    move = next(name for name in COLLISION_SOURCES if name != keep)
    target = COLLISION_FORWARD_VERSION + "_" + move.split("_", 1)[1]
    if history:
        forward = history.rows.get(COLLISION_FORWARD_VERSION)
        if forward is not None:
            if (forward.get("source_git_blob_sha") != COLLISION_SOURCES[move]
                    or forward["name"] not in (target.split("_", 1)[1][:-4], target[:-4], move[:-4])):
                raise ValueError("Applied forward collision identity conflicts with the retained SQL")
        elif history.rows and max(history.rows) >= COLLISION_FORWARD_VERSION:
            raise ValueError("Pending collision source needs a separately reviewed later version; do not backfill silently")
    return {move: target}


@dataclass(frozen=True)
class StagedSource:
    original: str
    output: str
    source_blob: str
    replacement: str | None
    data: bytes = field(repr=False)
    source_repair: str | None = None
    original_sql_digest: str | None = None


def pending_sources(entries: list[StagedSource], history: History) -> list[StagedSource]:
    """Omit only an unbroken, content-matched prefix in staged version order."""
    if len(history.rows) > len(entries):
        raise ValueError("Target contains migrations outside this source inventory")
    for version, entry in zip(sorted(history.rows), entries):
        expected, short = entry.output[:-4].split("_", 1)
        if version != expected:
            raise ValueError(f"History gap or unknown version: expected {expected}, found {version}")
        row = history.rows[version]
        name = row["name"]
        # The original workspace migrations retained their authoring timestamp
        # in the name when Supabase assigned a different recorded version.
        names = {short, entry.output[:-4], entry.original[:-4]}
        if version in WORKSPACE_ALIASES:
            names.add(f"20261128{WORKSPACE_ALIASES[version]:04d}00_{short}")
        if name not in names:
            raise ValueError(f"Recorded migration name disagrees at {version}")
        if row.get("source_git_blob_sha", entry.source_blob) != entry.source_blob:
            raise ValueError(f"Original SQL identity disagrees at {version}")
        digest = row.get("normalized_sha256")
        if not digest or digest not in (entry.original_sql_digest, sql_digest(entry.data)):
            raise ValueError(f"SQL differs at {version}. Reconcile the recorded source before staging")
    return entries[len(history.rows):]


def repair_scoped_wrappers(data: bytes) -> bytes:
    """Preserve public request parameters while calling the declared private ABI."""
    # These wrappers pass a public request UUID to implementations which
    # generate their own identifiers. Keep actor and workspace in position.
    for name, args in re.findall(rb"create function private\.(\w+_impl)\(([^)]*)\)", data):
        params = [p.strip().split()[0] for p in args.split(b",")]
        if params[:2] != [b"p_workspace", b"p_actor"]:
            continue
        call = re.compile(rb"(select private\." + name + rb"\(\s*)p_id,\s*p_workspace,\s*p_actor\b")
        if name in (b"register_agent_team_impl", b"authorize_agent_team_member_impl", b"validate_hf_model_impl"):
            data = call.sub(rb"\g<1>p_workspace, p_actor, p_id", data)
        else:
            data = call.sub(rb"\g<1>p_workspace, p_actor", data)
    return data


def repair_child_policies(data: bytes) -> bytes:
    # Child rows carry only a parent key. Scope through the existing owner
    # column on the parent, with active membership required for the workspace.
    for child, parent, foreign_key, owner in (
        (b"agent_team_members", b"agent_teams", b"team_id", b"actor_id"),
        (b"agent_team_results", b"agent_teams", b"team_id", b"actor_id"),
        (b"context_component_allocations", b"context_budget_allocations", b"budget_id", b"actor_id"),
        (b"artifact_versions", b"artifacts", b"artifact_id", b"owner_id"),
    ):
        policy = b"create policy " + child + b"_owner_policy on private." + child
        if policy not in data:
            continue
        start = data.index(policy) + len(policy)
        end = data.index(b";", start)
        data = (data[:start] + b"\n    for all to authenticated using (exists (\n"
                b"        select 1 from private." + parent + b" p where p.id = " + child + b"." + foreign_key +
                b"\n        and p." + owner + b" = auth.uid() and private.is_workspace_member(p.workspace_id)\n    ))"
                + data[end:])
    return data


def repair_memory_declarations(data: bytes) -> bytes:
    """Fix variable scope and types for the pinned memory migration."""
    data = data.replace(b"surviving_ids text[] := '{}';\n    mem_record jsonb;",
                        b"surviving_ids uuid[] := '{}';\n    similar_ids uuid[];\n    mem jsonb;\n    other jsonb;")
    data = data.replace(b"for mem_record in\n        select row_to_json(t) as mem",
                        b"for mem in\n        select row_to_json(t) as mem")
    data = data.replace(b"similar_ids text[] :=", b"similar_ids :=")
    data = data.replace(b"deduplicated_count integer := 0;", b"removed_count integer := 0;\n    mem_record record;")
    data = data.replace(b"removed_ids text[]", b"removed_ids uuid[]").replace(b"kept_ids text[]", b"kept_ids uuid[]")
    data = data.replace(b"content_hash := encode(digest(content,", b"content_hash := encode(digest(mem_record.content,")
    data = data.replace(b"encode(digest(", b"encode(extensions.digest(")
    # Keep the first live row, ordered deterministically even on timestamp ties.
    data = data.replace(b"select id, content, workspace_id, actor_id", b"select id, content, workspace_id, actor_id, created_at")
    data = data.replace(b"and id <> mem_record.id",
                        b"and (created_at,id) < (mem_record.created_at,mem_record.id) and not consolidated")
    data = data.replace(b"order by created_at\n", b"order by created_at,id\n")
    data = data.replace(b"and expires_at > statement_timestamp()\n            order by created_at,id",
                        b"and expires_at > statement_timestamp() and not consolidated\n            order by created_at,id")
    data = data.replace(b"    update private.persistent_memories\n    set consolidated = true,\n        provenance",
                        b"    with expired as (update private.persistent_memories\n    set consolidated = true,\n        provenance")
    return data.replace(b"returning id into expired_ids;\n\n    get diagnostics expired_count = row_count;",
                        b"returning id)\n    select count(*), coalesce(array_agg(id::text),'{}') "
                        b"into expired_count,expired_ids from expired;")


def repair_pinned_sql(name: str, data: bytes) -> bytes:
    """Handle syntax and declaration errors in the hash-checked first-replay files."""
    version = name.split("_", 1)[0]
    if version == "20261216012800":
        data = data.replace(b"select value from jsonb_array_elements(p_members) as m(member)",
                            b"select member from jsonb_array_elements(p_members) as m(member)")
        data = data.replace(b"member->", b"member_record->")
        data = data.replace(b"member_record->'capabilities'", b"array(select jsonb_array_elements_text(member_record->'capabilities'))")
    elif version == "20261216012900":
        data = data.replace(b"p_format text,p_size_bytes", b"p_format text,p_path text,p_size_bytes")
        data = data.replace(b"p_format,p_size_bytes", b"p_format,p_path,p_size_bytes")
    elif version == "20261216013000":
        data = data.replace(b"model_id", b"profile_id")
    elif version == "20261216013300":
        data = repair_memory_declarations(data)
    elif version == "20261216013600":
        data = data.replace(b"    workspace_id uuid not null,\n    owner_id uuid not null,\n    version integer",
                            b"    version integer")
        data = data.replace(b"encode(digest(", b"encode(extensions.digest(")
    elif version == "20261216013700":
        data = data.replace(b"p_min_val", b"p_min").replace(b"p_max_val", b"p_max").replace(b"p_unique_count", b"p_unique")
    elif version in ("20261216013800", "20261216013900"):
        data = data.replace(b"declare\n    model_id uuid;", b"declare\n    cap text;\n    model_id uuid;")
        data = data.replace(b"for cap in select value from jsonb_array_elements_text(p_capabilities) loop",
                            b"foreach cap in array p_capabilities loop")
        data = data.replace(b"raise exception 'Invalid capability: ' || cap",
                            b"raise exception 'Invalid capability: %', cap")
        data = data.replace(b"where model_id = p_model_id and workspace_id = p_workspace",
                            b"as m where m.model_id = p_model_id and m.workspace_id = p_workspace")
    elif version == "20261216014400":
        data = data.replace(b"end if.\n", b"end if;\n")
    return repair_rpc_signatures(repair_scoped_wrappers(repair_child_policies(data)))


def repair_rpc_signatures(data: bytes) -> bytes:
    """Match paired ACL statements to the definitions in a pinned offline copy.

    Only the simple unoverloaded declarations in these historical files are
    supported. Keep function bodies, grantees and the order of grants intact.
    """
    functions = re.findall(rb"create function ([a-z_]+\.[a-z_]+)\(([^)]*)\)\s*returns", data)
    for name, arguments in functions:
        types = []
        for argument in arguments.split(b","):
            match = re.fullmatch(rb"p_\w+ ([a-z]+(?:\[\]| precision)?)", argument.strip())
            if not match:
                break
            types.append(match[1])
        else:
            signature = b",".join(types)
            acl = re.compile(rb"(?m)^((?:revoke all|grant execute) on function " +
                             re.escape(name) + rb"\()([^)]*)(\))")
            selectors = acl.findall(data)
            if not selectors or all(args == signature for _, args, _ in selectors):
                continue
            if (len(selectors) != 2
                    or not selectors[0][0].startswith(b"revoke all")
                    or not selectors[1][0].startswith(b"grant execute")
                    or sum(candidate == name for candidate, _ in functions) != 1):
                raise ValueError(f"Ambiguous replay grants for {name!r}")
            data = acl.sub(lambda m: m[1] + signature + m[3], data)
    return data


def prepare_sources(migrations: Path, history: History | None, empty: bool,
                    *, pending_only: bool = False) -> list[StagedSource]:
    if migrations.is_symlink() or not migrations.is_dir():
        raise ValueError("Migration source directory is unavailable")
    sources = {path.name: read_regular(path) for path in sorted(migrations.glob("*.sql"))}
    if not sources:
        raise ValueError("No migration sources found")
    renamed = collision_names(sources, history, empty)
    # Render both possible identities in memory for comparison only. Recorded
    # files are excluded from pending output, never replaced on the target.
    if pending_only and (history is None or empty or not history.rows):
        raise ValueError("Pending preparation requires an existing target history")
    recorded = history.rows if history is not None and not pending_only else {}
    replacements: dict[str, str] = {}
    for name, (historical, repair) in HISTORICAL_REPAIRS.items():
        if name not in sources or repair not in sources:
            raise ValueError(f"Missing historical repair dependency: {name}")
        digest = git_blob(sources[name])
        if digest == historical:
            # Never replace SQL belonging to an already recorded identity.
            if name.split("_", 1)[0] not in recorded:
                replacements[name] = repair
        elif digest != REPAIRED_BLOBS.get(name):
            raise ValueError(f"Unrecognized {name}; preserve the source and reconcile it")
    patched: dict[str, bytes] = {}
    source_repairs: dict[str, str] = {}
    for name, (historical, repair, changes) in HISTORICAL_SOURCE_PATCHES.items():
        if name not in sources or git_blob(sources[name]) != historical:
            raise ValueError(f"Unrecognized {name}; preserve the source and reconcile it")
        if name.split("_", 1)[0] in recorded:
            continue
        data = sources[name].replace(b"\r\n", b"\n")
        for original, replacement in changes:
            if data.count(original) != 1:
                raise ValueError(f"Historical repair boundary changed: {name}")
            data = data.replace(original, replacement, 1)
        patched[name] = data
        source_repairs[name] = repair
    for name, (expected, count) in PLPGSQL_SOURCES.items():
        if name not in sources or git_blob(sources[name]) != expected:
            raise ValueError(f"PL/pgSQL source changed: {name}")
        if name.split("_", 1)[0] in recorded:
            continue
        data, changed = AUTHORIZATION_LOCAL.subn(
            b"reviewed_authorization", sources[name].replace(b"\r\n", b"\n")
        )
        if changed != count:
            raise ValueError(f"Unexpected authorization variable count: {name}")
        for expression in PLPGSQL_CONDITIONS.get(name, ()):
            if data.count(expression) != 1:
                raise ValueError(f"PL/pgSQL condition changed: {name}")
            data = data.replace(expression, expression.replace(b"case ", b"(case ", 1) + b")")
        patched[name] = data
        source_repairs[name] = "plpgsql-conditions-and-locals-v1"
    # Foreign keys must target the foundational relation before the first
    # affected migration runs. Never restage a recorded identity differently.
    for name, expected in WORKSPACE_REPLAY_SOURCES.items():
        if name not in sources or name.split("_", 1)[0] in recorded:
            continue
        if git_blob(sources[name]) != expected:
            raise ValueError(f"Workspace replay source changed: {name}")
        data = sources[name].replace(b"\r\n", b"\n")
        data = data.replace(b"references private.workspaces(id)", b"references public.workspaces(id)")
        # These three service-only routines have no auth.uid(). Check the
        # explicit actor and active membership, never an undefined table alias.
        data = data.replace(
            b"select into existing row_to_json(t)\n    from private.workspaces w\n"
            b"    where w.id = p_workspace and w.actor_id = p_actor\n    limit 1;",
            b"select to_jsonb(w.id) into existing from public.workspaces w\n"
            b"    where w.id = p_workspace and private.job_actor_allowed(w.id, p_actor);",
        )
        data = data.replace(
            b"from private.workspaces w\n        where w.id = p_workspace and w.actor_id = p_actor",
            b"from public.workspaces w\n        where w.id = p_workspace and private.is_workspace_member(w.id)",
        )
        data = data.replace(
            b"owner_id = auth.uid() or workspace_id = (\n"
            b"        select workspace_id from private.workspaces where id = workspace_id and actor_id = auth.uid()\n    )",
            b"owner_id = auth.uid() and (workspace_id is null or private.is_workspace_member(workspace_id))",
        )
        if b"private.workspaces" in data:
            raise ValueError(f"Unexpected workspace reference: {name}")
        data = repair_pinned_sql(name, data)
        # PL/pgSQL requires five-character SQLSTATE, not HTTP status codes.
        for code, state in ((b"403", b"42501"), (b"404", b"P0002"), (b"409", b"23505"), (b"422", b"22023")):
            data = data.replace(b"errcode='" + code + b"'", b"errcode='" + state + b"'")
        patched[name] = data
        source_repairs[name] = "canonical-workspace-rpc-replay-v2"
    # The original media file contains an interrupted seed predicate and
    # a second complete media arm. Check the history-selected output identity,
    # including the case where credentials already occupy the original slot.
    media = "20261214066000_graph_media_nodes.sql"
    media_version = renamed.get(media, media).split("_", 1)[0]
    if media in sources and media_version not in recorded:
        if git_blob(sources[media]) != COLLISION_SOURCES[media]:
            raise ValueError("Unknown historical graph media source")
        data = sources[media].replace(b"\r\n", b"\n")
        marker = b"        when 'media' then\n"
        if data.count(marker) != 2:
            raise ValueError("Unexpected graph media arm boundaries")
        prefix, interrupted, complete = data.split(marker)
        if (b"or coalesce(node->>'seed','') !~ '^[0-9]{1,10}\n" not in interrupted
                or b"or coalesce(node->>'seed','') !~ '^[0-9]{1,10}$'" not in complete):
            raise ValueError("Historical media seed boundary changed")
        patched[media] = prefix + marker + complete
        source_repairs[media] = "graph-media-interrupted-arm-v1"
    entries = [StagedSource(name, renamed.get(name, name), git_blob(data), replacements.get(name),
                            sources[replacements[name]] if name in replacements else patched.get(name, data),
                            source_repairs.get(name), sql_digest(data) if pending_only else None)
               for name, data in sources.items()]
    seen: set[str] = set()
    for entry in entries:
        version = entry.output.split("_", 1)[0]
        if version in seen:
            raise ValueError("Staged migration versions must be unique")
        seen.add(version)
    ordered = sorted(entries, key=lambda entry: entry.output)
    if pending_only and history is not None:
        return pending_sources(ordered, history)
    return ordered


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("destination", type=Path, help="New directory outside the checkout")
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--empty-database", action="store_true", help="Declare an empty first-replay target; prepares sources only")
    mode.add_argument("--history", type=Path, help="Current complete target history with original SQL identity for applied collisions")
    parser.add_argument("--pending-for", metavar="TARGET",
                        help="Use a v2 history snapshot to prepare only outstanding SQL for this target")
    args = parser.parse_args()
    pending = args.pending_for is not None
    if pending and args.history is None:
        parser.error("--pending-for requires --history")
    target = args.destination.resolve()
    if target.is_relative_to(SOURCE.parent) or target.exists():
        parser.error("Use a new workdir outside the checkout; existing destinations are never overwritten")
    try:
        history = read_history(args.history, args.pending_for) if args.history else None
        entries = prepare_sources(SOURCE / "migrations", history, args.empty_database, pending_only=pending)
        ancillary = {} if pending else {name: read_regular(SOURCE / name) for name in ("config.toml", "seed.sql")}
    except (OSError, ValueError, TypeError, KeyError, RecursionError) as exc:
        parser.error(str(exc))
    manifest = {
        "schema": "thinkframe.staged-migrations.v2",
        "mode": "empty-database" if args.empty_database else "history" if history else "legacy-first-replay",
        "history_sha256": history.digest if history else None,
        "history_observed_at": history.observed_at if history else None,
        "database_modified": False,
        "sources": [{"original": entry.original, "staged": entry.output,
                     "source_git_blob_sha": entry.source_blob, "replacement_source": entry.replacement,
                     "source_repair": entry.source_repair,
                     "staged_git_blob_sha": git_blob(entry.data),
                     "staged_sha256": hashlib.sha256(entry.data).hexdigest()} for entry in entries],
    }
    if pending and history is not None:
        manifest.update(schema="thinkframe.pending-migrations.v1", mode="pending",
                        target=args.pending_for, recorded_count=len(history.rows),
                        recorded_through=max(history.rows), pending_count=len(entries),
                        first_pending=entries[0].output if entries else None,
                        last_pending=entries[-1].output if entries else None)
    # All ambiguity and dependency checks finish before any output is written.
    target.mkdir(mode=0o700, exist_ok=False)
    incomplete = target / "PREPARATION_INCOMPLETE"
    incomplete.write_text("Do not use this directory until preparation completes.\n", encoding="utf-8")
    dest = target / "supabase"
    (dest / "migrations").mkdir(parents=True)
    for name, data in ancillary.items():
        (dest / name).write_bytes(data)
    for entry in entries:
        (dest / "migrations" / entry.output).write_bytes(entry.data)
    (target / "MIGRATION_SOURCE_MANIFEST.json").write_text(
        json.dumps(manifest, ensure_ascii=True, indent=2) + "\n", encoding="utf-8")
    incomplete.unlink()
    print("Prepared offline migration sources in", dest)
    if pending:
        print(len(entries), "pending migrations. First:", manifest["first_pending"])
    print("No database was contacted or changed. Original source identities remain intact.")


if __name__ == "__main__":
    main()
