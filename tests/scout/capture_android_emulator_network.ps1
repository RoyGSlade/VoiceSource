param(
    [string]$OutputDir = "tests/scout/evidence",
    [string]$CaptureName = "scout_runtime",
    [int]$DurationSeconds = 120,
    [string]$AdbBin = "adb",
    [string]$TsharkBin = "tshark"
)

$ErrorActionPreference = "Stop"

if ($DurationSeconds -lt 5) {
    throw "DurationSeconds must be at least 5."
}

New-Item -ItemType Directory -Path $OutputDir -Force | Out-Null

$resolvedOutputDir = (Resolve-Path $OutputDir).Path
$pcapPath = [System.IO.Path]::GetFullPath((Join-Path $resolvedOutputDir "$CaptureName.pcap"))
$endpointsPath = [System.IO.Path]::GetFullPath((Join-Path $resolvedOutputDir "$CaptureName.endpoints.txt"))

$adbCommand = Get-Command $AdbBin -ErrorAction SilentlyContinue
if (-not $adbCommand) {
    throw "adb not found on PATH. Install Android platform-tools and re-run, or pass -AdbBin with the full adb.exe path."
}

$devicesRaw = & $AdbBin devices
$emulatorLines = $devicesRaw | Where-Object { $_ -match "^emulator-\d+\s+device$" }
if (-not $emulatorLines) {
    throw "No Android emulator detected. Start an emulator first, then re-run capture."
}

Write-Host "Starting Android emulator network capture to $pcapPath"
$captureStarted = $false
$startOutput = & $AdbBin emu network capture start "$pcapPath" 2>&1
$startOutput | Out-Host
if ($LASTEXITCODE -ne 0) {
    throw "Failed to start emulator network capture (adb exit code $LASTEXITCODE)."
}
if (($startOutput | ForEach-Object { $_.ToString() }) -match "^\s*KO:") {
    throw "Emulator rejected network capture start. Verify output path exists and emulator supports capture."
}
$captureStarted = $true

try {
    Write-Host "Capture running for $DurationSeconds seconds. Exercise Scout foreground/background flows now."
    Start-Sleep -Seconds $DurationSeconds
}
finally {
    if ($captureStarted) {
        Write-Host "Stopping Android emulator network capture"
        $stopOutput = & $AdbBin emu network capture stop 2>&1
        $stopOutput | Out-Host
        if ($LASTEXITCODE -ne 0) {
            Write-Warning "adb reported non-zero exit code while stopping capture: $LASTEXITCODE"
        }
        if (($stopOutput | ForEach-Object { $_.ToString() }) -match "^\s*KO:") {
            Write-Warning "Emulator reported KO while stopping network capture."
        }
    }
}

$hasTshark = Get-Command $TsharkBin -ErrorAction SilentlyContinue
if (-not $hasTshark) {
    Write-Warning "tshark not found on PATH. Install Wireshark/tshark to auto-extract endpoint domains."
    Write-Host "PCAP ready at: $pcapPath"
    exit 0
}

if (-not (Test-Path $pcapPath)) {
    throw "Capture pcap not found at: $pcapPath"
}

Write-Host "Extracting DNS and TLS SNI endpoints to $endpointsPath"
$rawLines = & $TsharkBin -r $pcapPath -Y "dns.qry.name || tls.handshake.extensions_server_name" -T fields -e dns.qry.name -e tls.handshake.extensions_server_name

$normalized = $rawLines |
    ForEach-Object { $_.ToString().Trim() } |
    Where-Object { $_ -ne "" } |
    ForEach-Object { $_ -split "\s+" } |
    ForEach-Object { $_.Trim().ToLowerInvariant() } |
    Where-Object { $_ -ne "" -and $_ -ne "-" } |
    Sort-Object -Unique

$normalized | Set-Content -Path $endpointsPath -Encoding utf8

Write-Host "Capture complete."
Write-Host "PCAP: $pcapPath"
Write-Host "Endpoints: $endpointsPath"
