param(
    [string]$ReleaseId = "local-dev",
    [string]$PackagingMetricsPath = "dist\citadel\packaging_metrics.json"
)

$ErrorActionPreference = "Stop"

Write-Host "==> Step 1/3: Build PyInstaller package"
& build\pyinstaller\build_citadel.ps1 -ReleaseId $ReleaseId

if (-not (Test-Path $PackagingMetricsPath)) {
    Write-Host "No packaging metrics file found at $PackagingMetricsPath; creating default metrics."
    $defaultMetrics = @{
        bundle_size_mb = 0
        startup_time_ms = 0
    } | ConvertTo-Json
    $dir = Split-Path $PackagingMetricsPath -Parent
    if ($dir -and -not (Test-Path $dir)) {
        New-Item -ItemType Directory -Path $dir | Out-Null
    }
    $defaultMetrics | Set-Content -Path $PackagingMetricsPath
}

Write-Host "==> Step 2/3: Evaluate fallback policy"
python build\nuitka\select_backend.py `
  --policy build\nuitka\fallback_policy.json `
  --metrics $PackagingMetricsPath `
  --output dist\citadel\backend_decision.json

$decision = Get-Content dist\citadel\backend_decision.json | ConvertFrom-Json
if ($decision.fallback_triggered -eq $true) {
    Write-Host "==> Step 3/3: Fallback triggered, running Nuitka build"
    & build\nuitka\build_citadel_nuitka.ps1
} else {
    Write-Host "==> Step 3/3: Fallback not triggered, keeping PyInstaller artifact"
}

Write-Host "Release packaging workflow complete."
