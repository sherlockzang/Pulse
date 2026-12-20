param(
    [ValidateSet("win-x64", "win-arm64")]
    [string]$Runtime = "win-x64",
    [string]$Configuration = "Release",
    [string]$Version = "",
    [string]$Channel = "stable",
    [switch]$SkipTests,
    [switch]$SkipPack,
    [string]$OutputDir = ""
)

$ErrorActionPreference = "Stop"
$ProgressPreference = "SilentlyContinue"

$Root = Resolve-Path (Join-Path $PSScriptRoot "..")
$VersionCfg = Get-Content (Join-Path $Root "Config\version.json") -Raw | ConvertFrom-Json
if ([string]::IsNullOrWhiteSpace($Version)) { $Version = $VersionCfg.marketingVersion }
$BuildNum = [int]$VersionCfg.buildNumber
if ([string]::IsNullOrWhiteSpace($OutputDir)) { $OutputDir = Join-Path $Root "dist\$Runtime" }

New-Item -ItemType Directory -Force -Path $OutputDir | Out-Null

Write-Host "==> Building Pulse for Windows v$Version (Build $BuildNum, $Runtime, $Configuration)"

if (-not $SkipTests) {
    Write-Host "[1/5] Running Pulse.Core.Tests (xUnit)..."
    dotnet test (Join-Path $Root "src\Pulse.Core.Tests\Pulse.Core.Tests.csproj") -c $Configuration --no-restore
    if ($LASTEXITCODE -ne 0) { throw "dotnet test failed with exit code $LASTEXITCODE" }
}

$PublishAppDir = Join-Path $OutputDir "publish-app"
$PublishWidgetsDir = Join-Path $OutputDir "publish-widgets"
if (Test-Path $PublishAppDir) { Remove-Item $PublishAppDir -Recurse -Force }
if (Test-Path $PublishWidgetsDir) { Remove-Item $PublishWidgetsDir -Recurse -Force }

Write-Host "[2/5] Publishing WinUI 3 app ($Runtime, self-contained)..."
dotnet publish (Join-Path $Root "src\Pulse.Windows.App\Pulse.Windows.App.csproj") `
    -c $Configuration `
    -r $Runtime `
    --self-contained true `
    -p:PublishSingleFile=false `
    -p:Version=$Version `
    -p:InformationalVersion="$Version+build.$BuildNum" `
    -o $PublishAppDir
if ($LASTEXITCODE -ne 0) { throw "dotnet publish (App) failed with exit code $LASTEXITCODE" }

Write-Host "[3/5] Publishing Windows 11 native Widgets provider ($Runtime)..."
dotnet publish (Join-Path $Root "src\Pulse.Windows.Widgets\Pulse.Windows.Widgets.csproj") `
    -c $Configuration `
    -r $Runtime `
    --self-contained true `
    -o $PublishWidgetsDir
if ($LASTEXITCODE -ne 0) { throw "dotnet publish (Widgets) failed with exit code $LASTEXITCODE" }

# Copy Widgets provider beside main app so user can optionally register Win11 Widgets Board
$WidgetsTarget = Join-Path $PublishAppDir "Widgets"
New-Item -ItemType Directory -Force -Path $WidgetsTarget | Out-Null
Copy-Item (Join-Path $PublishWidgetsDir "*") $WidgetsTarget -Recurse -Force

# Optional Authenticode signing when certificate environment variables are supplied
if ($env:PULSE_WIN_CODESIGN_PFX -and (Test-Path $env:PULSE_WIN_CODESIGN_PFX)) {
    Write-Host "[3.5/5] Applying Authenticode signature..."
    $signtool = Get-ChildItem "${env:ProgramFiles(x86)}\Windows Kits\10\bin" -Recurse -Filter "signtool.exe" -ErrorAction SilentlyContinue |
        Where-Object { $_.FullName -match "x64\\signtool\.exe$" } |
        Sort-Object FullName -Descending | Select-Object -First 1 -ExpandProperty FullName
    if ($signtool) {
        & $signtool sign /f $env:PULSE_WIN_CODESIGN_PFX /p $env:PULSE_WIN_CODESIGN_PASSWORD /fd SHA256 /tr "http://timestamp.digicert.com" /td SHA256 (Join-Path $PublishAppDir "Pulse.exe")
    }
}

$PortableZip = Join-Path $OutputDir "Pulse-$Version-$Runtime-portable.zip"
if (Test-Path $PortableZip) { Remove-Item $PortableZip -Force }
Write-Host "[4/5] Creating portable archive $PortableZip..."
Compress-Archive -Path (Join-Path $PublishAppDir "*") -DestinationPath $PortableZip -CompressionLevel Optimal

if (-not $SkipPack) {
    $VelopackOut = Join-Path $OutputDir "velopack"
    New-Item -ItemType Directory -Force -Path $VelopackOut | Out-Null
    $VpkChannel = if ($Channel -eq "beta") { "win-beta" } else { "win" }

    Write-Host "[5/5] Packing Velopack installer & delta release (channel=$VpkChannel)..."
    vpk pack `
        --packId $VersionCfg.packId `
        --packVersion $Version `
        --packDir $PublishAppDir `
        --mainExe "Pulse.exe" `
        --packTitle "Pulse" `
        --channel $VpkChannel `
        --outputDir $VelopackOut
    if ($LASTEXITCODE -ne 0) { throw "vpk pack failed with exit code $LASTEXITCODE" }

    # Generate manifest JSON (and detached ECDSA P-256 signature if private key env var is set)
    $Assets = @()
    foreach ($f in Get-ChildItem $VelopackOut -File | Where-Object { $_.Extension -in @(".exe", ".nupkg", ".zip") }) {
        $hash = (Get-FileHash $f.FullName -Algorithm SHA256).Hash.ToLowerInvariant()
        $Assets += [ordered]@{
            fileName = $f.Name
            sha256 = $hash
            sizeBytes = $f.Length
        }
    }
    $ManifestObj = [ordered]@{
        schemaVersion = 1
        version = $Version
        buildNumber = $BuildNum
        channel = $Channel
        publishedAt = (Get-Date).ToUniversalTime().ToString("o")
        releaseNotes = "Pulse for Windows v$Version (Build $BuildNum)"
        assets = $Assets
    }
    $ManifestPath = Join-Path $VelopackOut "pulse-win-manifest.json"
    $ManifestJson = $ManifestObj | ConvertTo-Json -Depth 5
    [System.IO.File]::WriteAllText($ManifestPath, $ManifestJson, [System.Text.UTF8Encoding]::new($false))

    if (-not [string]::IsNullOrWhiteSpace($env:PULSE_WIN_UPDATE_SIGNING_KEY)) {
        Write-Host "Signing pulse-win-manifest.json with ECDSA P-256 private key..."
        $bytes = [System.IO.File]::ReadAllBytes($ManifestPath)
        $ecdsa = [System.Security.Cryptography.ECDsa]::Create()
        $ecdsa.ImportFromPem($env:PULSE_WIN_UPDATE_SIGNING_KEY)
        $sig = $ecdsa.SignData($bytes, [System.Security.Cryptography.HashAlgorithmName]::SHA256)
        [System.IO.File]::WriteAllText("$ManifestPath.sig", [Convert]::ToBase64String($sig), [System.Text.UTF8Encoding]::new($false))
        $ecdsa.Dispose()
    } else {
        Write-Host "Note: PULSE_WIN_UPDATE_SIGNING_KEY not set — pulse-win-manifest.json generated unsigned (CI verification uses an ephemeral test key)."
    }
}

Write-Host "==> Build completed cleanly. Outputs in $OutputDir"
