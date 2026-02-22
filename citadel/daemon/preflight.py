"""Runtime preflight checks for packaged Citadel daemon startup."""

from __future__ import annotations

import argparse
import json
import platform
import sys
from dataclasses import asdict, dataclass, field
from pathlib import Path
from typing import Any

_RUST_LIB_NAMES = {
    "Windows": ("libvoicesource_core.dll",),
    "Linux": ("liblibvoicesource_core.so", "libvoicesource_core.so"),
    "Darwin": ("liblibvoicesource_core.dylib", "libvoicesource_core.dylib"),
}


@dataclass
class PreflightReport:
    ok: bool
    checked: list[str] = field(default_factory=list)
    missing: list[str] = field(default_factory=list)
    warnings: list[str] = field(default_factory=list)

    def to_json(self) -> str:
        return json.dumps(asdict(self), sort_keys=True)


def run_startup_preflight(
    *,
    root_dir: Path | None = None,
    strict_rust: bool = False,
    strict_flutter: bool = False,
) -> PreflightReport:
    root = (root_dir or Path(__file__).resolve().parents[2]).resolve()
    checked: list[str] = []
    missing: list[str] = []
    warnings: list[str] = []

    checked.append(f"python:{sys.executable}")
    try:
        __import__("google.protobuf")
        checked.append("python_dependency:google.protobuf")
    except Exception as exc:  # pragma: no cover - environment dependent
        missing.append(f"python_dependency:google.protobuf ({exc})")

    try:
        __import__("citadel.daemon.generated.daemon_wire_pb2")
        checked.append("daemon_wire_stub_import:citadel.daemon.generated.daemon_wire_pb2")
    except Exception as exc:
        missing.append(f"daemon_wire_stub_import:citadel.daemon.generated.daemon_wire_pb2 ({exc})")

    flutter_assets_dir = root / "citadel" / "flutter" / "build"
    if flutter_assets_dir.exists():
        checked.append(f"flutter_assets:{flutter_assets_dir}")
    elif strict_flutter:
        missing.append(f"flutter_assets:{flutter_assets_dir}")
    else:
        warnings.append(f"flutter_assets_missing:{flutter_assets_dir}")

    release_dir = root / "rust" / "target" / "release"
    host = platform.system()
    rust_candidates = _RUST_LIB_NAMES.get(host, tuple())
    rust_found = False
    for filename in rust_candidates:
        candidate = release_dir / filename
        if candidate.exists():
            rust_found = True
            checked.append(f"rust_library:{candidate}")
            break
    if not rust_found:
        detail = f"rust_library:{release_dir} ({', '.join(rust_candidates) or 'unknown host'})"
        if strict_rust:
            missing.append(detail)
        else:
            warnings.append(detail)

    return PreflightReport(
        ok=not missing,
        checked=checked,
        missing=missing,
        warnings=warnings,
    )


def assert_startup_preflight(
    *,
    root_dir: Path | None = None,
    strict_rust: bool = False,
    strict_flutter: bool = False,
) -> PreflightReport:
    report = run_startup_preflight(
        root_dir=root_dir,
        strict_rust=strict_rust,
        strict_flutter=strict_flutter,
    )
    if not report.ok:
        raise RuntimeError(f"startup preflight failed: {report.to_json()}")
    return report


def _parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description="Citadel startup preflight checks")
    parser.add_argument("--root-dir", default=None)
    parser.add_argument("--strict-rust", action="store_true")
    parser.add_argument("--strict-flutter", action="store_true")
    parser.add_argument("--json", action="store_true")
    return parser.parse_args()


def main() -> int:
    args = _parse_args()
    root_dir = Path(args.root_dir).resolve() if args.root_dir else None
    report = run_startup_preflight(
        root_dir=root_dir,
        strict_rust=args.strict_rust,
        strict_flutter=args.strict_flutter,
    )
    if args.json:
        print(report.to_json())
    else:
        print(f"ok={report.ok}")
        for item in report.checked:
            print(f"checked: {item}")
        for item in report.warnings:
            print(f"warning: {item}")
        for item in report.missing:
            print(f"missing: {item}")
    return 0 if report.ok else 2


if __name__ == "__main__":
    raise SystemExit(main())
