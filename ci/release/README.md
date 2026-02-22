# Release CI

Phase 2 Step 2.3 packaging pipeline entrypoint.

## Scripts
- `package_citadel.ps1`: runs PyInstaller build, checksum manifest, fallback-policy evaluation, and optional Nuitka fallback.
- `generate_manifest.py`: writes SHA-256 manifest for release artifacts.
- `verify_manifest.py`: validates manifest checksums.
- `capture_clean_machine_report.py`: captures per-OS clean-machine launch evidence into JSON.
- `validate_step23_closure.py`: validates Step 2.3 closure gates across Windows/macOS/Linux reports.

## Usage
```powershell
powershell -File ci\release\package_citadel.ps1 -ReleaseId local-win
python ci\release\capture_clean_machine_report.py --release-id local-win --artifact dist\citadel\citadel_daemon.exe --manifest dist\citadel\manifest.json --backend-decision dist\citadel\backend_decision.json --python-preinstalled no --output ci\release\evidence\windows.json
python ci\release\validate_step23_closure.py --reports-dir ci\release\evidence --waiver-file ci\release\evidence\waivers.json
```
