"""Verify release checksum manifest artifacts."""

from __future__ import annotations

import argparse
import hashlib
import json
from pathlib import Path


def _sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as fh:
        for chunk in iter(lambda: fh.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def _parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description="Verify release manifest checksums")
    parser.add_argument("--manifest", required=True)
    return parser.parse_args()


def main() -> int:
    args = _parse_args()
    manifest_path = Path(args.manifest).resolve()
    manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
    failures: list[str] = []
    for file_record in manifest.get("files", []):
        path = Path(file_record["path"]).resolve()
        expected = str(file_record["sha256"])
        if not path.exists():
            failures.append(f"missing: {path}")
            continue
        actual = _sha256(path)
        if actual != expected:
            failures.append(f"checksum mismatch: {path} expected={expected} actual={actual}")

    if failures:
        for item in failures:
            print(item)
        return 2
    print("manifest verification: ok")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
