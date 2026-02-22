param(
    [string]$RepoRoot = ".",
    [switch]$IncludeRuntimeEvidence,
    [string]$RuntimeEndpointsFile = "tests/scout/evidence/scout_phase5_soak.endpoints.txt",
    [string]$RuntimeLineHealthFile = "tests/scout/evidence/line_health.json",
    [string]$RuntimeReportOutput = "tests/scout/evidence/no_push_runtime_report.json"
)

$ErrorActionPreference = "Stop"

function Assert-LastExitCode {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Step
    )

    if ($LASTEXITCODE -ne 0) {
        throw "$Step failed with exit code $LASTEXITCODE"
    }
}

$resolvedRoot = Resolve-Path $RepoRoot
Push-Location $resolvedRoot

try {
    Write-Host "[1/6] Python no-push and release-gate unit checks"
    python -m unittest tests/scout/test_no_push_scan.py tests/scout/test_no_push_runtime_validation.py tests/scout/test_no_relay_release_gate.py -v
    Assert-LastExitCode "Python no-push and release-gate unit checks"

    Write-Host "[2/6] Citadel sync engine tests"
    python -m unittest tests/citadel/test_sync_engine.py -v
    Assert-LastExitCode "Citadel sync engine tests"

    Write-Host "[3/6] Scout static no-push dependency scan"
    python tests/scout/scan_no_push_dependencies.py
    Assert-LastExitCode "Scout static no-push dependency scan"

    Write-Host "[4/6] Scout Flutter analyze + tests"
    Push-Location scout/flutter
    try {
        flutter analyze
        Assert-LastExitCode "flutter analyze"
        flutter test test/test_bridge_contracts.dart test/test_pair_ticket.dart test/test_ram_only_policy.dart test/test_foreground_service_manager.dart test/test_android_foreground_events.dart test/test_ios_keepalive_manager.dart test/test_ios_keepalive_events.dart test/test_resync_manager.dart test/test_subprocess_scout_bridge.dart test/test_scout_navigation.dart test/test_contacts_chat_flow.dart test/test_pairing_status_cards.dart
        Assert-LastExitCode "package-local Flutter tests"
        flutter test ../../tests/scout/test_bridge_contracts.dart ../../tests/scout/test_ram_only_policy.dart ../../tests/scout/test_foreground_service.dart ../../tests/scout/test_android_persistent_tunnel.dart ../../tests/scout/test_ios_sideload_keepalive.dart ../../tests/scout/test_long_partition_resync.dart
        Assert-LastExitCode "root-level Scout Flutter tests"
    }
    finally {
        Pop-Location
    }

    Write-Host "[5/6] FRB artifact lock check"
    python scout/flutter_rust_bridge/generate_bridge_artifacts.py --check
    Assert-LastExitCode "FRB artifact lock check"

    if ($IncludeRuntimeEvidence) {
        Write-Host "[6/6] Runtime evidence validator + release gate"
        if (-not (Test-Path $RuntimeEndpointsFile)) {
            throw "Runtime endpoints file not found: $RuntimeEndpointsFile. Generate it with tests/scout/run_android_soak_capture.ps1 (CaptureName=scout_phase5_soak), or pass -RuntimeEndpointsFile with an existing evidence file."
        }
        if (-not (Test-Path $RuntimeLineHealthFile)) {
            throw "Runtime line-health file not found: $RuntimeLineHealthFile"
        }
        python tests/scout/validate_no_push_runtime.py `
            --endpoints-file $RuntimeEndpointsFile `
            --line-health-file $RuntimeLineHealthFile `
            --require-line-health-coverage `
            --require-transparency-states `
            --output $RuntimeReportOutput
        Assert-LastExitCode "Runtime evidence validator"
        python tests/scout/enforce_no_relay_release_gate.py --report $RuntimeReportOutput
        Assert-LastExitCode "No-relay release gate"
    }
    else {
        Write-Host "[6/6] Runtime evidence checks skipped (use -IncludeRuntimeEvidence)"
    }

    Write-Host "Phase 5 Windows checks completed."
}
finally {
    Pop-Location
}
