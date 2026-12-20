param(
    [Parameter(Mandatory = $true)]
    [string]$Version,
    [ValidateSet("stable", "beta")]
    [string]$Channel = "stable",
    [ValidateSet("win-x64", "win-arm64")]
    [string]$Runtime = "win-x64",
    [switch]$DryRun
)

$ErrorActionPreference = "Stop"
$Root = Resolve-Path (Join-Path $PSScriptRoot "..")
$VersionFile = Join-Path $Root "Config\version.json"

if ($Version -notmatch '^\d+\.\d+\.\d+(-[A-Za-z0-9.]+)?$') {
    throw "Version must follow SemVer (e.g., 2.6.2 or 2.7.0-beta.1)"
}

$cfg = Get-Content $VersionFile -Raw | ConvertFrom-Json
$nextBuild = [int]$cfg.buildNumber + 1

if ($DryRun) {
    Write-Host "[dry-run] Would bump Windows version.json to v$Version (Build $nextBuild), channel=$Channel, runtime=$Runtime"
    Write-Host "[dry-run] Would build, pack with Velopack, sign manifest (ECDSA P-256), and prepare dist/$Runtime/velopack/"
    exit 0
}

$cfg.marketingVersion = $Version
$cfg.buildNumber = $nextBuild
$cfg.channel = $Channel
$cfg | ConvertTo-Json -Depth 4 | Set-Content -Path $VersionFile -Encoding UTF8

& (Join-Path $PSScriptRoot "build-windows.ps1") -Runtime $Runtime -Version $Version -Channel $Channel
Write-Host "Release artifacts ready in Windows/dist/$Runtime/velopack/ (review before uploading to GitHub tag win-v$Version)."
