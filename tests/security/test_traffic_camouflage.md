# Step 6.1 Traffic Camouflage Validation

## Objective
Validate that talk/mute/idle traffic profiles remain close enough to resist simple timing/payload classification.

## Automated Coverage
1. `python -m unittest tests/security/test_traffic_camouflage_validation.py -v`
2. `python tests/security/validate_traffic_camouflage.py --trace-file tests/security/evidence/traffic_trace.json --output tests/security/evidence/traffic_camouflage_report.json`

## Trace Format
- JSON object with `events` array or JSON array directly.
- Each event must include:
  - `mode` (`talk`, `mute`, or `idle`)
  - `timestamp_unix_ms` (integer)
  - `payload_bytes` (integer)

## Pass Criteria
- `status` is `pass` in `traffic_camouflage_report.json`.
- `requirements.payload_normalized` is true.
- `requirements.mode_variance` is true.
- `requirements.classifier_resistance` is true.

## Evidence Artifacts
- `tests/security/evidence/traffic_trace.json`
- `tests/security/evidence/traffic_camouflage_report.json`
