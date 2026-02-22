param(
    [string]$RepoRoot = ".",
    [string]$CitadelDevice = "windows",
    [string]$ScoutDevice = "emulator-5554",
    [string]$SessionId = "voicesource-local",
    [switch]$SkipPubGet
)

$ErrorActionPreference = "Stop"

$resolvedRoot = (Resolve-Path $RepoRoot).Path
$citadelDir = Join-Path $resolvedRoot "citadel/flutter"
$scoutDir = Join-Path $resolvedRoot "scout/flutter"

if (-not (Test-Path $citadelDir)) {
    throw "Citadel Flutter directory not found: $citadelDir"
}
if (-not (Test-Path $scoutDir)) {
    throw "Scout Flutter directory not found: $scoutDir"
}

if (-not $SkipPubGet) {
    Push-Location $citadelDir
    try {
        flutter pub get | Out-Host
    }
    finally {
        Pop-Location
    }

    Push-Location $scoutDir
    try {
        flutter pub get | Out-Host
    }
    finally {
        Pop-Location
    }
}

$sharedEnv = @(
    "`$env:VOICESOURCE_REPO_ROOT='$resolvedRoot'",
    "`$env:CITADEL_DAEMON_WORKDIR='$resolvedRoot'",
    "`$env:CITADEL_UI_ADAPTER='subprocess'",
    "`$env:SCOUT_BRIDGE_MODE='subprocess'",
    "`$env:SCOUT_SESSION_ID='$SessionId'",
    "`$env:CITADEL_SESSION_ID='$SessionId'"
) -join "; "

$citadelCommand = @(
    $sharedEnv,
    "cd '$citadelDir'",
    "flutter run -d $CitadelDevice"
) -join "; "

$scoutCommand = @(
    $sharedEnv,
    "cd '$scoutDir'",
    "flutter run -d $ScoutDevice"
) -join "; "

Write-Host "Launching Citadel on device '$CitadelDevice' and Scout on '$ScoutDevice'"
Write-Host "Shared session id: $SessionId"

Start-Process powershell -ArgumentList @(
    "-NoExit",
    "-ExecutionPolicy", "Bypass",
    "-Command", $citadelCommand
)

Start-Process powershell -ArgumentList @(
    "-NoExit",
    "-ExecutionPolicy", "Bypass",
    "-Command", $scoutCommand
)

Write-Host "Dual app launch started."
