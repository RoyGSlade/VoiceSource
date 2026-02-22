"""Generate checksum manifest for release artifacts."""

from __future__ import annotations

import argparse
import hashlib
import json
from datetime import datetime, timezone
from pathlib import Path
from typing import Any


def _sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as fh:
        for chunk in iter(lambda: fh.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def build_manifest(*, artifacts: list[Path], release_id: str) -> dict[str, Any]:
    files: list[dict[str, Any]] = []
    for path in artifacts:
        files.append(
            {
                "path": str(path.as_posix()),
                "size_bytes": path.stat().st_size,
                "sha256": _sha256(path),
            }
        )
    return {
        "release_id": release_id,
        "generated_at": datetime.now(timezone.utc).isoformat(),
        "files": files,
    }


def _parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description="Generate release checksum manifest")
    parser.add_argument("--release-id", required=True)
    parser.add_argument("--output", required=True)
    parser.add_argument("artifacts", nargs="+")
    return parser.parse_args()


def main() -> int:
    args = _parse_args()
    artifacts = [Path(item).resolve() for item in args.artifacts]
    for artifact in artifacts:
        if not artifact.exists():
            raise FileNotFoundError(f"artifact does not exist: {artifact}")

    manifest = build_manifest(artifacts=artifacts, release_id=args.release_id)
    output = Path(args.output).resolve()
    output.parent.mkdir(parents=True, exist_ok=True)
    output.write_text(json.dumps(manifest, indent=2, sort_keys=True), encoding="utf-8")
    print(f"wrote manifest: {output}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
