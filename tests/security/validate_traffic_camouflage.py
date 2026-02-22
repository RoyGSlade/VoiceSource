"""Validate traffic camouflage traces for Phase 6 Step 6.1."""

from __future__ import annotations

import argparse
import json
from pathlib import Path
from typing import Any

VALID_MODES = ("talk", "mute", "idle")


def load_trace_events(path: Path) -> list[dict[str, Any]]:
    content = path.read_text(encoding="utf-8-sig", errors="ignore").strip()
    if not content:
        return []

    try:
        parsed: Any = json.loads(content)
    except json.JSONDecodeError:
        parsed = _parse_json_lines(content)

    raw_events: list[Any] = []
    if isinstance(parsed, list):
        raw_events = list(parsed)
    elif isinstance(parsed, dict):
        events = parsed.get("events")
        if isinstance(events, list):
            raw_events = list(events)

    normalized: list[dict[str, Any]] = []
    for raw in raw_events:
        if not isinstance(raw, dict):
            continue
        mode = str(raw.get("mode", "")).strip().lower()
        if mode not in VALID_MODES:
            continue
        timestamp_unix_ms = _coerce_int(raw.get("timestamp_unix_ms"))
        payload_bytes = _coerce_int(raw.get("payload_bytes"))
        if timestamp_unix_ms <= 0 or payload_bytes <= 0:
            continue
        normalized.append(
            {
                "mode": mode,
                "timestamp_unix_ms": timestamp_unix_ms,
                "payload_bytes": payload_bytes,
            }
        )
    normalized.sort(key=lambda item: int(item["timestamp_unix_ms"]))
    return normalized


def summarize_modes(events: list[dict[str, Any]]) -> dict[str, dict[str, float]]:
    grouped: dict[str, list[dict[str, Any]]] = {mode: [] for mode in VALID_MODES}
    for event in events:
        grouped[event["mode"]].append(event)

    summary: dict[str, dict[str, float]] = {}
    for mode in VALID_MODES:
        mode_events = sorted(grouped[mode], key=lambda item: int(item["timestamp_unix_ms"]))
        payload_values = [int(item["payload_bytes"]) for item in mode_events]
        interval_values = [
            int(mode_events[idx]["timestamp_unix_ms"]) - int(mode_events[idx - 1]["timestamp_unix_ms"])
            for idx in range(1, len(mode_events))
        ]
        duration_ms = 1
        if mode_events:
            duration_ms = max(
                1,
                int(mode_events[-1]["timestamp_unix_ms"]) - int(mode_events[0]["timestamp_unix_ms"]),
            )
        packet_rate = len(mode_events) * 1000.0 / duration_ms
        summary[mode] = {
            "packet_count": float(len(mode_events)),
            "packet_rate_per_sec": packet_rate,
            "mean_gap_ms": _mean(interval_values),
            "std_gap_ms": _std_dev(interval_values),
            "mean_payload_bytes": _mean(payload_values),
            "payload_span_bytes": float(
                0 if not payload_values else max(payload_values) - min(payload_values)
            ),
        }
    return summary


def classifier_accuracy(events: list[dict[str, Any]]) -> float:
    features: list[tuple[str, float, float]] = []
    for mode in VALID_MODES:
        mode_events = [event for event in events if event["mode"] == mode]
        mode_events.sort(key=lambda item: int(item["timestamp_unix_ms"]))
        for idx in range(1, len(mode_events)):
            gap = float(
                int(mode_events[idx]["timestamp_unix_ms"])
                - int(mode_events[idx - 1]["timestamp_unix_ms"])
            )
            payload = float(int(mode_events[idx]["payload_bytes"]))
            features.append((mode, gap, payload))

    if len(features) < 6:
        return 1.0

    centroids: dict[str, tuple[float, float]] = {}
    for mode in VALID_MODES:
        mode_vectors = [(gap, payload) for label, gap, payload in features if label == mode]
        if not mode_vectors:
            continue
        centroids[mode] = (
            _mean([item[0] for item in mode_vectors]),
            _mean([item[1] for item in mode_vectors]),
        )
    if len(centroids) < len(VALID_MODES):
        return 1.0

    correct = 0
    for label, gap, payload in features:
        predicted = min(
            centroids.items(),
            key=lambda centroid: _distance_sq(gap, payload, centroid[1][0], centroid[1][1]),
        )[0]
        if predicted == label:
            correct += 1
    return correct / len(features)


def build_camouflage_report(
    *,
    trace_file: Path,
    max_mode_variance: float = 0.25,
    max_classifier_accuracy: float = 0.60,
    max_payload_span_bytes: int = 24,
) -> dict[str, Any]:
    events = load_trace_events(trace_file)
    mode_summary = summarize_modes(events)
    accuracy = classifier_accuracy(events)

    spreads: dict[str, float] = {}
    for metric in ("packet_rate_per_sec", "mean_gap_ms", "mean_payload_bytes"):
        values = [float(mode_summary[mode][metric]) for mode in VALID_MODES]
        high = max(values) if values else 0.0
        low = min(values) if values else 0.0
        denominator = max(1.0, high)
        spreads[metric] = (high - low) / denominator

    payload_ok = all(
        int(mode_summary[mode]["payload_span_bytes"]) <= int(max_payload_span_bytes)
        for mode in VALID_MODES
    )
    variance_ok = max(spreads.values()) <= float(max_mode_variance)
    classifier_ok = accuracy <= float(max_classifier_accuracy)
    status = "pass" if payload_ok and variance_ok and classifier_ok else "fail"

    return {
        "status": status,
        "inputs": {
            "trace_file": str(trace_file).replace("\\", "/"),
            "max_mode_variance": float(max_mode_variance),
            "max_classifier_accuracy": float(max_classifier_accuracy),
            "max_payload_span_bytes": int(max_payload_span_bytes),
        },
        "mode_summary": mode_summary,
        "mode_spreads": spreads,
        "classifier_accuracy": accuracy,
        "requirements": {
            "payload_normalized": payload_ok,
            "mode_variance": variance_ok,
            "classifier_resistance": classifier_ok,
        },
    }


def _parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description="Validate traffic camouflage traces")
    parser.add_argument("--trace-file", required=True)
    parser.add_argument("--max-mode-variance", type=float, default=0.25)
    parser.add_argument("--max-classifier-accuracy", type=float, default=0.60)
    parser.add_argument("--max-payload-span-bytes", type=int, default=24)
    parser.add_argument("--output", required=False, default=None)
    return parser.parse_args()


def main() -> int:
    args = _parse_args()
    report = build_camouflage_report(
        trace_file=Path(args.trace_file).resolve(),
        max_mode_variance=float(args.max_mode_variance),
        max_classifier_accuracy=float(args.max_classifier_accuracy),
        max_payload_span_bytes=int(args.max_payload_span_bytes),
    )
    payload = json.dumps(report, indent=2, sort_keys=True)
    if args.output:
        output_path = Path(args.output).resolve()
        output_path.parent.mkdir(parents=True, exist_ok=True)
        output_path.write_text(payload, encoding="utf-8")
        print(f"wrote camouflage validation report: {output_path}")
    else:
        print(payload)
    return 0 if report["status"] == "pass" else 2


def _parse_json_lines(content: str) -> list[dict[str, Any]]:
    events: list[dict[str, Any]] = []
    for raw_line in content.splitlines():
        line = raw_line.strip()
        if not line:
            continue
        try:
            parsed = json.loads(line)
        except json.JSONDecodeError:
            continue
        if isinstance(parsed, dict):
            events.append(parsed)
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


def _mean(values: list[int] | list[float]) -> float:
    if not values:
        return 0.0
    return float(sum(values) / len(values))


def _std_dev(values: list[int] | list[float]) -> float:
    if len(values) <= 1:
        return 0.0
    mean = _mean(values)
    variance = sum((float(value) - mean) ** 2 for value in values) / len(values)
    return variance**0.5


def _distance_sq(x1: float, y1: float, x2: float, y2: float) -> float:
    dx = x1 - x2
    dy = y1 - y2
    return (dx * dx) + (dy * dy)


if __name__ == "__main__":
    raise SystemExit(main())
