"""Release gate for Step 5.3 no-relay/no-push runtime evidence."""

from __future__ import annotations

import argparse
import json
from pathlib import Path
from typing import Any


def load_runtime_report(path: Path) -> dict[str, Any]:
    payload = json.loads(path.read_text(encoding="utf-8"))
    if not isinstance(payload, dict):
        raise ValueError("runtime report must decode to object")
    return payload


def evaluate_release_gate(report: dict[str, Any]) -> tuple[bool, list[str]]:
    issues: list[str] = []
    if report.get("status") != "pass":
        issues.append("runtime report status is not `pass`")
    requirements = report.get("requirements")
    if not isinstance(requirements, dict):
        issues.append("runtime report missing `requirements` object")
    else:
        if requirements.get("no_push_endpoints") is not True:
            issues.append("no_push_endpoints requirement failed")
        if requirements.get("line_health_coverage") is not True:
            issues.append("line_health_coverage requirement failed")
        if requirements.get("line_health_transparency") is not True:
            issues.append("line_health_transparency requirement failed")
    return (len(issues) == 0, issues)


def _parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description="Enforce Scout no-relay/no-push release gate",
    )
    parser.add_argument("--report", required=True)
    return parser.parse_args()


def main() -> int:
    args = _parse_args()
    report_path = Path(args.report).resolve()
    if not report_path.is_file():
        print(f"release gate failed: report not found: {report_path}")
        return 2
    report = load_runtime_report(report_path)
    ok, issues = evaluate_release_gate(report)
    if ok:
        print("release gate passed: no-relay/no-push evidence is compliant")
        return 0
    print("release gate failed:")
    for issue in issues:
        print(f"- {issue}")
    return 2


if __name__ == "__main__":
    raise SystemExit(main())
