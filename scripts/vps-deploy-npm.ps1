# One-command deploy of a locally built 9router CLI tarball onto a VPS that
# runs the npm-global install. Data/DB (DATA_DIR or %APPDATA%\9router) is never
# touched: it lives outside the npm package dir. A backup is taken first anyway.
#
#   powershell -ExecutionPolicy Bypass -File deploy.ps1 [-NoStart] [-Port 20128] [-NoBackup]

param(
  [switch]$NoStart,
  [switch]$NoBackup,
  [int]$Port = 20128
)

$ErrorActionPreference = "Stop"
$here = $PSScriptRoot
$BACKUP_EXCLUDES = @("runtime", "bin", "logs")

$tgz = Get-ChildItem $here -Filter "9router-*.tgz" | Sort-Object LastWriteTime -Descending | Select-Object -First 1
if (-not $tgz) { throw "No 9router-*.tgz next to deploy.ps1" }

if (-not (Get-Command npm -ErrorAction SilentlyContinue)) { throw "npm not found on PATH (install Node.js 20+ LTS)" }

$dataDir = if ($env:DATA_DIR) { $env:DATA_DIR } else { Join-Path $env:APPDATA "9router" }
$dbFile = Join-Path $dataDir "db\data.sqlite"
Write-Host "==> Package : $($tgz.Name)"
Write-Host "==> DATA_DIR: $dataDir"

$dbBefore = if (Test-Path $dbFile) { (Get-Item $dbFile).Length } else { $null }
if ($null -eq $dbBefore) { Write-Warning "No existing DB at $dbFile (fresh install?)" }

if (-not $NoBackup -and (Test-Path $dataDir)) {
  $stamp = Get-Date -Format "yyyyMMdd-HHmmss"
  $backup = "$dataDir-backup-$stamp"
  Write-Host "==> Backup data -> $backup"
  New-Item -ItemType Directory -Path $backup -Force | Out-Null
  Get-ChildItem $dataDir -Force | Where-Object { $BACKUP_EXCLUDES -notcontains $_.Name } |
    ForEach-Object { Copy-Item $_.FullName (Join-Path $backup $_.Name) -Recurse -Force }
}

$globalRoot = (npm root -g).Trim()
$pkgDir = Join-Path $globalRoot "9router"
$oldVersion = if (Test-Path "$pkgDir\package.json") { (Get-Content "$pkgDir\package.json" -Raw | ConvertFrom-Json).version } else { "none" }
Write-Host "==> Installed version: $oldVersion"

Write-Host "==> Stopping running 9router"
$escaped = [regex]::Escape($pkgDir)
Get-CimInstance Win32_Process -Filter "Name='node.exe'" |
  Where-Object { $_.CommandLine -match $escaped -or $_.CommandLine -match '\\9router\\(cli\.js|app\\)' } |
  ForEach-Object {
    Write-Host "  kill PID $($_.ProcessId)"
    Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue
  }
Start-Sleep -Seconds 2

Write-Host "==> npm install -g $($tgz.Name)"
npm install -g "$($tgz.FullName)" --no-audit --no-fund
if ($LASTEXITCODE -ne 0) { throw "npm install failed ($LASTEXITCODE). Data untouched; old backup kept." }

$newVersion = (Get-Content "$pkgDir\package.json" -Raw | ConvertFrom-Json).version
Write-Host "==> Installed version: $newVersion"

if ($null -ne $dbBefore) {
  if (-not (Test-Path $dbFile)) { throw "DB missing after install: $dbFile — restore from backup" }
  Write-Host "==> DB kept: $dbFile ($((Get-Item $dbFile).Length) bytes)"
}

if (-not $NoStart) {
  Write-Host "==> Starting 9router on port $Port (auto-update disabled to keep this build)"
  Start-Process -FilePath "cmd.exe" -ArgumentList "/k", "9router --no-browser --skip-update --port $Port" -WorkingDirectory $env:USERPROFILE
}

Write-Host ""
Write-Host "Done. Always start with --skip-update, otherwise 9router may self-update to npm @latest and replace this build."
