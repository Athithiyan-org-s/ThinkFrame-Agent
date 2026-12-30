"""Check bounded Rust tool receipts and describe changed lines without echoing inputs."""
from hashlib import sha256

REVISION_SEPARATOR = "\n--- revised ---\n"
# Rust split_whitespace uses Unicode White_Space. Python str.split additionally
# treats the four ASCII information separators as whitespace.
_NON_SPACE = str.maketrans({i: "x" for i in range(28, 32)})


def _lines(text: str) -> list[str]:
    # str::lines splits on LF or CRLF, ignores a final terminator, and
    # retains a lone CR. The sandbox first normalizes the entire comparison.
    return text.replace("\r\n", "\n").removesuffix("\n").split("\n") if text else []


def _matching_lines(before, after):
    """Backtrack one longest common subsequence, preferring earlier matches."""
    # A set bit at column j marks an increase in the LCS length there.
    # Store the rows as 512-bit integers, not a matrix of Python objects.
    positions = {}
    for j, line in enumerate(after):
        positions[line] = positions.get(line, 0) | (1 << j)
    rows = [0]
    for line in before:
        previous = rows[-1]
        candidates = previous | positions.get(line, 0)
        rows.append(candidates & ~(candidates - ((previous << 1) | 1)))

    i, j = len(before), len(after)
    length = rows[i].bit_count()
    matches = []
    while length:
        if (rows[i - 1] & ((1 << j) - 1)).bit_count() == length:
            i -= 1
        elif not rows[i] & (1 << (j - 1)):
            j -= 1
        else:
            i -= 1
            j -= 1
            length -= 1
            matches.append((i, j))
    return list(reversed(matches))


def _span(start, stop):
    return f"line {stop}" if start + 1 == stop else f"lines {start + 1}–{stop}"


def _changes(source, data):
    versions = source.replace("\r\n", "\n").split(REVISION_SEPARATOR)
    if len(versions) != 2:
        raise ValueError("Invalid comparison boundary")
    before, after = map(_lines, versions)
    if max(len(before), len(after)) > 512:
        raise ValueError("Comparison exceeds sandbox limit")
    matches = _matching_lines(before, after)
    retained = len(matches)
    if data != {"removed": len(before) - retained, "added": len(after) - retained, "unchanged": retained}:
        raise ValueError("Unconfirmed line comparison")
    changes = []
    left = right = 0
    for i, j in [*matches, (len(before), len(after))]:
        if left < i and right < j:
            changes.append(f"Original {_span(left, i)} → revised {_span(right, j)}")
        elif left < i:
            changes.append(f"Removed original {_span(left, i)}")
        elif right < j:
            changes.append(f"Added revised {_span(right, j)}")
        left, right = i + 1, j + 1
    if not changes:
        return ["No line changes after line-ending normalization."]
    if len(changes) > 6:
        return [*changes[:6], f"Showing 6 of {len(changes)} change groups."]
    return changes


def check_text_receipt(name: str, source: str, data: dict) -> list[str]:
    """After strict shape validation, require evidence for the exact input."""
    if not isinstance(source, str) or len(source.encode()) > 16384:
        raise ValueError("Invalid tool input")
    if name == "line_diff":
        return _changes(source, data)
    if name == "sha256":
        expected = {"sha256": sha256(source.encode()).hexdigest()}
    elif name == "text_stats":
        expected = {"bytes": len(source.encode()), "characters": len(source),
                    "words": len(source.translate(_NON_SPACE).split()),
                    "lines": source.count("\n") + int(bool(source) and not source.endswith("\n"))}
    else:
        raise ValueError("Unsupported text receipt")
    if data != expected:
        raise ValueError("Tool receipt disagrees with input")
    return []
