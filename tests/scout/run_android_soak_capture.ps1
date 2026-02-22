param(
    [string]$OutputDir = "tests/scout/evidence",
    [string]$CaptureName = "scout_phase5_soak",
    [ValidateSet("emulator", "device")] [string]$Mode = "device",
    [int]$DurationSeconds = 10800,
    [string]$AdbBin = "adb",
    [string]$TsharkBin = "tshark",
    [string]$DeviceSerial = "",
    [string]$LineHealthFile = "tests/scout/evidence/line_health.json",
    [string]$RuntimeReportOutput = "tests/scout/evidence/no_push_runtime_report.json"
)

$ErrorActionPreference = "Stop"

if ($DurationSeconds -lt 60) {
    throw "DurationSeconds must be at least 60 for soak capture."
}

$adbCommand = Get-Command $AdbBin -ErrorAction SilentlyContinue
if (-not $adbCommand) {
    throw "adb not found on PATH. Install Android platform-tools and re-run."
}

New-Item -ItemType Directory -Path $OutputDir -Force | Out-Null
$resolvedOutputDir = (Resolve-Path $OutputDir).Path

$devicesRaw = & $AdbBin devices
$deviceLines = $devicesRaw | Where-Object { $_ -match "^\S+\s+device$" }
if (-not $deviceLines) {
    throw "No connected Android devices/emulators detected via `adb devices`."
}

$selectedSerial = $DeviceSerial.Trim()
if ([string]::IsNullOrWhiteSpace($selectedSerial)) {
    $firstDeviceLine = @($deviceLines)[0]
    $selectedSerial = ($firstDeviceLine -split "\s+")[0]
}

$pcapPath = [System.IO.Path]::GetFullPath((Join-Path $resolvedOutputDir "$CaptureName.pcap"))
$endpointsPath = [System.IO.Path]::GetFullPath((Join-Path $resolvedOutputDir "$CaptureName.endpoints.txt"))

Write-Host "Using device serial: $selectedSerial"
Write-Host "Capture mode: $Mode"
Write-Host "Duration: $DurationSeconds seconds"

if ($Mode -eq "emulator") {
    if (-not $selectedSerial.StartsWith("emulator-")) {
        throw "Mode=emulator requires an emulator serial (got: $selectedSerial)"
    }
    $startOutput = & $AdbBin -s $selectedSerial emu network capture start "$pcapPath" 2>&1
    $startOutput | Out-Host
    if ($LASTEXITCODE -ne 0) {
        throw "Failed to start emulator soak capture (adb exit code $LASTEXITCODE)."
    }
    if (($startOutput | ForEach-Object { $_.ToString() }) -match "^\s*KO:") {
        throw "Emulator rejected soak capture start. Verify output path exists and emulator supports capture."
    }
    try {
        Write-Host "Capture running. Exercise Scout foreground/background for soak period."
        Start-Sleep -Seconds $DurationSeconds
    }
    finally {
        $stopOutput = & $AdbBin -s $selectedSerial emu network capture stop 2>&1
        $stopOutput | Out-Host
        if ($LASTEXITCODE -ne 0) {
            Write-Warning "adb reported non-zero exit code while stopping soak capture: $LASTEXITCODE"
        }
        if (($stopOutput | ForEach-Object { $_.ToString() }) -match "^\s*KO:") {
            Write-Warning "Emulator reported KO while stopping soak capture."
        }
    }
}
else {
    $remotePcapPath = "/sdcard/$CaptureName.pcap"
    $tcpdumpPath = (& $AdbBin -s $selectedSerial shell "which tcpdump").Trim()
    if ([string]::IsNullOrWhiteSpace($tcpdumpPath)) {
        throw "tcpdump not available on device. Install tcpdump on the device or use emulator mode."
    }
    Write-Host "Starting device tcpdump at $remotePcapPath"
    $captureProcess = Start-Process -FilePath $AdbBin -ArgumentList @(
        "-s", $selectedSerial, "shell",
        "su -c `"tcpdump -i any -p -s 0 -w $remotePcapPath`""
    ) -NoNewWindow -PassThru
    try {
        Write-Host "Capture running. Exercise Scout foreground/background for soak period."
        Start-Sleep -Seconds $DurationSeconds
    }
    finally {
        try {
            & $AdbBin -s $selectedSerial shell "su -c `"pkill -f tcpdump`"" | Out-Host
        }
        catch {
            Write-Warning "Failed to stop tcpdump via pkill: $_"
        }
        if ($captureProcess -and -not $captureProcess.HasExited) {
            Stop-Process -Id $captureProcess.Id -Force -ErrorAction SilentlyContinue
        }
    }
    Write-Host "Pulling PCAP to $pcapPath"
    & $AdbBin -s $selectedSerial pull $remotePcapPath $pcapPath | Out-Host
    & $AdbBin -s $selectedSerial shell "rm -f $remotePcapPath" | Out-Host
}

$hasTshark = Get-Command $TsharkBin -ErrorAction SilentlyContinue
if (-not $hasTshark) {
    throw "tshark not found on PATH. Install Wireshark/tshark for endpoint extraction."
}

if (-not (Test-Path $pcapPath)) {
    throw "Soak capture pcap not found at: $pcapPath"
}

Write-Host "Extracting DNS/TLS endpoints to $endpointsPath"
$rawLines = & $TsharkBin -r $pcapPath -Y "dns.qry.name || tls.handshake.extensions_server_name" -T fields -e dns.qry.name -e tls.handshake.extensions_server_name
$normalized = $rawLines |
    ForEach-Object { $_.ToString().Trim() } |
    Where-Object { $_ -ne "" } |
    ForEach-Object { $_ -split "\s+" } |
    ForEach-Object { $_.Trim().ToLowerInvariant() } |
    Where-Object { $_ -ne "" -and $_ -ne "-" } |
    Sort-Object -Unique
Set-Content -Path $endpointsPath -Encoding utf8 -Value ($normalized -join [Environment]::NewLine)

if (-not (Test-Path $LineHealthFile)) {
    throw "Line health telemetry file not found: $LineHealthFile"
}

Write-Host "Validating runtime no-push report with transparency states"
python tests/scout/validate_no_push_runtime.py `
    --endpoints-file $endpointsPath `
    --line-health-file $LineHealthFile `
    --require-line-health-coverage `
    --require-transparency-states `
    --output $RuntimeReportOutput

Write-Host "Enforcing no-relay release gate"
python tests/scout/enforce_no_relay_release_gate.py --report $RuntimeReportOutput

Write-Host "Android soak capture complete."
Write-Host "PCAP: $pcapPath"
Write-Host "Endpoints: $endpointsPath"
Write-Host "Runtime report: $RuntimeReportOutput"
