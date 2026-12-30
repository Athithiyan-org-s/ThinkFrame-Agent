"""Receipts must agree with the Rust sandbox semantics before reuse."""
from hashlib import sha256
from itertools import product
from uuid import uuid4

import pytest

from aai_deliverables import result_text
from durable_worker import JobFailure
from text_evidence import REVISION_SEPARATOR, _matching_lines
from tool_registry import verify_tool_result
from workflow_runtime import WorkflowContext, restore


def test_utf8_whitespace_and_rust_lines():
    source = "🌲\x1cabc\r\n\u00a0猫\u2028z\n"
    counts = dict(words=3, characters=len(source), lines=2, bytes=len(source.encode()))
    assert verify_tool_result("text_stats", counts, source) == []
    for key in counts:
        with pytest.raises(ValueError):
            verify_tool_result("text_stats", {**counts, key: counts[key] + 1}, source)
    with pytest.raises(ValueError):
        verify_tool_result("text_stats", dict(words=True, characters=1, lines=1, bytes=1), "a")


def test_diff_alignment_matches_reference_on_repetitions_and_ties():
    # Independent scalar recurrence from the sandbox's diff::measure.
    sequences = [s for n in range(6) for s in product("ab", repeat=n)]
    for left, right in product(sequences, repeat=2):
        row = [0] * (len(right) + 1)
        for a in left:
            previous = row
            row = [0]
            for j, b in enumerate(right):
                row.append(previous[j] + 1 if a == b else max(previous[j + 1], row[-1]))
        matches = _matching_lines(left, right)
        assert len(matches) == row[-1]
        assert all(left[i] == right[j] for i, j in matches)
        assert all(i < k and j < m for (i, j), (k, m) in zip(matches, matches[1:]))


@pytest.mark.parametrize(("old", "new", "counts", "ranges"), [
    ("a\r\nb\n", "a\nb", (0, 0, 2), ["No line changes after line-ending normalization."]),
    ("a\na", "a", (0, 1, 1), ["Removed original line 2"]),
    ("left\nkeep\nright", "keep\nnew\nitem", (2, 2, 1),
     ["Removed original line 1", "Original line 3 → revised lines 2–3"]),
    ("", "secret\nvalue", (2, 0, 0), ["Added revised lines 1–2"]),
    ("\n", "", (0, 1, 0), ["Removed original line 1"]),
    ("one\rtwo", "one\ntwo", (2, 1, 0), ["Original line 1 → revised lines 1–2"]),
])
def test_line_ranges_exclude_source_text(old, new, counts, ranges):
    data = dict(zip(("added", "removed", "unchanged"), counts))
    answer = result_text("line_diff", data, source=old + REVISION_SEPARATOR + new)
    assert answer.splitlines()[1:] == ranges


def test_comparison_limits_and_false_agreement():
    source = REVISION_SEPARATOR.join(["keep\nold\n"*256, "keep\nnew\n"*256])
    changes = verify_tool_result("line_diff", dict(added=256, removed=256, unchanged=256), source)
    assert len(changes) == 7 and changes[-1] == "Showing 6 of 256 change groups."
    for wrong in (source, source + "extra", source + REVISION_SEPARATOR, "missing divider"):
        with pytest.raises(ValueError):
            verify_tool_result("line_diff", dict(added=0, removed=0, unchanged=512), wrong)


def test_checkpoint_checks_literal_and_derived_input_without_executing():
    context = WorkflowContext(id=uuid4(), workspace_id=uuid4(), actor_id=uuid4(), plan=[
        dict(id="count", tool="text_stats", input="ok"),
        dict(id="digest", tool="sha256", from_node="count"),
    ])
    expected = sha256(b'{"bytes":2,"characters":2,"lines":1,"words":1}').hexdigest()
    snapshot = dict(count=dict(words=1, lines=1, characters=2, bytes=2), digest=dict(sha256=expected))
    assert restore(context, snapshot) == snapshot
    for change in (dict(count=dict(snapshot["count"], words=2)), dict(digest=dict(sha256="0"*64))):
        with pytest.raises(JobFailure, match="INVALID_WORKFLOW_OUTPUT"):
            restore(context, {**snapshot, **change})


def test_json_fields_match_original_and_derived_inputs():
    context = WorkflowContext(id=uuid4(), workspace_id=uuid4(), actor_id=uuid4(), plan=[
        dict(id="list", tool="json_keys", input='{"β":0,"a":1}'),
        dict(id="next", tool="json_keys", from_node="list"),
    ])
    snapshot = {"list": {"keys": ["a", "β"]}, "next": {"keys": ["keys"]}}
    assert restore(context, snapshot) == snapshot
    for key, fields in [("list", ["β", "a"]), ("list", ["a", "a"]), ("next", ["wrong"])]:
        with pytest.raises(JobFailure, match="INVALID_WORKFLOW_OUTPUT"):
            restore(context, {**snapshot, key: {"keys": fields}})


def test_media_fields_require_the_same_sample_and_header():
    sample = bytes.fromhex("00000010667479706d70343200000000")
    receipt = dict(bytes=len(sample), sha256=sha256(sample).hexdigest(),
                   metadata={"format": "mp4-container", "major_brand": "mp42"})
    assert verify_tool_result("media_info", receipt, sample.hex()) == []
    for change in (dict(bytes=12), dict(sha256="0"*64),
                   dict(metadata=dict(receipt["metadata"], major_brand="isom"))):
        with pytest.raises(ValueError):
            verify_tool_result("media_info", {**receipt, **change}, sample.hex())


def test_png_header_dimensions_are_bound_to_input():
    sample = bytes.fromhex("89504e470d0a1a0a0000000d494844520000001000000020080600000000000000")
    receipt = dict(bytes=len(sample), sha256=sha256(sample).hexdigest(),
                   metadata={"format": "png", "width": 16, "height": 32})
    assert verify_tool_result("media_info", receipt, sample.hex()) == []
    with pytest.raises(ValueError):
        verify_tool_result("media_info", {**receipt, "metadata": dict(receipt["metadata"], width=1)}, sample.hex())


def test_render_receipt_checks_design_palette():
    import json

    design = dict(kind="graphic", palette=[[0, 0, 0], [4, 8, 12]],
                  shapes=[dict(kind="box", x=0, y=0, w=1, h=1, color=1)])
    raw = bytearray(62 + 16384)
    raw[:6] = b"BM" + len(raw).to_bytes(4, "little")
    raw[10:30] = bytes.fromhex("3e00000028000000800000008000000001000800")
    raw[46] = 2
    raw[58:61] = bytes([12, 8, 4])
    raw[-128] = 1
    data = dict(mime="image/bmp", bytes=len(raw), hex=raw.hex(), sha256=sha256(raw).hexdigest())
    assert verify_tool_result("render_media", data, json.dumps(design)) == []
    design["palette"][1][0] = 9
    with pytest.raises(ValueError):
        verify_tool_result("render_media", data, json.dumps(design))


@pytest.mark.parametrize("source", ['{"a":1e999}', '{"a":NaN}', '{"a":2,"a":3}', '{"a":{"n":1,"n":2}}'])
def test_ambiguous_json_cannot_confirm_fields(source):
    with pytest.raises(ValueError):
        verify_tool_result("json_keys", {"keys": ["a"]}, source)
