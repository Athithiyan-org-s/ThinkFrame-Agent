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
