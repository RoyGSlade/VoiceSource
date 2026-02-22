"""Validate Step 2.3 closure gates from clean-machine evidence reports."""

from __future__ import annotations

import argparse
import json
from datetime import datetime, timezone
from pathlib import Path
from typing import Any

REQUIRED_OS = ("Windows", "Darwin", "Linux")


def _parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description="Validate Step 2.3 closure reports")
    parser.add_argument("--reports-dir", required=True)
    parser.add_argument("--waiver-file", required=False, default=None)
    parser.add_argument("--output", required=False, default=None)
    return parser.parse_args()


def _load_waivers(waiver_file: Path | None) -> tuple[dict[str, dict[str, str]], list[str]]:
    if waiver_file is None:
        return {}, []
    if not waiver_file.exists():
        return {}, [f"waiver file not found: {waiver_file}"]

    try:
        payload = json.loads(waiver_file.read_text(encoding="utf-8"))
    except json.JSONDecodeError as exc:
        return {}, [f"invalid waiver JSON: {exc}"]

    raw_waivers = payload.get("waivers")
    if not isinstance(raw_waivers, dict):
        return {}, ["waiver file must include object field `waivers`"]

    waivers: dict[str, dict[str, str]] = {}
    issues: list[str] = []
    today = datetime.now(timezone.utc).date()
    for os_name, raw_entry in raw_waivers.items():
        if os_name not in REQUIRED_OS:
            issues.append(f"unknown waiver OS: {os_name}")
            continue
        if not isinstance(raw_entry, dict):
            issues.append(f"{os_name}: waiver entry must be an object")
            continue

        owner = str(raw_entry.get("owner", "")).strip()
        reason = str(raw_entry.get("reason", "")).strip()
        expires_on_raw = str(raw_entry.get("expires_on", "")).strip()
        if not owner:
            issues.append(f"{os_name}: waiver owner is required")
        if not reason:
            issues.append(f"{os_name}: waiver reason is required")
        if not expires_on_raw:
            issues.append(f"{os_name}: waiver expires_on is required")
            continue
        try:
            expires_on = datetime.strptime(expires_on_raw, "%Y-%m-%d").date()
        except ValueError:
            issues.append(f"{os_name}: waiver expires_on must be YYYY-MM-DD")
            continue
        if expires_on < today:
            issues.append(f"{os_name}: waiver expired on {expires_on_raw}")
            continue
        if owner and reason:
            waivers[os_name] = {
                "owner": owner,
                "reason": reason,
                "expires_on": expires_on_raw,
            }

    return waivers, issues


def validate_reports(reports_dir: Path, waiver_file: Path | None = None) -> dict[str, Any]:
    reports: dict[str, dict[str, Any]] = {}
    missing_os: list[str] = []
    waived_os: list[str] = []
    failures: list[str] = []
    waivers, waiver_issues = _load_waivers(waiver_file)

    for os_name in REQUIRED_OS:
        report_path = reports_dir / f"{os_name.lower()}.json"
        if not report_path.exists():
            if os_name in waivers:
                waived_os.append(os_name)
            else:
                missing_os.append(os_name)
            continue

        try:
            report = json.loads(report_path.read_text(encoding="utf-8"))
        except json.JSONDecodeError as exc:
            failures.append(f"{os_name}: report JSON decode error: {exc}")
            continue
        reports[os_name] = report

        checks = report.get("checks", {})
        if checks.get("artifact_built") is not True:
            failures.append(f"{os_name}: artifact_built != true")
        if checks.get("manifest_verified") is not True:
            failures.append(f"{os_name}: manifest_verified != true")
        if checks.get("preflight_passed") is not True:
            failures.append(f"{os_name}: preflight_passed != true")

        backend = report.get("backend_decision", {})
        if "selected_backend" not in backend:
            failures.append(f"{os_name}: backend decision missing selected_backend")

    all_os_reports_present = len(reports) == len(REQUIRED_OS)
    can_pass_without_waiver = not failures and not waiver_issues and all_os_reports_present
    can_pass_with_waiver = not failures and not waiver_issues and not missing_os and bool(waived_os)
    if can_pass_with_waiver:
        status = "pass_with_waiver"
    elif can_pass_without_waiver:
        status = "pass"
    else:
        status = "fail"
    return {
        "step_id": "2.3",
        "all_os_reports_present": all_os_reports_present,
        "missing_os_reports": missing_os,
        "waived_os_reports": sorted(waived_os),
        "waiver_issues": waiver_issues,
        "failures": failures,
        "reports_checked": sorted(reports.keys()),
        "status": status,
    }


def main() -> int:
    args = _parse_args()
    reports_dir = Path(args.reports_dir).resolve()
    waiver_file = Path(args.waiver_file).resolve() if args.waiver_file else None
    result = validate_reports(reports_dir, waiver_file=waiver_file)
    payload = json.dumps(result, indent=2, sort_keys=True)

    if args.output:
        output_path = Path(args.output).resolve()
        output_path.parent.mkdir(parents=True, exist_ok=True)
        output_path.write_text(payload, encoding="utf-8")
        print(f"wrote closure validation report: {output_path}")
    else:
        print(payload)

    return 0 if result["status"] in {"pass", "pass_with_waiver"} else 2


if __name__ == "__main__":
    raise SystemExit(main())
