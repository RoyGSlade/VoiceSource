"""Generate and lock Scout FRB bridge contract artifacts."""

from __future__ import annotations

import argparse
import hashlib
import json
from pathlib import Path
from typing import Any


def _sha256_bytes(payload: bytes) -> str:
    return hashlib.sha256(payload).hexdigest()


def _sha256_text(payload: str) -> str:
    normalized = payload.replace("\r\n", "\n")
    return _sha256_bytes(normalized.encode("utf-8"))


def _load_schema(path: Path) -> dict[str, Any]:
    payload = json.loads(path.read_text(encoding="utf-8"))
    if not isinstance(payload, dict):
        raise ValueError("schema must decode to object")
    return payload


def _render_dart(schema: dict[str, Any]) -> str:
    commands = schema["commands"]
    sensitive = schema["sensitive_field_denylist"]
    approved = schema["approved_event_fields"]

    def render_set(values: list[str]) -> str:
        if not values:
            return "<String>{}"
        rendered = ", ".join(f"'{value}'" for value in values)
        return f"<String>{{{rendered}}}"

    allowed_items = []
    required_items = []
    for command in commands:
        name = command["name"]
        args = command["args"]
        required = command["required_args"]
        allowed_items.append(f"  '{name}': {render_set(args)},")
        required_items.append(f"  '{name}': {render_set(required)},")

    lines = [
        "// GENERATED FILE - DO NOT EDIT.",
        "// Source: scout/flutter_rust_bridge/schema/scout_bridge_contract.json",
        "",
        "const Set<String> kScoutSensitiveFieldDenylist = " + render_set(sensitive) + ";",
        "",
        "const Set<String> kScoutApprovedEventFields = " + render_set(approved) + ";",
        "",
        "const Map<String, Set<String>> kScoutAllowedArgsByCommand = <String, Set<String>>{",
        *allowed_items,
        "};",
        "",
        "const Map<String, Set<String>> kScoutRequiredArgsByCommand = <String, Set<String>>{",
        *required_items,
        "};",
        "",
    ]
    return "\n".join(lines)


def _render_rust(schema: dict[str, Any]) -> str:
    commands = schema["commands"]
    sensitive = schema["sensitive_field_denylist"]
    approved = schema["approved_event_fields"]

    command_names = ", ".join(f'"{item["name"]}"' for item in commands)
    sensitive_names = ", ".join(f'"{item}"' for item in sensitive)
    approved_names = ", ".join(f'"{item}"' for item in approved)

    lines = [
        "// GENERATED FILE - DO NOT EDIT.",
        "// Source: scout/flutter_rust_bridge/schema/scout_bridge_contract.json",
        "",
        "pub const SCOUT_COMMAND_NAMES: &[&str] = &[",
        f"    {command_names}",
        "];",
        "",
        "pub const SCOUT_SENSITIVE_FIELD_DENYLIST: &[&str] = &[",
        f"    {sensitive_names}",
        "];",
        "",
        "pub const SCOUT_APPROVED_EVENT_FIELDS: &[&str] = &[",
        f"    {approved_names}",
        "];",
        "",
    ]
    return "\n".join(lines)


def _build_lock_payload(
    *,
    repo_root: Path,
    schema_path: Path,
    dart_path: Path,
    rust_path: Path,
    dart_content: str,
    rust_content: str,
) -> dict[str, Any]:
    schema_bytes = schema_path.read_bytes()
    return {
        "schema_path": str(schema_path.relative_to(repo_root)).replace("\\", "/"),
        "schema_sha256": _sha256_bytes(schema_bytes),
        "artifacts": [
            {
                "path": str(dart_path.relative_to(repo_root)).replace("\\", "/"),
                "sha256": _sha256_text(dart_content),
            },
            {
                "path": str(rust_path.relative_to(repo_root)).replace("\\", "/"),
                "sha256": _sha256_text(rust_content),
            },
        ],
    }


def _write_if_changed(path: Path, content: str) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    if path.exists() and path.read_text(encoding="utf-8").replace("\r\n", "\n") == content:
        return
    with path.open("w", encoding="utf-8", newline="\n") as file_handle:
        file_handle.write(content)


def _check_artifacts(
    *,
    repo_root: Path,
    lock_path: Path,
    expected_lock: dict[str, Any],
    dart_path: Path,
    rust_path: Path,
) -> int:
    if not lock_path.exists():
        print(f"lock file missing: {lock_path}")
        return 2
    current_lock = json.loads(lock_path.read_text(encoding="utf-8"))
    if current_lock != expected_lock:
        print("lock file is out of date; re-run generator")
        return 2
    for artifact in expected_lock["artifacts"]:
        path = repo_root / artifact["path"]
        if not path.exists():
            print(f"artifact missing: {path}")
            return 2
        sha = _sha256_text(path.read_text(encoding="utf-8"))
        if sha != artifact["sha256"]:
            print(f"artifact hash mismatch: {path}")
            return 2
    if not dart_path.exists() or not rust_path.exists():
        print("required artifacts are missing")
        return 2
    print("FRB artifacts are up to date")
    return 0


def _parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description="Generate Scout FRB bridge artifacts")
    parser.add_argument("--check", action="store_true")
    return parser.parse_args()


def main() -> int:
    args = _parse_args()
    repo_root = Path(__file__).resolve().parents[2]
    schema_path = repo_root / "scout/flutter_rust_bridge/schema/scout_bridge_contract.json"
    dart_path = repo_root / "scout/flutter/lib/bridge/generated/scout_bridge_contract.g.dart"
    rust_path = repo_root / "rust/libvoicesource_core/src/ffi/scout_bridge_contract.rs"
    lock_path = repo_root / "scout/flutter_rust_bridge/artifacts.lock.json"

    schema = _load_schema(schema_path)
    dart_content = _render_dart(schema)
    rust_content = _render_rust(schema)
    lock_payload = _build_lock_payload(
        repo_root=repo_root,
        schema_path=schema_path,
        dart_path=dart_path,
        rust_path=rust_path,
        dart_content=dart_content,
        rust_content=rust_content,
    )

    if args.check:
        return _check_artifacts(
            repo_root=repo_root,
            lock_path=lock_path,
            expected_lock=lock_payload,
            dart_path=dart_path,
            rust_path=rust_path,
        )

    _write_if_changed(dart_path, dart_content)
    _write_if_changed(rust_path, rust_content)
    lock_path.parent.mkdir(parents=True, exist_ok=True)
    lock_path.write_text(
        json.dumps(lock_payload, indent=2, sort_keys=True) + "\n",
        encoding="utf-8",
    )
    print(f"generated FRB artifacts and lock: {lock_path}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
