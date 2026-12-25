param(
    [ValidateSet("win-x64", "win-arm64")]
    [string]$Runtime = "win-x64",
    [string]$Configuration = "Release",
    [string]$Version = "",
    [string]$Channel = "",
    [switch]$SkipTests,
    [switch]$SkipPack,
    [switch]$RequireSignature,
    [string]$OutputDir = ""
)

$ErrorActionPreference = "Stop"
$ProgressPreference = "SilentlyContinue"

$Root = Resolve-Path (Join-Path $PSScriptRoot "..")
$VersionCfg = Get-Content (Join-Path $Root "Config\version.json") -Raw | ConvertFrom-Json
if ([string]::IsNullOrWhiteSpace($Version)) { $Version = $VersionCfg.marketingVersion }
if ([string]::IsNullOrWhiteSpace($Channel)) {
    $Channel = if (-not [string]::IsNullOrWhiteSpace($VersionCfg.channel)) { $VersionCfg.channel } else { "stable" }
}
$BuildNum = [int]$VersionCfg.buildNumber
$NumericBase = ($Version -replace '-.*$', '')
$AssemblyVer = "$NumericBase.$BuildNum"
if ([string]::IsNullOrWhiteSpace($OutputDir)) { $OutputDir = Join-Path $Root "dist\$Runtime" }

New-Item -ItemType Directory -Force -Path $OutputDir | Out-Null

Write-Host "==> Building Pulse for Windows v$Version (Build $BuildNum, Assembly $AssemblyVer, $Runtime, $Channel, $Configuration)"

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
    -p:AssemblyVersion=$AssemblyVer `
    -p:FileVersion=$AssemblyVer `
    -p:InformationalVersion="$Version+build.$BuildNum" `
    -o $PublishAppDir
if ($LASTEXITCODE -ne 0) { throw "dotnet publish (App) failed with exit code $LASTEXITCODE" }

# Patch bundled Assets\version.json so runtime version & channel match the actual release build (keeps public key intact!)
$BundledVersionPath = Join-Path $PublishAppDir "Assets\version.json"
if (Test-Path $BundledVersionPath) {
    $bv = Get-Content $BundledVersionPath -Raw | ConvertFrom-Json
    $bv.marketingVersion = $Version
    $bv.buildNumber = $BuildNum
    $bv.channel = $Channel
    [System.IO.File]::WriteAllText($BundledVersionPath, ($bv | ConvertTo-Json -Depth 5), [System.Text.UTF8Encoding]::new($false))
}

Write-Host "[3/5] Publishing Windows 11 native Widgets provider ($Runtime)..."
dotnet publish (Join-Path $Root "src\Pulse.Windows.Widgets\Pulse.Windows.Widgets.csproj") `
    -c $Configuration `
    -r $Runtime `
    --self-contained true `
    -p:Version=$Version `
    -p:AssemblyVersion=$AssemblyVer `
    -p:FileVersion=$AssemblyVer `
    -o $PublishWidgetsDir
if ($LASTEXITCODE -ne 0) { throw "dotnet publish (Widgets) failed with exit code $LASTEXITCODE" }

# Copy Widgets provider + registration script beside main app so user can optionally register Win11 Widgets Board
$WidgetsTarget = Join-Path $PublishAppDir "Widgets"
New-Item -ItemType Directory -Force -Path $WidgetsTarget | Out-Null
Copy-Item (Join-Path $PublishWidgetsDir "*") $WidgetsTarget -Recurse -Force
$WidgetsManifest = Join-Path $WidgetsTarget "AppxManifest.xml"
if (Test-Path $WidgetsManifest) {
    $wm = Get-Content $WidgetsManifest -Raw
    $wm = [regex]::Replace($wm, '(<Identity\b[^>]*\bVersion=")[^"]+(")', "`${1}$AssemblyVer`${2}")
    [System.IO.File]::WriteAllText($WidgetsManifest, $wm, [System.Text.UTF8Encoding]::new($false))
}
Copy-Item (Join-Path $PSScriptRoot "register-win11-widgets.ps1") (Join-Path $PublishAppDir "register-win11-widgets.ps1") -Force

# Optional Authenticode signing when certificate environment variables are supplied
if ($env:PULSE_WIN_CODESIGN_PFX -and (Test-Path $env:PULSE_WIN_CODESIGN_PFX)) {
    Write-Host "[3.5/5] Applying Authenticode signature..."
    $signtool = Get-ChildItem "${env:ProgramFiles(x86)}\Windows Kits\10\bin" -Recurse -Filter "signtool.exe" -ErrorAction SilentlyContinue |
        Where-Object { $_.FullName -match "x64\\signtool\.exe$" } |
        Sort-Object FullName -Descending | Select-Object -First 1 -ExpandProperty FullName
    if ($signtool) {
        & $signtool sign /f $env:PULSE_WIN_CODESIGN_PFX /p $env:PULSE_WIN_CODESIGN_PASSWORD /fd SHA256 /tr "http://timestamp.digicert.com" /td SHA256 (Join-Path $PublishAppDir "Pulse.exe")
        if ($LASTEXITCODE -ne 0) { throw "signtool failed with exit code $LASTEXITCODE" }
    }
}

$PortableZip = Join-Path $OutputDir "Pulse-$Version-$Runtime-portable.zip"
if (Test-Path $PortableZip) { Remove-Item $PortableZip -Force }
Write-Host "[4/5] Creating portable archive $PortableZip..."
Compress-Archive -Path (Join-Path $PublishAppDir "*") -DestinationPath $PortableZip -CompressionLevel Optimal

if (-not $SkipPack) {
    $VelopackOut = Join-Path $OutputDir "velopack"
    New-Item -ItemType Directory -Force -Path $VelopackOut | Out-Null
    $VpkChannel = if ($Channel -eq "beta") { "$Runtime-beta" } else { $Runtime }
    $IconPath = Join-Path $Root "src\Pulse.Windows.App\Assets\Pulse.ico"

    Write-Host "[5/5] Packing Velopack installer & full package (channel=$VpkChannel)..."
    $VpkArgs = @(
        "pack",
        "--packId", $VersionCfg.packId,
        "--packVersion", $Version,
        "--packDir", $PublishAppDir,
        "--mainExe", "Pulse.exe",
        "--packTitle", "Pulse",
        "--channel", $VpkChannel,
        # No deltas: a package rebuilt from them never has the signed SHA-256. Without them, installed copies up to
        # 3.2.7-beta.1, which still try deltas, also download the full package.
        "--delta", "None",
        "--outputDir", $VelopackOut
    )
    if (Test-Path $IconPath) {
        $VpkArgs += @("--icon", $IconPath)
    }
    & vpk @VpkArgs
    if ($LASTEXITCODE -ne 0) { throw "vpk pack failed with exit code $LASTEXITCODE" }

    # Generate architecture+channel-scoped manifest JSON (include ONLY current-version .nupkg + .exe + .zip)
    $Assets = @()
    foreach ($f in Get-ChildItem $VelopackOut -File | Where-Object {
        ($_.Extension -in @(".exe", ".zip")) -or ($_.Extension -eq ".nupkg" -and $_.Name -like "*$Version*")
    }) {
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
        releaseNotes = "Pulse for Windows v$Version (Build $BuildNum, $Runtime)"
        assets = $Assets
    }
    $ManifestPath = Join-Path $VelopackOut "pulse-$VpkChannel-manifest.json"
    $ManifestJson = $ManifestObj | ConvertTo-Json -Depth 5
    [System.IO.File]::WriteAllText($ManifestPath, $ManifestJson, [System.Text.UTF8Encoding]::new($false))

    if (-not [string]::IsNullOrWhiteSpace($env:PULSE_WIN_UPDATE_SIGNING_KEY)) {
        Write-Host "Signing pulse-$VpkChannel-manifest.json with ECDSA P-256 private key..."
        $bytes = [System.IO.File]::ReadAllBytes($ManifestPath)
        $ecdsa = [System.Security.Cryptography.ECDsa]::Create()
        $ecdsa.ImportFromPem($env:PULSE_WIN_UPDATE_SIGNING_KEY)
        $sig = $ecdsa.SignData($bytes, [System.Security.Cryptography.HashAlgorithmName]::SHA256)
        [System.IO.File]::WriteAllText("$ManifestPath.sig", [Convert]::ToBase64String($sig), [System.Text.UTF8Encoding]::new($false))
        $ecdsa.Dispose()
    } elseif ($RequireSignature) {
        throw "PULSE_WIN_UPDATE_SIGNING_KEY is required when -RequireSignature is specified!"
    } else {
        Write-Host "Note: PULSE_WIN_UPDATE_SIGNING_KEY not set — pulse-$VpkChannel-manifest.json generated unsigned (CI verification uses an ephemeral test key)."
    }
}

Write-Host "==> Build completed cleanly. Outputs in $OutputDir"
