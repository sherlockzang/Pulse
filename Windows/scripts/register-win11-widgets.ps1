param(
    [switch]$Unregister
)

$ErrorActionPreference = "Stop"

# Prefer co-located Widgets\ directory inside published/installed Pulse folder
$Candidates = @(
    (Join-Path $PSScriptRoot "Widgets"),
    (Join-Path $PSScriptRoot "..\Widgets"),
    (Join-Path $PSScriptRoot "..\src\Pulse.Windows.Widgets")
)
$WidgetsDir = $Candidates | Where-Object { Test-Path (Join-Path $_ "AppxManifest.xml") } | Select-Object -First 1
if (-not $WidgetsDir) {
    throw "Cannot locate Widgets\AppxManifest.xml relative to $PSScriptRoot."
}
$Manifest = Resolve-Path (Join-Path $WidgetsDir "AppxManifest.xml")

if ($Unregister) {
    $pkg = Get-AppxPackage -Name "Pulse.Windows.Widgets" -ErrorAction SilentlyContinue
    if ($pkg) {
        Remove-AppxPackage -Package $pkg.PackageFullName
        Write-Host "Unregistered Pulse Windows 11 Widgets provider."
    } else {
        Write-Host "Pulse.Windows.Widgets is not registered."
    }
    exit 0
}

Write-Host "Registering Pulse Windows 11 Widgets provider from $Manifest..."
Write-Host "Note: Requires Windows 11 Developer Mode enabled for unpacked local registration (or a signed MSIX sparse package)."
Add-AppxPackage -Register $Manifest
Write-Host "Done! Open Windows 11 Widgets Board (Win+W) and click '+' to add any of the 6 Pulse widgets."
