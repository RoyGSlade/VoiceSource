# Step 2.3 Clean-Machine Evidence

Place one report per OS in this directory:
- `windows.json`
- `darwin.json`
- `linux.json`
- optional `waivers.json` for time-bounded missing-OS exceptions

Generate each report with:

```powershell
python ci/release/capture_clean_machine_report.py `
  --release-id <release-id> `
  --artifact dist/citadel/citadel_daemon.exe `
  --manifest dist/citadel/manifest.json `
  --backend-decision dist/citadel/backend_decision.json `
  --python-preinstalled no `
  --output ci/release/evidence/windows.json
```

Validate closure gates:

```powershell
python ci/release/validate_step23_closure.py --reports-dir ci/release/evidence --waiver-file ci/release/evidence/waivers.json
```

`waivers.json` schema:
- `waivers.<OS>.owner`: non-empty owner id
- `waivers.<OS>.reason`: non-empty justification
- `waivers.<OS>.expires_on`: `YYYY-MM-DD`, must be current/future date
