"""Enforce Phase 6 release gate from red-team and control evidence."""

from __future__ import annotations

import argparse
import json
from pathlib import Path
from typing import Any

REQUIRED_CONTROLS = (
    "traffic_camouflage_validated",
    "duress_flow_validated",
    "ratchet_rotation_validated",
)


def evaluate_phase6_gate(report: dict[str, Any]) -> tuple[bool, list[str]]:
    issues: list[str] = []
    controls = report.get("controls", {})
    if not isinstance(controls, dict):
        issues.append("controls section missing or invalid")
        controls = {}

    for key in REQUIRED_CONTROLS:
        if controls.get(key) is not True:
            issues.append(f"{key} control is not satisfied")

    findings = report.get("findings", [])
    if not isinstance(findings, list):
        issues.append("findings section missing or invalid")
        findings = []

    for raw_finding in findings:
        if not isinstance(raw_finding, dict):
            issues.append("finding entry is not an object")
            continue
        finding_id = str(raw_finding.get("id", "unknown")).strip() or "unknown"
        severity = str(raw_finding.get("severity", "")).strip().lower()
        status = str(raw_finding.get("status", "")).strip().lower()
        if severity != "critical":
            continue
        if status in {"resolved", "mitigated", "closed"}:
            continue
        if status in {"accepted", "accepted_with_signoff"}:
            accepted_by = str(raw_finding.get("accepted_by", "")).strip()
            acceptance_ref = str(raw_finding.get("acceptance_ref", "")).strip()
            if not accepted_by or not acceptance_ref:
                issues.append(
                    f"{finding_id}: critical acceptance requires accepted_by and acceptance_ref"
                )
            continue
        issues.append(f"{finding_id}: unresolved critical finding status `{status}`")

    return not issues, issues


def _parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description="Enforce Phase 6 security release gate")
    parser.add_argument("--report", required=True)
    parser.add_argument("--output", required=False, default=None)
    return parser.parse_args()


def main() -> int:
    args = _parse_args()
    report_path = Path(args.report).resolve()
    report_payload = json.loads(report_path.read_text(encoding="utf-8-sig"))
    if not isinstance(report_payload, dict):
        raise SystemExit("report must be a JSON object")

    ok, issues = evaluate_phase6_gate(report_payload)
    gate_report = {
        "status": "pass" if ok else "fail",
        "report": str(report_path).replace("\\", "/"),
        "issues": issues,
        "required_controls": list(REQUIRED_CONTROLS),
    }

    payload = json.dumps(gate_report, indent=2, sort_keys=True)
    if args.output:
        output_path = Path(args.output).resolve()
        output_path.parent.mkdir(parents=True, exist_ok=True)
        output_path.write_text(payload, encoding="utf-8")
        print(f"wrote phase6 gate report: {output_path}")
    else:
        print(payload)

    return 0 if ok else 2


if __name__ == "__main__":
    raise SystemExit(main())
