# Step 2.3 Clean-Machine Validation Matrix

This document captures required cross-platform clean-machine evidence for Citadel package parity.

## Required Artifacts
- `dist/citadel/citadel_daemon.exe` (Windows) or platform equivalent binary.
- `dist/citadel/manifest.json` checksum manifest.
- `dist/citadel/backend_decision.json` fallback policy decision.
- install/launch logs from each target OS clean machine.

## Gate Checklist
1. Bundle integrity: `python ci/release/verify_manifest.py --manifest dist/citadel/manifest.json` returns `ok`.
2. Clean-machine launch: bundled daemon starts and passes preflight without Python preinstall.
3. Fallback policy: `build/nuitka/select_backend.py` decision matches measured thresholds.
4. Platform parity: same launch/health command set passes on Windows/macOS/Linux.
5. Closure validation: `python ci/release/validate_step23_closure.py --reports-dir ci/release/evidence` returns `status=pass` or `status=pass_with_waiver`.

## Test Commands
### Windows
```powershell
powershell -File ci\release\package_citadel.ps1 -ReleaseId win-clean
.\dist\citadel\citadel_daemon.exe
python ci/release/capture_clean_machine_report.py --release-id win-clean --artifact dist/citadel/citadel_daemon.exe --manifest dist/citadel/manifest.json --backend-decision dist/citadel/backend_decision.json --python-preinstalled no --output ci/release/evidence/windows.json
```

### macOS
```bash
pwsh -File ci/release/package_citadel.ps1 -ReleaseId mac-clean
./dist/citadel/citadel_daemon
python3 ci/release/capture_clean_machine_report.py --release-id mac-clean --artifact dist/citadel/citadel_daemon --manifest dist/citadel/manifest.json --backend-decision dist/citadel/backend_decision.json --python-preinstalled no --output ci/release/evidence/darwin.json
```

### Linux
```bash
pwsh -File ci/release/package_citadel.ps1 -ReleaseId linux-clean
./dist/citadel/citadel_daemon
python3 ci/release/capture_clean_machine_report.py --release-id linux-clean --artifact dist/citadel/citadel_daemon --manifest dist/citadel/manifest.json --backend-decision dist/citadel/backend_decision.json --python-preinstalled no --output ci/release/evidence/linux.json
```

### Final Closure Check
```powershell
python ci/release/validate_step23_closure.py --reports-dir ci/release/evidence --waiver-file ci/release/evidence/waivers.json
```

## Parity Matrix
| OS | Artifact built | Manifest verified | Launch without Python | Preflight passed | Notes |
|---|---|---|---|---|---|
| Windows | Yes (local host) | Yes (local host) | Partial (local host only) | Yes (local host) | Needs clean-machine run capture |
| macOS | Pending | Pending | Pending | Pending | |
| Linux | Pending | Pending | Pending | Pending | |
