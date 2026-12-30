"""Offline-only regression coverage for migration staging, without a database."""
import re
import unittest
from unittest.mock import patch

from stage_migrations import (
    COLLISION_FORWARD_VERSION, COLLISION_SOURCES, COLLISION_VERSION, History, SOURCE,
    HISTORICAL_SOURCE_PATCHES, PLPGSQL_SOURCES, WORKSPACE_REPLAY_SOURCES,
    prepare_sources, read_regular, repair_rpc_signatures, sql_digest,
)


class StagedMigrations(unittest.TestCase):
    def test_prepare_first_replay(self):
        staged = prepare_sources(SOURCE / "migrations", None, True)
        self.assertEqual(len(staged), len({entry.output.split("_")[0] for entry in staged}))
        for entry in staged:
            self.assertNotIn(b"private.workspaces", entry.data)
            if entry.original not in WORKSPACE_REPLAY_SOURCES:
                continue
            self.assertEqual(entry.source_repair, "canonical-workspace-rpc-replay-v2")
            self.assertNotIn(b"end if.\n", entry.data)
            self.assertNotRegex(entry.data, rb"errcode='[0-9]{3}'")
            source = (SOURCE / "migrations" / entry.original).read_bytes().replace(b"\r\n", b"\n")
            # Compare the full set of privilege operations and grantees,
            # ignoring only the argument selectors and whitespace.
            acl = rb"^(grant execute|revoke all) on function ([\w.]+)\([^)]*\) ([^;]+);"
            self.assertEqual(re.findall(acl, source, re.M), re.findall(acl, entry.data, re.M))
            self.assertEqual(entry.data, repair_rpc_signatures(entry.data))

    def test_applied_files_stay_byte_identical(self):
        first = "20261214066000_graph_media_nodes.sql"
        second = next(name for name in COLLISION_SOURCES if name != first)
        rows = {COLLISION_VERSION: {"name": first[:-4], "source_git_blob_sha": COLLISION_SOURCES[first]},
                COLLISION_FORWARD_VERSION: {"name": second[:-4], "source_git_blob_sha": COLLISION_SOURCES[second]}}
        applied = dict(WORKSPACE_REPLAY_SOURCES)
        for sources in (PLPGSQL_SOURCES, HISTORICAL_SOURCE_PATCHES):
            applied.update({name: value[0] for name, value in sources.items()})
        for name, digest in applied.items():
            rows[name.split("_")[0]] = {"name": name[:-4], "source_git_blob_sha": digest}
        staged = prepare_sources(SOURCE / "migrations", History(rows, "fixture", "fixture"), False)
        for entry in staged:
            if entry.original in applied:
                self.assertIsNone(entry.source_repair)
                self.assertEqual(entry.data, (SOURCE / "migrations" / entry.original).read_bytes())

    def test_graph_and_neural_repairs_keep_wire_and_access_contracts(self):
        staged = prepare_sources(SOURCE / "migrations", None, True)
        for entry in staged:
            if entry.original not in PLPGSQL_SOURCES and entry.original not in HISTORICAL_SOURCE_PATCHES:
                continue
            source = (SOURCE / "migrations" / entry.original).read_bytes().replace(b"\r\n", b"\n")
            self.assertNotEqual(source, entry.data)
            self.assertIsNotNone(entry.source_repair)
            for pattern in (rb"'(?:''|[^'\n])*'", rb"^(?:grant|revoke) [^;]+;"):
                self.assertEqual(re.findall(pattern, source, re.M), re.findall(pattern, entry.data, re.M),
                                 entry.original)
        sql = {e.original[:14]: e.data for e in staged}
        self.assertIn(b"reviewed_authorization#>>'{selection,prompt}'", sql["20261216017400"])
        self.assertIn(b"seconds<(case when", sql["20261215000900"])
        self.assertIn(b"is distinct from (case original_format", sql["20261215002600"])
        self.assertIn(b"create or replace function public.neural_jobs(", sql["20261216000100"])
        self.assertNotIn(b"rename to neural_jobs_before_invocation_settlement", sql["20261216000100"])
        self.assertIn(b"revision_json->'plan'", sql["20261216000500"])
        self.assertNotIn(b"stopped using (dispatch_id)", sql["20261216004900"])

    def test_refuse_unreviewed_plpgsql_source(self):
        name = "20261216017400_evidence_release_chain.sql"

        def changed(path):
            return read_regular(path) + (b" -- changed" if path.name == name else b"")

        with patch("stage_migrations.read_regular", changed), self.assertRaisesRegex(ValueError, name):
            prepare_sources(SOURCE / "migrations", None, True)

    def test_pending_replay_accepts_only_known_prefix(self):
        migrations = SOURCE / "migrations"
        entries = prepare_sources(migrations, None, True)
        rows = {}
        for index, entry in enumerate(entries, 1):
            version, name = entry.output[:-4].split("_", 1)
            rows[version] = {"name": name, "source_git_blob_sha": entry.source_blob,
                             "normalized_sha256": sql_digest(entry.data)}
            if index == 16 or version == "20261216017400":
                pending = prepare_sources(migrations, History(rows, "fixture", "fixture"), False, pending_only=True)
                self.assertEqual([(s.output, s.data) for s in pending],
                                 [(s.output, s.data) for s in entries[index:]])
        rows["20261216017400"]["normalized_sha256"] = "0" * 64
        with self.assertRaisesRegex(ValueError, "SQL differs at 20261216017400"):
            prepare_sources(migrations, History(rows, "fixture", "fixture"), False, pending_only=True)

    def test_ambiguous_grants_do_not_get_rewritten(self):
        with self.assertRaisesRegex(ValueError, "Ambiguous"):
            repair_rpc_signatures(b"create function private.example(p_id uuid) returns jsonb\n"
                                  b"grant execute on function private.example(text) to authenticated;")


if __name__ == "__main__":
    unittest.main()
