"""Static scanner for Scout no-push dependency policy."""

from __future__ import annotations

import argparse
import json
from dataclasses import dataclass
from pathlib import Path

BANNED_PATTERNS = (
    "firebase_messaging",
    "firebase_core",
    "google-services",
    "fcm",
    "apns",
    "onesignal",
    "pushy",
    "pusher_beams",
    "firebase.googleapis.com",
    "api.push.apple.com",
)

DEFAULT_SCAN_PATHS = (
    "scout/flutter/pubspec.yaml",
    "scout/flutter/pubspec.lock",
    "scout/android",
)


@dataclass(frozen=True)
class ScanFinding:
    path: str
    pattern: str


def scan_paths(paths: list[Path]) -> list[ScanFinding]:
    findings: list[ScanFinding] = []
    for path in paths:
        if path.is_dir():
            for child in path.rglob("*"):
                if child.is_file():
                    findings.extend(_scan_file(child))
            continue
        if path.is_file():
            findings.extend(_scan_file(path))
    return findings


def _scan_file(path: Path) -> list[ScanFinding]:
    findings: list[ScanFinding] = []
    try:
        content = path.read_text(encoding="utf-8", errors="ignore").lower()
    except OSError:
        return findings

    for pattern in BANNED_PATTERNS:
        if pattern in content:
            findings.append(
                ScanFinding(
                    path=str(path).replace("\\", "/"),
                    pattern=pattern,
                )
            )
    return findings


def build_report(paths: list[Path]) -> dict[str, object]:
    findings = scan_paths(paths)
    return {
        "status": "pass" if not findings else "fail",
        "scan_paths": [str(path).replace("\\", "/") for path in paths],
        "findings": [finding.__dict__ for finding in findings],
    }


def _parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description="Scan Scout dependencies for push SDK usage")
    parser.add_argument("--paths", nargs="*", default=list(DEFAULT_SCAN_PATHS))
    parser.add_argument("--output", required=False, default=None)
    return parser.parse_args()


def main() -> int:
    args = _parse_args()
    scan_paths_list = [Path(raw).resolve() for raw in args.paths]
    report = build_report(scan_paths_list)
    payload = json.dumps(report, indent=2, sort_keys=True)
    if args.output:
        output_path = Path(args.output).resolve()
        output_path.parent.mkdir(parents=True, exist_ok=True)
        output_path.write_text(payload, encoding="utf-8")
        print(f"wrote scan report: {output_path}")
    else:
        print(payload)
    return 0 if report["status"] == "pass" else 2


if __name__ == "__main__":
    raise SystemExit(main())
