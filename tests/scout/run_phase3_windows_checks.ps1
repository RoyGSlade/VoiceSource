param(
    [string]$RepoRoot = ".",
    [switch]$IncludeRuntimeEvidence,
    [string]$RuntimeEndpointsFile = "tests/scout/evidence/scout_runtime.endpoints.txt",
    [string]$RuntimeLineHealthFile = "tests/scout/evidence/line_health.json",
    [string]$RuntimeReportOutput = "tests/scout/evidence/no_push_runtime_report.json"
)

$ErrorActionPreference = "Stop"

$resolvedRoot = Resolve-Path $RepoRoot
Push-Location $resolvedRoot

try {
    Write-Host "[1/5] Python scout security/unit checks"
    python -m unittest tests/scout/test_no_push_scan.py tests/scout/test_no_push_runtime_validation.py tests/scout/test_frb_artifact_lock.py -v

    Write-Host "[2/5] Scout static no-push dependency scan"
    python tests/scout/scan_no_push_dependencies.py

    Write-Host "[3/5] Scout Flutter analyze"
    Push-Location scout/flutter
    try {
        flutter analyze

        Write-Host "[4/5] Scout Flutter tests (explicit file list)"
        flutter test test/test_subprocess_scout_bridge.dart test/test_android_foreground_events.dart test/test_bridge_contracts.dart test/test_foreground_service_manager.dart test/test_pair_ticket.dart test/test_ram_only_policy.dart test/test_scout_navigation.dart test/test_contacts_chat_flow.dart test/test_pairing_status_cards.dart
        flutter test ../../tests/scout/test_bridge_contracts.dart ../../tests/scout/test_ram_only_policy.dart ../../tests/scout/test_foreground_service.dart
    }
    finally {
        Pop-Location
    }

    if ($IncludeRuntimeEvidence) {
        Write-Host "[5/5] Runtime no-push evidence validation"
        if (-not (Test-Path $RuntimeEndpointsFile)) {
            throw "Runtime endpoints file not found: $RuntimeEndpointsFile"
        }
        if (-not (Test-Path $RuntimeLineHealthFile)) {
            throw "Runtime line-health file not found: $RuntimeLineHealthFile"
        }
        python tests/scout/validate_no_push_runtime.py --endpoints-file $RuntimeEndpointsFile --line-health-file $RuntimeLineHealthFile --require-line-health-coverage --output $RuntimeReportOutput
    }
    else {
        Write-Host "[5/5] Runtime no-push evidence validation skipped (use -IncludeRuntimeEvidence)"
    }

    Write-Host "Phase 3 Windows checks completed."
}
finally {
    Pop-Location
}
