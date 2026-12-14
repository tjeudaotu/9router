# Pack a portable Windows VPS folder: prebuilt server + current settings.
#
# Preferred (no local Next build — uses published npm app bundle):
#   powershell -ExecutionPolicy Bypass -File scripts\pack-windows-vps.ps1
#
# From a local `npm run build` standalone (optional):
#   powershell -ExecutionPolicy Bypass -File scripts\pack-windows-vps.ps1 -FromStandalone
#
# Options:
#   -OutDir F:\deploy\9router-windows
#   -SkipData
#   -DataDir "C:\path\to\9router-data"
#   -Zip
#
# Output is stamped to the minute: <OutDir>-yyyyMMdd-HHmm (+ .zip).

param(
  # Keep output outside the repo: Tailwind scans the repo root and chokes on bundled chunks.
  [string]$OutDir = (Join-Path (Split-Path $PSScriptRoot -Parent | Split-Path -Parent) "dist-windows-vps"),
  [string]$DataDir = "",
  [switch]$SkipData,
  [switch]$FromStandalone,
  [switch]$Build,
  [int]$HeapMB = 0,
  [switch]$Zip
)

$ErrorActionPreference = "Stop"
$Root = Resolve-Path (Join-Path $PSScriptRoot "..")
$BuildStamp = Get-Date -Format "yyyyMMdd-HHmm"
$OutDir = "$OutDir-$BuildStamp"
Set-Location $Root

if ($Build) {
  if ($HeapMB -le 0) {
    $totalMB = [math]::Floor((Get-CimInstance Win32_ComputerSystem).TotalPhysicalMemory / 1MB)
    $HeapMB = [math]::Max(4096, [math]::Floor($totalMB * 0.75))
  }
  $env:NODE_OPTIONS = "--max-old-space-size=$HeapMB"
  $env:NEXT_TELEMETRY_DISABLED = "1"
  # nft (Next output tracing) statically evaluates os.homedir()-based paths in app code
  # (e.g. join(home, "AppData", "Local")) and globs them; on a dev box that tree is huge
  # and the build hangs. Build with an empty fake home — also keeps local settings out.
  $homeVars = @("USERPROFILE", "HOME", "APPDATA", "LOCALAPPDATA")
  $origHome = @{}
  foreach ($v in $homeVars) { $origHome[$v] = [Environment]::GetEnvironmentVariable($v) }
  $fakeHome = Join-Path $env:TEMP "9router-build-home"
  if (Test-Path $fakeHome) { Remove-Item $fakeHome -Recurse -Force }
  $fakeRoaming = Join-Path $fakeHome "AppData\Roaming"
  $fakeLocal = Join-Path $fakeHome "AppData\Local"
  New-Item -ItemType Directory -Path $fakeRoaming, $fakeLocal -Force | Out-Null
  $env:USERPROFILE = $fakeHome
  $env:HOME = $fakeHome
  $env:APPDATA = $fakeRoaming
  $env:LOCALAPPDATA = $fakeLocal
  Write-Host "==> npm run build (NODE_OPTIONS=$env:NODE_OPTIONS, fake home $fakeHome)"
  try {
    npm run build
    if ($LASTEXITCODE -ne 0) { throw "npm run build failed ($LASTEXITCODE)" }
  } finally {
    foreach ($v in $homeVars) { [Environment]::SetEnvironmentVariable($v, $origHome[$v], "Process") }
  }
  $FromStandalone = $true
}

function Copy-Tree($src, $dest) {
  if (-not (Test-Path $src)) { throw "Missing source: $src" }
  $destParent = Split-Path $dest -Parent
  if ($destParent -and -not (Test-Path $destParent)) {
    New-Item -ItemType Directory -Path $destParent -Force | Out-Null
  }
  Copy-Item $src $dest -Recurse -Force
}

Write-Host "==> Preparing $OutDir"
if (Test-Path $OutDir) {
  Remove-Item $OutDir -Recurse -Force
}
New-Item -ItemType Directory -Path $OutDir | Out-Null
$appDir = Join-Path $OutDir "app"
$dataOut = Join-Path $OutDir "data"

if ($FromStandalone) {
  $standalone = Join-Path $Root ".next\standalone"
  if (-not (Test-Path $standalone)) {
    throw "Missing .next\standalone. Run 'npm run build' first, or omit -FromStandalone."
  }
  Write-Host "==> Copying local standalone build"
  Copy-Tree $standalone $appDir
  $extras = @(
    @{ Src = "public"; Dest = "public" },
    @{ Src = ".next\static"; Dest = ".next\static" },
    @{ Src = "custom-server.js"; Dest = "custom-server.js" },
    @{ Src = "open-sse"; Dest = "open-sse" },
    @{ Src = "src\mitm"; Dest = "src\mitm" },
    @{ Src = "node_modules\node-forge"; Dest = "node_modules\node-forge" },
    @{ Src = "node_modules\next"; Dest = "node_modules\next" },
    @{ Src = "node_modules\sql.js"; Dest = "node_modules\sql.js" },
    @{ Src = "node_modules\node-machine-id"; Dest = "node_modules\node-machine-id" }
  )
  foreach ($c in $extras) {
    $src = Join-Path $Root $c.Src
    if (-not (Test-Path $src)) { Write-Warning "Skip missing $($c.Src)"; continue }
    Copy-Tree $src (Join-Path $appDir $c.Dest)
    Write-Host "  + $($c.Src)"
  }
} else {
  $npmPrefix = (npm prefix -g).Trim()
  $pkg = Join-Path $npmPrefix "node_modules\9router"
  if (-not (Test-Path (Join-Path $pkg "app\server.js"))) {
    Write-Host "==> Installing 9router globally (for prebuilt app bundle)"
    npm install -g 9router
  }
  if (-not (Test-Path (Join-Path $pkg "app\server.js"))) {
    throw "npm package 9router has no app\server.js at $pkg"
  }
  $ver = (Get-Content (Join-Path $pkg "package.json") -Raw | ConvertFrom-Json).version
  Write-Host "==> Copying npm prebuilt app (9router@$ver)"
  Copy-Tree (Join-Path $pkg "app") $appDir
}

if (-not $SkipData) {
  if (-not $DataDir) { $DataDir = Join-Path $env:APPDATA "9router" }
  if (Test-Path $DataDir) {
    Write-Host "==> Copying settings from $DataDir"
    New-Item -ItemType Directory -Path $dataOut -Force | Out-Null
    # bin/runtime are large caches; VPS can recreate them.
    $excludeDirs = @("bin", "runtime")
    Get-ChildItem $DataDir -Force | ForEach-Object {
      if ($excludeDirs -contains $_.Name) {
        Write-Host "  skip $($_.Name)"
        return
      }
      Copy-Item $_.FullName (Join-Path $dataOut $_.Name) -Recurse -Force
    }
  } else {
    Write-Warning "No settings at $DataDir — empty data\"
    New-Item -ItemType Directory -Path $dataOut -Force | Out-Null
  }
}

# Never ship build-machine env/data inside the app bundle.
Get-ChildItem $appDir -Force -Filter ".env*" -ErrorAction SilentlyContinue | Remove-Item -Force

$startBat = @'
@echo off
setlocal
cd /d "%~dp0app"

if "%DATA_DIR%"=="" set "DATA_DIR=%~dp0data"
if "%PORT%"=="" set "PORT=20128"
if "%HOSTNAME%"=="" set "HOSTNAME=0.0.0.0"
if "%NODE_ENV%"=="" set "NODE_ENV=production"
if "%NEXT_TELEMETRY_DISABLED%"=="" set "NEXT_TELEMETRY_DISABLED=1"

where node >nul 2>nul
if errorlevel 1 (
  echo [ERROR] Node.js 20+ LTS required. Install from https://nodejs.org then reopen.
  exit /b 1
)

echo Starting 9Router on http://%HOSTNAME%:%PORT%
echo DATA_DIR=%DATA_DIR%
node custom-server.js
'@
Set-Content -Path (Join-Path $OutDir "start.bat") -Value $startBat -Encoding ASCII

$dataNote = if ($SkipData) {
@"
UPDATE package: contains NO settings/DB (no data\ folder).
To update an existing VPS install (e.g. C:\9router):
  1. Stop 9Router.
  2. Delete the old C:\9router\app folder (keep C:\9router\data!).
  3. Extract this package into C:\9router (overwrites app\, start.bat).
  4. Run start.bat - VPS settings in C:\9router\data are kept.
"@
} else { "" }

$readme = $dataNote + "`r`n" + @"
9Router Windows VPS package
===========================

Requires on VPS: Node.js 20+ LTS (x64).

1. Copy this folder to the VPS (e.g. C:\9router).
2. Allow inbound TCP 20128 in Windows Firewall.
3. Double-click start.bat (keep window open), or run as a service via NSSM/pm2.
4. Open http://<vps-ip>:20128/dashboard

Settings/DB are in .\data (migrated from the build machine).
Override: set DATA_DIR=... before start.bat.

Default password only applies to a brand-new empty DB.
Migrated data keeps your existing password, providers, API keys, JWT.
"@
Set-Content -Path (Join-Path $OutDir "README-DEPLOY.txt") -Value $readme -Encoding UTF8

if ($Zip) {
  $zipPath = "$OutDir.zip"
  if (Test-Path $zipPath) { Remove-Item $zipPath -Force }
  Write-Host "==> Creating $zipPath"
  Compress-Archive -Path (Join-Path $OutDir "*") -DestinationPath $zipPath -CompressionLevel Optimal
  Write-Host "Zip: $zipPath"
}

Write-Host ""
Write-Host "Done: $OutDir"
Write-Host "  app\      = server bundle"
if ($SkipData) { Write-Host "  (no data\ - VPS settings are kept)" } else { Write-Host "  data\     = settings/DB" }
Write-Host "  start.bat = run on VPS"
