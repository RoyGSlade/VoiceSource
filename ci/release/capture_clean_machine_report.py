"""Capture clean-machine packaging evidence for Step 2.3 closure."""

from __future__ import annotations

import argparse
import json
import os
import platform
import socket
import subprocess
from datetime import datetime, timezone
from pathlib import Path
from typing import Any


def _parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description="Capture clean-machine evidence report")
    parser.add_argument("--release-id", required=True)
    parser.add_argument("--artifact", required=True)
    parser.add_argument("--manifest", required=True)
    parser.add_argument("--backend-decision", required=True)
    parser.add_argument("--output", required=True)
    parser.add_argument("--launch-timeout-seconds", type=int, default=30)
    parser.add_argument(
        "--python-preinstalled",
        choices=("yes", "no", "unknown"),
        default="unknown",
    )
    return parser.parse_args()


def _sha256(path: Path) -> str:
    import hashlib

    digest = hashlib.sha256()
    with path.open("rb") as fh:
        for chunk in iter(lambda: fh.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def _verify_manifest(manifest_path: Path) -> bool:
    try:
        payload = json.loads(manifest_path.read_text(encoding="utf-8"))
        for item in payload.get("files", []):
            file_path = Path(item["path"]).resolve()
            expected = str(item["sha256"])
            if not file_path.exists():
                return False
            if _sha256(file_path) != expected:
                return False
        return True
    except Exception:
        return False


def _run_artifact(artifact_path: Path, timeout_seconds: int) -> tuple[bool, int | None, str]:
    try:
        result = subprocess.run(
            [str(artifact_path)],
            check=False,
            timeout=timeout_seconds,
            capture_output=True,
            text=True,
        )
        output = "\n".join(item for item in (result.stdout.strip(), result.stderr.strip()) if item)
        return result.returncode == 0, int(result.returncode), output
    except subprocess.TimeoutExpired as exc:
        return False, None, f"timeout after {timeout_seconds}s: {exc}"
    except Exception as exc:  # pragma: no cover - OS specific execution path
        return False, None, str(exc)


def build_report(
    *,
    release_id: str,
    artifact_path: Path,
    manifest_path: Path,
    backend_decision_path: Path,
    launch_timeout_seconds: int,
    python_preinstalled: str,
) -> dict[str, Any]:
    artifact_exists = artifact_path.exists()
    manifest_ok = manifest_path.exists() and _verify_manifest(manifest_path)
    backend_decision_exists = backend_decision_path.exists()
    backend_decision: dict[str, Any] | None = None
    if backend_decision_exists:
        backend_decision = json.loads(backend_decision_path.read_text(encoding="utf-8"))

    launch_ok = False
    launch_exit_code: int | None = None
    launch_output = ""
    if artifact_exists:
        launch_ok, launch_exit_code, launch_output = _run_artifact(
            artifact_path,
            launch_timeout_seconds,
        )

    preflight_passed = launch_ok

    return {
        "release_id": release_id,
        "captured_at": datetime.now(timezone.utc).isoformat(),
        "host": {
            "hostname": socket.gethostname(),
            "os": platform.system(),
            "os_release": platform.release(),
            "os_version": platform.version(),
            "machine": platform.machine(),
            "python_preinstalled": python_preinstalled,
            "python_executable": os.environ.get("PYTHON", ""),
        },
        "checks": {
            "artifact_built": artifact_exists,
            "manifest_verified": manifest_ok,
            "backend_decision_present": backend_decision_exists,
            "launch_without_python": python_preinstalled == "no" and launch_ok,
            "preflight_passed": preflight_passed,
        },
        "launch": {
            "ok": launch_ok,
            "exit_code": launch_exit_code,
            "output_excerpt": launch_output[:4000],
            "artifact_path": str(artifact_path),
        },
        "backend_decision": backend_decision or {},
        "manifest_path": str(manifest_path),
    }


def main() -> int:
    args = _parse_args()
    artifact_path = Path(args.artifact).resolve()
    manifest_path = Path(args.manifest).resolve()
    backend_decision_path = Path(args.backend_decision).resolve()
    output_path = Path(args.output).resolve()

    report = build_report(
        release_id=args.release_id,
        artifact_path=artifact_path,
        manifest_path=manifest_path,
        backend_decision_path=backend_decision_path,
        launch_timeout_seconds=args.launch_timeout_seconds,
        python_preinstalled=args.python_preinstalled,
    )
    output_path.parent.mkdir(parents=True, exist_ok=True)
    output_path.write_text(json.dumps(report, indent=2, sort_keys=True), encoding="utf-8")
    print(f"wrote clean-machine report: {output_path}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
