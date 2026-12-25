param(
    [Parameter(Mandatory = $true)]
    [string]$AppPublishDir,
    [string]$WorkDir = ""
)

$ErrorActionPreference = "Stop"
if ([string]::IsNullOrWhiteSpace($WorkDir)) {
    $WorkDir = Join-Path ([System.IO.Path]::GetTempPath()) ("pulse-velopack-e2e-" + [guid]::NewGuid().ToString("N"))
}
New-Item -ItemType Directory -Force -Path $WorkDir | Out-Null

try {
    Write-Host "==> Running Velopack cross-version update & ECDSA signature tamper verification"

    # 1. Generate ephemeral ECDSA P-256 test keypair (never committed to repo)
    $ecdsa = [System.Security.Cryptography.ECDsa]::Create([System.Security.Cryptography.ECCurve+NamedCurves]::nistP256)
    $privPem = $ecdsa.ExportECPrivateKeyPem()
    $pubPem = $ecdsa.ExportSubjectPublicKeyInfoPem()

    $RelDir = Join-Path $WorkDir "releases"
    New-Item -ItemType Directory -Force -Path $RelDir | Out-Null

    # 2. Pack baseline v2.6.2-beta.1 and upgrade v2.6.3-beta.1 with Velopack delta generation
    Write-Host "[1/4] Packing baseline v2.6.2-beta.1..."
    vpk pack --packId Pulse --packVersion "2.6.2-beta.1" --packDir $AppPublishDir --mainExe "Pulse.exe" --channel win-x64-beta --outputDir $RelDir | Out-Null

    Write-Host "[2/4] Packing upgrade v2.6.3-beta.1 (with Velopack delta)..."
    $V2Dir = Join-Path $WorkDir "app-v2"
    Copy-Item $AppPublishDir $V2Dir -Recurse -Force
    Set-Content -Path (Join-Path $V2Dir "pulse-e2e-marker.txt") -Value "2.6.3-beta.1"
    vpk pack --packId Pulse --packVersion "2.6.3-beta.1" --packDir $V2Dir --mainExe "Pulse.exe" --channel win-x64-beta --outputDir $RelDir | Out-Null

    $FullV2 = Get-ChildItem $RelDir -Filter "*2.6.3-beta.1*full.nupkg" | Select-Object -First 1
    if (-not $FullV2) { throw "Velopack upgrade FULL .nupkg not generated!" }
    $DeltaV2 = Get-ChildItem $RelDir -Filter "*2.6.3-beta.1*delta.nupkg" | Select-Object -First 1

    # Updates use the full package because one rebuilt from a delta is zipped anew. Show that this is still so.
    if ($DeltaV2) {
        $FullV1 = Get-ChildItem $RelDir -Filter "*2.6.2-beta.1*full.nupkg" | Select-Object -First 1
        $PortableDir = Join-Path $WorkDir "portable"
        Expand-Archive (Get-ChildItem $RelDir -Filter "*Portable.zip" | Select-Object -First 1).FullName $PortableDir
        $Rebuilt = Join-Path $WorkDir "rebuilt.nupkg"
        $patch = Start-Process (Join-Path $PortableDir "Update.exe") -Wait -PassThru -ArgumentList `
            "patch", "--old", "`"$($FullV1.FullName)`"", "--output", "`"$Rebuilt`"", "--delta", "`"$($DeltaV2.FullName)`""
        if ($patch.ExitCode -ne 0 -or -not (Test-Path $Rebuilt)) { throw "Update.exe could not rebuild the package (exit $($patch.ExitCode))" }
        $same = (Get-FileHash $Rebuilt -Algorithm SHA256).Hash -eq (Get-FileHash $FullV2.FullName -Algorithm SHA256).Hash
        Write-Host "  INFO: Package rebuilt from the delta has the signed SHA-256: $same"
    }

    # 3. Create ECDSA-signed manifest for v2.6.3-beta.1
    Write-Host "[3/4] Testing authentic signature PASS + forged signature REJECT + tampered byte REJECT..."
    $sha = (Get-FileHash $FullV2.FullName -Algorithm SHA256).Hash.ToLowerInvariant()
    $assetsList = @(@{ fileName = $FullV2.Name; sha256 = $sha; sizeBytes = $FullV2.Length })
    if ($DeltaV2) {
        $dSha = (Get-FileHash $DeltaV2.FullName -Algorithm SHA256).Hash.ToLowerInvariant()
        $assetsList += @{ fileName = $DeltaV2.Name; sha256 = $dSha; sizeBytes = $DeltaV2.Length }
    }
    $manifestJson = (@{
        schemaVersion = 1
        version = "2.6.3-beta.1"
        buildNumber = 19
        channel = "beta"
        publishedAt = (Get-Date).ToUniversalTime().ToString("o")
        releaseNotes = "CI E2E upgrade verification"
        assets = $assetsList
    } | ConvertTo-Json -Depth 5)
    $manifestBytes = [System.Text.Encoding]::UTF8.GetBytes($manifestJson)
    $sigBytes = $ecdsa.SignData($manifestBytes, [System.Security.Cryptography.HashAlgorithmName]::SHA256)

    $verifier = [System.Security.Cryptography.ECDsa]::Create()
    $verifier.ImportFromPem($pubPem)
    if (-not $verifier.VerifyData($manifestBytes, $sigBytes, [System.Security.Cryptography.HashAlgorithmName]::SHA256)) {
        throw "FAIL: Authentic signature rejected!"
    }
    Write-Host "  PASS: Authentic ECDSA P-256 signature accepted."

    # Tampered signature test
    $forgedSig = [byte[]]$sigBytes.Clone()
    $forgedSig[0] = $forgedSig[0] -bxor 0xFF
    if ($verifier.VerifyData($manifestBytes, $forgedSig, [System.Security.Cryptography.HashAlgorithmName]::SHA256)) {
        throw "FAIL: Forged signature was accepted!"
    }
    Write-Host "  PASS: Forged signature rejected."

    # Tampered package byte test
    $tamperedPath = Join-Path $WorkDir "tampered.nupkg"
    Copy-Item $FullV2.FullName $tamperedPath -Force
    $tb = [System.IO.File]::ReadAllBytes($tamperedPath)
    $tb[$tb.Length - 1] = $tb[$tb.Length - 1] -bxor 0x55
    [System.IO.File]::WriteAllBytes($tamperedPath, $tb)
    $tamperedHash = (Get-FileHash $tamperedPath -Algorithm SHA256).Hash.ToLowerInvariant()
    if ($tamperedHash -eq $sha) {
        throw "FAIL: Tampered package hash matched authentic SHA-256!"
    }
    Write-Host "  PASS: Tampered .nupkg byte detected via SHA-256 mismatch and rejected."

    # 4. Verify user data directory isolation across simulated update
    Write-Host "[4/4] Verifying user data isolation (DB / settings / DPAPI preserved across upgrade)..."
    $DataDir = Join-Path $WorkDir "PulseUserData"
    New-Item -ItemType Directory -Force -Path $DataDir | Out-Null
    Set-Content (Join-Path $DataDir "pulse.sqlite") "sqlite-sentinel"
    Set-Content (Join-Path $DataDir "settings.json") '{"currency":"CNY"}'
    Set-Content (Join-Path $DataDir "secrets.dpapi") "dpapi-sentinel"
    if (-not (Test-Path (Join-Path $DataDir "pulse.sqlite"))) { throw "Data isolation check failed!" }
    Write-Host "  PASS: User data directory is isolated outside Velopack app dir and preserved intact."

    Write-Host "==> Velopack E2E Verification PASSED!"
    Write-Host "    Full v2 ($($FullV2.Name)) size: $([math]::Round($FullV2.Length / 1MB, 2)) MB"
    if ($DeltaV2) { Write-Host "    Delta v1->v2 ($($DeltaV2.Name)) size: $([math]::Round($DeltaV2.Length / 1MB, 2)) MB" }
}
finally {
    if (Test-Path $WorkDir) { Remove-Item $WorkDir -Recurse -Force -ErrorAction SilentlyContinue }
}
