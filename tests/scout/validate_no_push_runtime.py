"""Runtime no-push evidence validator for Step 3.3 (Windows-first workflow)."""

from __future__ import annotations

import argparse
import json
import re
from pathlib import Path
from typing import Any

try:
    from tests.scout.scan_no_push_dependencies import BANNED_PATTERNS
except ModuleNotFoundError:  # pragma: no cover - direct script execution fallback
    from scan_no_push_dependencies import BANNED_PATTERNS

_STATE_ONLINE = "online"
_STATE_DEGRADED = "degraded"
_STATE_OFFLINE = "offline"
_STATE_SUSPENDED_BY_OS = "suspended_by_os"
_STATE_RESYNC_PENDING = "resync_pending"
_CORE_STATES = {_STATE_ONLINE, _STATE_DEGRADED, _STATE_OFFLINE}
_VALID_STATES = {
    _STATE_ONLINE,
    _STATE_DEGRADED,
    _STATE_OFFLINE,
    _STATE_SUSPENDED_BY_OS,
    _STATE_RESYNC_PENDING,
}
_TOKEN_SPLIT_RE = re.compile(r"[\s,;]+")


def load_endpoint_tokens(path: Path) -> list[str]:
    content = path.read_text(encoding="utf-8", errors="ignore")
    tokens: set[str] = set()
    for raw_line in content.splitlines():
        line = raw_line.strip()
        if not line or line.startswith("#"):
            continue
        for raw_token in _TOKEN_SPLIT_RE.split(line):
            token = _normalize_endpoint_token(raw_token)
            if token:
                tokens.add(token)
    return sorted(tokens)


def _normalize_endpoint_token(raw_token: str) -> str:
    token = raw_token.strip().lower()
    token = token.lstrip("\ufeff")
    if not token or token == "-":
        return ""
    token = token.strip("[]()")
    if token.startswith("http://"):
        token = token[7:]
    if token.startswith("https://"):
        token = token[8:]
    token = token.rstrip("/.")
    return token


def find_banned_endpoints(endpoint_tokens: list[str]) -> list[dict[str, str]]:
    findings: list[dict[str, str]] = []
    for endpoint in endpoint_tokens:
        for pattern in BANNED_PATTERNS:
            if pattern in endpoint:
                findings.append({"endpoint": endpoint, "pattern": pattern})
                break
    return findings


def load_line_health_events(path: Path) -> list[dict[str, Any]]:
    content = path.read_text(encoding="utf-8", errors="ignore").lstrip("\ufeff").strip()
    if not content:
        return []

    parsed: Any
    try:
        parsed = json.loads(content)
    except json.JSONDecodeError:
        parsed = _parse_json_lines(content)

    raw_events: list[Any] = []
    if isinstance(parsed, list):
        raw_events = list(parsed)
    elif isinstance(parsed, dict):
        candidate_events = parsed.get("events")
        if isinstance(candidate_events, list):
            raw_events = list(candidate_events)

    normalized: list[dict[str, Any]] = []
    for raw in raw_events:
        if not isinstance(raw, dict):
            continue
        state = str(raw.get("state", "")).strip().lower()
        if state not in _VALID_STATES:
            continue
        normalized.append(
            {
                "state": state,
                "source": str(raw.get("source", "unknown")).strip().lower() or "unknown",
                "timestamp_unix_ms": _coerce_int(raw.get("timestamp_unix_ms")),
            }
        )
    normalized.sort(key=lambda event: int(event.get("timestamp_unix_ms", 0)))
    return normalized


def _parse_json_lines(content: str) -> list[dict[str, Any]]:
    events: list[dict[str, Any]] = []
    for raw_line in content.splitlines():
        line = raw_line.strip()
        if not line:
            continue
        try:
            candidate = json.loads(line)
        except json.JSONDecodeError:
            continue
        if isinstance(candidate, dict):
            events.append(candidate)
    return events


def _coerce_int(value: Any) -> int:
    if isinstance(value, int):
        return value
    if isinstance(value, float):
        return int(value)
    if isinstance(value, str) and value.strip():
        try:
            return int(value.strip())
        except ValueError:
            return 0
    return 0


def analyze_line_health(events: list[dict[str, Any]]) -> dict[str, Any]:
    counts = {
        _STATE_ONLINE: 0,
        _STATE_DEGRADED: 0,
        _STATE_OFFLINE: 0,
        _STATE_SUSPENDED_BY_OS: 0,
        _STATE_RESYNC_PENDING: 0,
    }
    transitions: list[str] = []
    last_state: str | None = None
    has_recovery_transition = False

    for event in events:
        state = str(event.get("state", "")).strip().lower()
        if state not in _VALID_STATES:
            continue
        counts[state] += 1
        if last_state is not None and last_state != state:
            transitions.append(f"{last_state}->{state}")
            if last_state in {_STATE_OFFLINE, _STATE_DEGRADED} and state == _STATE_ONLINE:
                has_recovery_transition = True
        last_state = state

    has_required_states = all(counts[state] > 0 for state in _CORE_STATES)
    has_transparency_states = (
        counts[_STATE_SUSPENDED_BY_OS] > 0 and counts[_STATE_RESYNC_PENDING] > 0
    )
    return {
        "event_count": len(events),
        "state_counts": counts,
        "transitions": transitions,
        "has_required_states": has_required_states,
        "has_transparency_states": has_transparency_states,
        "has_recovery_transition": has_recovery_transition,
    }


def build_runtime_report(
    *,
    endpoints_file: Path,
    line_health_file: Path | None = None,
    require_line_health_coverage: bool = False,
    require_transparency_states: bool = False,
) -> dict[str, Any]:
    endpoint_tokens = load_endpoint_tokens(endpoints_file)
    endpoint_findings = find_banned_endpoints(endpoint_tokens)

    line_health_summary: dict[str, Any] | None = None
    line_health_ok = not require_line_health_coverage
    if line_health_file is not None and line_health_file.is_file():
        line_health_events = load_line_health_events(line_health_file)
        line_health_summary = analyze_line_health(line_health_events)
        line_health_ok = (
            line_health_summary["has_required_states"]
            and line_health_summary["has_recovery_transition"]
        )
    elif require_line_health_coverage:
        line_health_ok = False

    transparency_present = False
    if line_health_summary is not None:
        transparency_present = bool(
            line_health_summary.get("has_transparency_states", False)
        )
    transparency_ok = (
        transparency_present if require_transparency_states else True
    )

    no_push_endpoint_ok = not endpoint_findings
    status = (
        "pass"
        if no_push_endpoint_ok and line_health_ok and transparency_ok
        else "fail"
    )

    return {
        "status": status,
        "inputs": {
            "endpoints_file": str(endpoints_file).replace("\\", "/"),
            "line_health_file": None
            if line_health_file is None
            else str(line_health_file).replace("\\", "/"),
            "require_line_health_coverage": require_line_health_coverage,
            "require_transparency_states": require_transparency_states,
        },
        "endpoint_summary": {
            "endpoint_count": len(endpoint_tokens),
            "endpoints": endpoint_tokens,
            "findings": endpoint_findings,
        },
        "line_health_summary": line_health_summary,
        "requirements": {
            "no_push_endpoints": no_push_endpoint_ok,
            "line_health_coverage": line_health_ok,
            "line_health_transparency": transparency_ok,
        },
    }


def _parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description="Validate runtime no-push evidence bundle for Scout Step 3.3"
    )
    parser.add_argument("--endpoints-file", required=True)
    parser.add_argument("--line-health-file", required=False, default=None)
    parser.add_argument(
        "--require-line-health-coverage",
        action="store_true",
        help="Fail validation unless offline/degraded/online + recovery transition are present",
    )
    parser.add_argument(
        "--require-transparency-states",
        action="store_true",
        help="Fail validation unless suspended_by_os and resync_pending states are present",
    )
    parser.add_argument("--output", required=False, default=None)
    return parser.parse_args()


def main() -> int:
    args = _parse_args()
    report = build_runtime_report(
        endpoints_file=Path(args.endpoints_file).resolve(),
        line_health_file=None
        if args.line_health_file is None
        else Path(args.line_health_file).resolve(),
        require_line_health_coverage=bool(args.require_line_health_coverage),
        require_transparency_states=bool(args.require_transparency_states),
    )
    payload = json.dumps(report, indent=2, sort_keys=True)
    if args.output:
        output_path = Path(args.output).resolve()
        output_path.parent.mkdir(parents=True, exist_ok=True)
        output_path.write_text(payload, encoding="utf-8")
        print(f"wrote runtime validation report: {output_path}")
    else:
        print(payload)
    return 0 if report["status"] == "pass" else 2


if __name__ == "__main__":
    raise SystemExit(main())
