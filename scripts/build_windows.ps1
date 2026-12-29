# KoeStream — Windows Build & Packaging Script (Delegado a scripts/release.py)
# Uso: .\scripts\build_windows.ps1

$ErrorActionPreference = "Stop"
$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$ProjectRoot = Split-Path -Parent $ScriptDir
Set-Location $ProjectRoot

Write-Host "====================================================================" -ForegroundColor Cyan
Write-Host " KoeStream — Compilando aplicación de Windows vía scripts/release.py" -ForegroundColor Cyan
Write-Host "====================================================================" -ForegroundColor Cyan

python "$ProjectRoot\scripts\release.py" --only-build --platform windows
if ($LASTEXITCODE -ne 0) {
    exit $LASTEXITCODE
}
