# Build the 9router CLI tarball (same layout as the npm package) for a VPS that
# runs `npm i -g 9router`. Ships NO local settings — data stays on the VPS.
#
#   powershell -ExecutionPolicy Bypass -File scripts\pack-npm-vps.ps1 [-HeapMB 32768] [-OutDir F:\deploy]
#
# On the VPS: copy the output folder, then run deploy.cmd (or deploy.ps1).
#
# Output is stamped to the minute so builds never overwrite each other:
#   <OutDir>-yyyyMMdd-HHmm\9router-<ver>-yyyyMMdd-HHmm.tgz  (+ <OutDir>-yyyyMMdd-HHmm.zip)

param(
  [string]$OutDir = (Join-Path (Split-Path $PSScriptRoot -Parent | Split-Path -Parent) "9router-npm-deploy"),
  [int]$HeapMB = 0
)

$ErrorActionPreference = "Stop"
$HEAP_RAM_RATIO = 0.75
$MIN_HEAP_MB = 4096
$Root = Resolve-Path (Join-Path $PSScriptRoot "..")
$BuildStamp = Get-Date -Format "yyyyMMdd-HHmm"
$OutDir = "$OutDir-$BuildStamp"
Set-Location $Root

if ($HeapMB -le 0) {
  $totalMB = [math]::Floor((Get-CimInstance Win32_ComputerSystem).TotalPhysicalMemory / 1MB)
  $HeapMB = [math]::Max($MIN_HEAP_MB, [math]::Floor($totalMB * $HEAP_RAM_RATIO))
}
$env:NODE_OPTIONS = "--max-old-space-size=$HeapMB"
$env:NEXT_TELEMETRY_DISABLED = "1"

if (-not (Test-Path "cli\node_modules\esbuild")) {
  Write-Host "==> Installing CLI build deps"
  npm install --prefix cli --no-audit --no-fund
  if ($LASTEXITCODE -ne 0) { throw "cli npm install failed" }
}

$ver = (Get-Content "cli\package.json" -Raw | ConvertFrom-Json).version
$tgzName = "9router-$ver.tgz"
Remove-Item (Join-Path $Root $tgzName) -Force -ErrorAction SilentlyContinue

# build-cli.js already builds with a fake HOME/APPDATA, so no local settings leak in.
Write-Host "==> npm run cli:pack (NODE_OPTIONS=$env:NODE_OPTIONS)"
npm run cli:pack
if ($LASTEXITCODE -ne 0) { throw "cli:pack failed ($LASTEXITCODE)" }

$tgz = Join-Path $Root $tgzName
if (-not (Test-Path $tgz)) { throw "Missing $tgz after pack" }

if (Test-Path $OutDir) { Remove-Item $OutDir -Recurse -Force }
New-Item -ItemType Directory -Path $OutDir | Out-Null
Move-Item $tgz (Join-Path $OutDir "9router-$ver-$BuildStamp.tgz")
Copy-Item (Join-Path $PSScriptRoot "vps-deploy-npm.ps1") (Join-Path $OutDir "deploy.ps1")
Set-Content -Path (Join-Path $OutDir "deploy.cmd") -Encoding ASCII -Value @'
@echo off
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0deploy.ps1" %*
'@

$zip = "$OutDir.zip"
Remove-Item $zip -Force -ErrorAction SilentlyContinue
Compress-Archive -Path (Join-Path $OutDir "*") -DestinationPath $zip -CompressionLevel Optimal

Write-Host ""
Write-Host "Done: $OutDir  (zip: $zip)"
Write-Host "VPS: extract, then run deploy.cmd"
