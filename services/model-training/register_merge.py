"""Offline registration of a separately reviewed merge into the bundle inventory."""
import hashlib
import json
import os
from pathlib import Path
import shutil
import tempfile

from promote import copy_verified, serving_metadata
from provenance import HEX, MAX_MODEL, bounded_text, check_files, read_manifest, approved_model

ROOT = Path("/inventory")
SOURCE = Path("/candidate")


def register():
    os.umask(0o077)
    approval = os.environ["THINKFRAME_MERGE_REGISTRATION_SHA256"]
    review = read_manifest(Path("/review.json"), approval)
    fields = ("model_id", "revision", "license", "license_review")
    if (set(review) != {*fields, "approved_for_registration", "candidate_sha256"}
            or review["approved_for_registration"] is not True
            or not all(bounded_text(review[k]) for k in fields)):
        raise ValueError("Separate registration approval required")
    candidate = read_manifest(SOURCE / "candidate.json", review["candidate_sha256"])
    sources = candidate["sources"]
    if (candidate["approved"] is not False or candidate["license"] != review["license"]
            or not isinstance(sources, list) or len(sources) != 2
            or not all(HEX.fullmatch(key) for key in sources) or sources[0] == sources[1]
            or not bounded_text(candidate["review_reference"])):
        raise ValueError("Invalid merge provenance")
    entries = candidate["artifacts"]
    size = check_files(SOURCE / "model", entries)
    serving_metadata(SOURCE / "model", entries)
    manifest = {key: review[key] for key in fields}
    manifest["artifacts"] = entries
    raw = json.dumps(manifest, sort_keys=True, allow_nan=False).encode()
    digest = hashlib.sha256(raw).hexdigest()
    destination = ROOT / digest
    if destination.exists() or destination.is_symlink() or len(raw) > 65536:
        raise ValueError("New inventory revision required")
    if shutil.disk_usage(ROOT).free < size + 1048576:
        raise OSError("Insufficient storage")
    with tempfile.TemporaryDirectory(dir=ROOT) as scratch:
        stage = Path(scratch) / "bundle"
        model = stage / "model"
        model.mkdir(parents=True, mode=0o700)
        remaining = MAX_MODEL
        for name in entries:
            remaining -= copy_verified(SOURCE / "model" / name, model / name, entries[name], remaining)
        receipt = dict(approval=approval, candidate=review["candidate_sha256"],
                       sources=sources, model_manifest_sha256=digest)
        for name, data in (("merge-receipt.json", json.dumps(receipt).encode()),
                           ("model-manifest.json", raw)):
            with (stage / name).open("xb") as stream:
                stream.write(data)
                stream.flush()
                os.fsync(stream.fileno())
        approved_model(model, stage / "model-manifest.json", digest)
        serving_metadata(model, entries)
        stage.rename(destination)
    print(digest)


if __name__ == "__main__":
    register()
