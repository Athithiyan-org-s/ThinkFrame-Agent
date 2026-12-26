"""Offline-only regression coverage for migration staging, without a database."""
import re
import unittest

from stage_migrations import (
    COLLISION_FORWARD_VERSION, COLLISION_SOURCES, COLLISION_VERSION, History, SOURCE,
    WORKSPACE_REPLAY_SOURCES, prepare_sources, repair_rpc_signatures,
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
            source = (SOURCE / "migrations" / entry.original).read_bytes()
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
        for name, digest in WORKSPACE_REPLAY_SOURCES.items():
            rows[name.split("_")[0]] = {"name": name[:-4], "source_git_blob_sha": digest}
        staged = prepare_sources(SOURCE / "migrations", History(rows, "fixture", "fixture"), False)
        for entry in staged:
            if entry.original in WORKSPACE_REPLAY_SOURCES:
                self.assertIsNone(entry.source_repair)
                self.assertEqual(entry.data, (SOURCE / "migrations" / entry.original).read_bytes())

    def test_ambiguous_grants_do_not_get_rewritten(self):
        with self.assertRaisesRegex(ValueError, "Ambiguous"):
            repair_rpc_signatures(b"create function private.example(p_id uuid) returns jsonb\n"
                                  b"grant execute on function private.example(text) to authenticated;")


if __name__ == "__main__":
    unittest.main()
