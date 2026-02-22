"""Enforce Phase 1 network anonymity release gate checks."""

from __future__ import annotations

import argparse
import json
import subprocess
import tomllib
from pathlib import Path
from typing import Any

PINNED_YOSEMITE_REV = "15354997094b78d8601c666d4c19272cc40d5a8b"
PINNED_YOSEMITE_GIT = "git+https://github.com/altonen/yosemite.git"
PINNED_IROH_RELAY_PATCH_PATH = "vendor/iroh-relay-0.96.1-pinned"
STRICT_ZERO_UNSAFE_CRATES = ("yosemite", "emissary-core")
FOUNDATIONAL_UNSAFE_ALLOWLIST = frozenset(
    {
        "tokio",
        "bytes",
        "ring",
        "rustls",
        "hyper",
        "reqwest",
    }
)
ACTIONABLE_AUDIT_SEVERITIES = frozenset({"high", "critical"})


def evaluate_geiger_unsafe_gate(
    *,
    unsafe_counts: dict[str, int],
    strict_crates: tuple[str, ...] = STRICT_ZERO_UNSAFE_CRATES,
) -> list[str]:
    issues: list[str] = []
    normalized = {name.strip().lower(): int(count) for name, count in unsafe_counts.items()}
    for crate in strict_crates:
        key = crate.strip().lower()
        if key not in normalized:
            issues.append(f"cargo geiger report missing crate `{crate}`")
            continue
        if normalized[key] != 0:
            issues.append(
                f"crate `{crate}` has unsafe count `{normalized[key]}` (expected zero)"
            )
    return issues


def evaluate_cargo_audit_gate(
    audit_payload: dict[str, Any],
    *,
    severities: frozenset[str] = ACTIONABLE_AUDIT_SEVERITIES,
) -> list[str]:
    issues: list[str] = []
    vulnerabilities = audit_payload.get("vulnerabilities", {})
    entries = vulnerabilities.get("list", []) if isinstance(vulnerabilities, dict) else []
    if not isinstance(entries, list):
        return ["cargo audit report `vulnerabilities.list` is missing or invalid"]

    for entry in entries:
        if not isinstance(entry, dict):
            issues.append("cargo audit vulnerability entry is not an object")
            continue
        advisory = entry.get("advisory", {})
        package = entry.get("package", {})
        advisory_id = str(advisory.get("id", "unknown")).strip() or "unknown"
        severity = str(advisory.get("severity", "")).strip().lower()
        package_name = str(package.get("name", "unknown")).strip() or "unknown"
        if severity in severities:
            issues.append(
                f"cargo audit actionable vulnerability: {advisory_id} severity={severity} package={package_name}"
            )

    return issues


def evaluate_lockfile_pins(lockfile_payload: dict[str, Any]) -> list[str]:
    issues: list[str] = []
    packages = lockfile_payload.get("package", [])
    if not isinstance(packages, list):
        return ["Cargo.lock `package` section is missing or invalid"]

    yosemite_entries = [
        pkg for pkg in packages if isinstance(pkg, dict) and pkg.get("name") == "yosemite"
    ]
    if not yosemite_entries:
        issues.append("Cargo.lock missing `yosemite` package entry")
    else:
        source = str(yosemite_entries[0].get("source", "")).strip()
        if PINNED_YOSEMITE_GIT not in source:
            issues.append("Cargo.lock `yosemite` source is not pinned to the expected git repo")
        if PINNED_YOSEMITE_REV not in source:
            issues.append("Cargo.lock `yosemite` source does not match pinned commit revision")

    iroh_entries = [
        pkg for pkg in packages if isinstance(pkg, dict) and pkg.get("name") == "iroh-relay"
    ]
    if not iroh_entries:
        issues.append("Cargo.lock missing `iroh-relay` package entry")
    else:
        source = iroh_entries[0].get("source")
        if isinstance(source, str) and source.strip():
            normalized_source = source.replace("\\", "/")
            if "path+file://" not in normalized_source:
                issues.append(
                    "Cargo.lock `iroh-relay` source is not vendored (expected path source)"
                )
            elif PINNED_IROH_RELAY_PATCH_PATH not in normalized_source:
                issues.append(
                    "Cargo.lock `iroh-relay` source path does not target the pinned vendor patch directory"
                )

    return issues


def evaluate_workspace_patch_config(cargo_toml_payload: dict[str, Any]) -> list[str]:
    issues: list[str] = []
    patch = cargo_toml_payload.get("patch", {})
    if not isinstance(patch, dict):
        return ["workspace Cargo.toml has no `[patch]` table"]
    crates_io_patch = patch.get("crates-io", {})
    if not isinstance(crates_io_patch, dict):
        return ["workspace Cargo.toml missing `[patch.crates-io]` table"]
    iroh_patch = crates_io_patch.get("iroh-relay", {})
    if not isinstance(iroh_patch, dict):
        return ["workspace Cargo.toml missing `[patch.crates-io].iroh-relay` entry"]
    patch_path = str(iroh_patch.get("path", "")).strip().replace("\\", "/")
    if patch_path != PINNED_IROH_RELAY_PATCH_PATH:
        issues.append(
            "workspace Cargo.toml iroh-relay patch path mismatch; "
            f"expected `{PINNED_IROH_RELAY_PATCH_PATH}`, got `{patch_path}`"
        )
    return issues


def parse_geiger_output(raw_output: str) -> dict[str, int]:
    payload = json.loads(raw_output)
    counts: dict[str, int] = {}

    def visit(node: Any) -> None:
        if isinstance(node, list):
            for item in node:
                visit(item)
            return
        if not isinstance(node, dict):
            return

        crate_name = node.get("name") or node.get("crate")
        unsafe_total = _extract_unsafe_total(node)
        if isinstance(crate_name, str) and unsafe_total is not None:
            key = crate_name.strip().lower()
            if key:
                counts[key] = max(counts.get(key, 0), unsafe_total)
        for value in node.values():
            visit(value)

    visit(payload)
    return counts


def _extract_unsafe_total(node: dict[str, Any]) -> int | None:
    direct = node.get("unsafe")
    if isinstance(direct, int):
        return direct
    direct = node.get("unsafe_count")
    if isinstance(direct, int):
        return direct
    direct = node.get("total_unsafe")
    if isinstance(direct, int):
        return direct

    unsafety = node.get("unsafety")
    if isinstance(unsafety, dict):
        total = 0
        found = False
        for value in unsafety.values():
            if isinstance(value, int):
                total += value
                found = True
        if found:
            return total

    total = 0
    found = False
    for key, value in node.items():
        if "unsafe" in str(key).lower() and isinstance(value, int):
            total += value
            found = True
    if found:
        return total
    return None


def run_command(cmd: list[str], *, cwd: Path) -> tuple[int, str, str]:
    process = subprocess.run(
        cmd,
        cwd=str(cwd),
        capture_output=True,
        text=True,
        check=False,
    )
    return process.returncode, process.stdout, process.stderr


def _run_geiger(workspace_root: Path) -> tuple[dict[str, int] | None, str | None]:
    candidate_commands = [
        ["cargo", "geiger", "--output-format", "Json"],
        ["cargo", "geiger", "--output-format", "json"],
        ["cargo", "geiger", "--format", "Json"],
    ]
    failure_messages: list[str] = []
    for cmd in candidate_commands:
        try:
            code, stdout, stderr = run_command(cmd, cwd=workspace_root)
        except FileNotFoundError:
            return None, "cargo geiger is not installed"
        if code != 0:
            message = stderr.strip() or stdout.strip() or f"`{' '.join(cmd)}` failed with code {code}"
            failure_messages.append(message)
            continue
        try:
            return parse_geiger_output(stdout), None
        except json.JSONDecodeError:
            return None, "cargo geiger output is not valid JSON; update parser/flags"
    for message in failure_messages:
        normalized = message.lower()
        if "no such command" in normalized or "isn't a cargo command" in normalized:
            return None, message
    return None, "cargo geiger command failed for all known JSON flag variants"


def _run_audit(workspace_root: Path) -> tuple[dict[str, Any] | None, str | None]:
    try:
        code, stdout, stderr = run_command(["cargo", "audit", "--json"], cwd=workspace_root)
    except FileNotFoundError:
        return None, "cargo audit is not installed"
    if code != 0:
        message = stderr.strip() or stdout.strip() or f"cargo audit failed with code {code}"
        return None, message
    try:
        payload = json.loads(stdout)
    except json.JSONDecodeError:
        return None, "cargo audit output is not valid JSON"
    if not isinstance(payload, dict):
        return None, "cargo audit JSON root is not an object"
    return payload, None


def _parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description="Enforce Phase 1 network anonymity release gate")
    parser.add_argument("--workspace-root", default="rust")
    parser.add_argument("--output", default=None)
    parser.add_argument("--allow-missing-tools", action="store_true")
    return parser.parse_args()


def main() -> int:
    args = _parse_args()
    workspace_root = Path(args.workspace_root).resolve()
    lockfile_path = workspace_root / "Cargo.lock"
    cargo_toml_path = workspace_root / "Cargo.toml"

    lockfile_payload = tomllib.loads(lockfile_path.read_text(encoding="utf-8-sig"))
    cargo_toml_payload = tomllib.loads(cargo_toml_path.read_text(encoding="utf-8-sig"))

    issues: list[str] = []
    warnings: list[str] = []
    issues.extend(evaluate_lockfile_pins(lockfile_payload))
    issues.extend(evaluate_workspace_patch_config(cargo_toml_payload))

    geiger_counts, geiger_error = _run_geiger(workspace_root)
    if geiger_error is not None:
        if args.allow_missing_tools and _is_missing_tool_error(geiger_error):
            warnings.append(geiger_error)
        else:
            issues.append(geiger_error)
    else:
        issues.extend(evaluate_geiger_unsafe_gate(unsafe_counts=geiger_counts))

    audit_payload, audit_error = _run_audit(workspace_root)
    if audit_error is not None:
        if args.allow_missing_tools and _is_missing_tool_error(audit_error):
            warnings.append(audit_error)
        else:
            issues.append(audit_error)
    else:
        issues.extend(evaluate_cargo_audit_gate(audit_payload))

    report = {
        "status": "pass" if not issues else "fail",
        "workspace_root": str(workspace_root).replace("\\", "/"),
        "strict_zero_unsafe_crates": list(STRICT_ZERO_UNSAFE_CRATES),
        "foundational_unsafe_allowlist": sorted(FOUNDATIONAL_UNSAFE_ALLOWLIST),
        "pinned_yosemite_rev": PINNED_YOSEMITE_REV,
        "pinned_iroh_relay_patch_path": PINNED_IROH_RELAY_PATCH_PATH,
        "issues": issues,
        "warnings": warnings,
        "geiger": {
            "error": geiger_error,
            "unsafe_counts": geiger_counts,
        },
        "audit": {
            "error": audit_error,
        },
    }
    payload = json.dumps(report, indent=2, sort_keys=True)
    if args.output:
        output_path = Path(args.output).resolve()
        output_path.parent.mkdir(parents=True, exist_ok=True)
        output_path.write_text(payload, encoding="utf-8")
        print(f"wrote phase1 network anonymity gate report: {output_path}")
    else:
        print(payload)
    return 0 if not issues else 2


def _is_missing_tool_error(message: str) -> bool:
    normalized = message.strip().lower()
    return (
        "not installed" in normalized
        or "no such command" in normalized
        or "is unavailable" in normalized
    )


if __name__ == "__main__":
    raise SystemExit(main())
