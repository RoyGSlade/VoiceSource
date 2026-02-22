param(
    [string]$RepoRoot = ".",
    [switch]$IncludeEvidenceGate,
    [string]$CamouflageTraceFile = "tests/security/evidence/traffic_trace.json",
    [string]$CamouflageReportOutput = "tests/security/evidence/traffic_camouflage_report.json",
    [string]$RedTeamReportFile = "tests/security/evidence/red_team_report.json",
    [string]$GateReportOutput = "tests/security/evidence/phase6_gate_report.json"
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
    Write-Host "[1/5] Python Phase 6 unit tests"
    python -m unittest `
        tests/citadel/test_duress_security.py `
        tests/security/test_traffic_camouflage_validation.py `
        tests/release/test_phase6_security_gate.py -v
    Assert-LastExitCode "Phase 6 Python unit tests"

    Write-Host "[2/5] Citadel daemon security regression tests"
    python -m unittest tests/citadel/test_daemon_security.py -v
    Assert-LastExitCode "Citadel daemon security regression tests"

    Write-Host "[3/5] Rust ratchet rotation policy tests"
    Push-Location rust
    try {
        cargo test -p libvoicesource_core --test test_ratchet_rotation -- --nocapture
        Assert-LastExitCode "Rust ratchet rotation tests"
        cargo test -p libvoicesource_core --test test_ratchet_state -- --nocapture
        Assert-LastExitCode "Rust ratchet state tests"
    }
    finally {
        Pop-Location
    }

    Write-Host "[4/5] Security markdown check (runbooks present)"
    Get-Content tests/security/test_traffic_camouflage.md > $null
    Get-Content tests/security/test_duress_flow.md > $null
    Get-Content tests/security/test_rotation_policy.md > $null
    Get-Content tests/security/test_red_team_matrix.md > $null

    if ($IncludeEvidenceGate) {
        Write-Host "[5/5] Evidence-based camouflage and release gate checks"
        if (-not (Test-Path $CamouflageTraceFile)) {
            throw "Camouflage trace file not found: $CamouflageTraceFile"
        }
        if (-not (Test-Path $RedTeamReportFile)) {
            throw "Red-team report file not found: $RedTeamReportFile"
        }
        python tests/security/validate_traffic_camouflage.py `
            --trace-file $CamouflageTraceFile `
            --output $CamouflageReportOutput
        Assert-LastExitCode "Traffic camouflage validator"
        python ci/release/enforce_phase6_security_gate.py `
            --report $RedTeamReportFile `
            --output $GateReportOutput
        Assert-LastExitCode "Phase 6 release gate"
    }
    else {
        Write-Host "[5/5] Evidence-based gate skipped (use -IncludeEvidenceGate)"
    }

    Write-Host "Phase 6 Windows checks completed."
}
finally {
    Pop-Location
}
