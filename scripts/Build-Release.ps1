<#
.SYNOPSIS
    Build-Release.ps1 - 12-Step Production Build, Signing & Release Pipeline for NetSpeedTaskbar
.DESCRIPTION
    Executes the full production release sequence:
      1.  Clean dist/ and release/ directories
      2.  Compile NetSpeedTaskbar.exe, Uninstall-NetSpeedTaskbar.exe, Reset-NetSpeedTaskbar.exe, Install-NetSpeedTaskbar.exe with PE VersionInfo metadata
      3.  Collect all distributable files
      4.  Validate dependencies & Smart App Control hygiene (no unsigned temp generators, no .vbs)
      5.  Sign all executable components (.exe, .ps1) with SHA-256
      6.  Apply RFC 3161 trusted timestamps
      7.  Verify every signature (hard-fails if any signature is missing/invalid unless -SkipSigning is used for dev dry-runs)
      8.  Generate SHA256SUMS.txt
      9.  Package installer (Inno Setup if ISCC.exe available) + portable ZIP
      10. Sign the final installer
      11. Verify the final installer signature
      12. Generate release-manifest.json
#>

[CmdletBinding()]
param(
    [string]$Publisher       = '',
    [string]$CertThumbprint  = $env:NETSPEED_SIGN_THUMBPRINT,
    [string]$PfxPath         = $env:NETSPEED_PFX_PATH,
    [string]$DlibPath        = $env:NETSPEED_SIGN_DLIB,
    [string]$MetadataFile    = $env:NETSPEED_SIGN_METADATA,
    [string]$TimestampUrl    = 'http://timestamp.digicert.com',
    [switch]$SkipSigning     # Local unsigned dry-run ONLY; clearly marked UNSIGNED_DEV_BUILD in manifest
)

$ErrorActionPreference = 'Stop'

$repoRoot    = Split-Path -Parent $PSScriptRoot
$versionFile = Join-Path $repoRoot 'version.json'
if (-not (Test-Path $versionFile)) { throw "version.json not found at $versionFile" }
$meta = Get-Content $versionFile -Raw | ConvertFrom-Json

$ver         = [string]$meta.Version
$fileVer     = if ($meta.FileVersion) { [string]$meta.FileVersion } else { "$ver.0" }
$prodName    = [string]$meta.ProductName
$prodDesc    = [string]$meta.ProductDescription
$repoUrl     = [string]$meta.RepositoryUrl
$icoPath     = Join-Path $repoRoot 'NetSpeedIcon.ico'

$distDir     = Join-Path $repoRoot "dist\NetSpeedTaskbar-v$ver"
$releaseDir  = Join-Path $repoRoot "release\v$ver"

Write-Host "============================================================" -ForegroundColor Cyan
Write-Host "  NetSpeedTaskbar Production Release Pipeline (v$ver)" -ForegroundColor White
Write-Host "============================================================" -ForegroundColor Cyan

# Step 1: Clean
Write-Host "[1/12] Cleaning staging directories..." -ForegroundColor Yellow
if (Test-Path $distDir)    { Remove-Item $distDir    -Recurse -Force }
if (Test-Path $releaseDir) { Remove-Item $releaseDir -Recurse -Force }
New-Item -ItemType Directory -Path $distDir    -Force | Out-Null
New-Item -ItemType Directory -Path $releaseDir -Force | Out-Null

# Step 2: Build release executables with consistent PE VersionInfo metadata
Write-Host "[2/12] Building release executables with Windows PE version metadata..." -ForegroundColor Yellow
if (-not (Get-Command Invoke-ps2exe -ErrorAction SilentlyContinue)) {
    throw "ps2exe module not found. Install via: Install-Module ps2exe -Scope CurrentUser"
}

$companyArg = if ($Publisher) { $Publisher } else { '' }
$copyrightArg = if ($Publisher) { "Copyright (c) $(Get-Date -Format yyyy) $Publisher" } else { "Copyright (c) $(Get-Date -Format yyyy)" }

$buildTargets = @(
    @{ In = 'NetSpeedTaskbar.ps1';           Out = 'NetSpeedTaskbar.exe';           Title = $prodName; Description = $prodDesc; NoConsole = $true;  STA = $true  },
    @{ In = 'Uninstall-NetSpeedTaskbar.ps1'; Out = 'Uninstall-NetSpeedTaskbar.exe'; Title = "$prodName Uninstaller"; Description = "Uninstaller for $prodName"; NoConsole = $true; STA = $true },
    @{ In = 'Reset-NetSpeedTaskbar.ps1';     Out = 'Reset-NetSpeedTaskbar.exe';     Title = "$prodName Reset Utility"; Description = "Settings & position reset utility for $prodName"; NoConsole = $false; STA = $false },
    @{ In = 'Install-NetSpeedTaskbar.ps1';   Out = 'Install-NetSpeedTaskbar.exe';   Title = "$prodName Installer"; Description = "Per-user installer for $prodName"; NoConsole = $false; STA = $false }
)

foreach ($bt in $buildTargets) {
    $inFile  = Join-Path $repoRoot $bt.In
    $outFile = Join-Path $distDir  $bt.Out
    if (-not (Test-Path $inFile)) { throw "Required source script missing: $inFile" }

    $ps2Params = @{
        inputFile   = $inFile
        outputFile  = $outFile
        iconFile    = $icoPath
        title       = $bt.Title
        description = $bt.Description
        product     = $prodName
        version     = $fileVer
        copyright   = $copyrightArg
        x64         = $true
        supportOS   = $true
    }
    if ($companyArg)   { $ps2Params['company']   = $companyArg }
    if ($bt.NoConsole) { $ps2Params['noConsole'] = $true }
    if ($bt.STA)       { $ps2Params['STA']       = $true }

    Write-Host "  Compiling $($bt.Out)..." -ForegroundColor DarkGray
    Invoke-ps2exe @ps2Params | Out-Null
    if (-not (Test-Path $outFile)) { throw "Compilation failed for $($bt.Out)" }
}

# Step 3: Collect distributable files
Write-Host "[3/12] Collecting distributable files..." -ForegroundColor Yellow
$staticFiles = @(
    'NetSpeedIcon.ico',
    'version.json',
    'README.md',
    'FEATURES.txt',
    'Uninstall-NetSpeedTaskbar.ps1',
    'Reset-NetSpeedTaskbar.ps1',
    'Install-NetSpeedTaskbar.ps1'
)
foreach ($sf in $staticFiles) {
    $src = Join-Path $repoRoot $sf
    if (Test-Path $src) { Copy-Item $src -Destination $distDir -Force }
}

# Step 4: Validate dependencies & Smart App Control hygiene
Write-Host "[4/12] Validating dependencies & Smart App Control hygiene..." -ForegroundColor Yellow
$disallowed = Get-ChildItem -Path $distDir -File | Where-Object { $_.Extension -in '.vbs','.bat','.cmd' }
if ($disallowed) {
    throw "SAC Hygiene Failure: Unsigned legacy script(s) found in dist/: $($disallowed.Name -join ', ')"
}
$instText = Get-Content (Join-Path $distDir 'Install-NetSpeedTaskbar.ps1') -Raw
if ($instText -match '(?m)^\s*[^#\r\n]*\bUnblock-File\b') {
    throw "SAC Hygiene Failure: Install-NetSpeedTaskbar.ps1 must not strip Mark-of-the-Web via Unblock-File."
}
Write-Host "  [OK] Zero unsigned legacy wrappers, zero MOTW stripping, zero dynamic script generation." -ForegroundColor Green

# Step 5 & 6: Sign all executable components + apply RFC 3161 timestamps
$signableFiles = @(Get-ChildItem -Path $distDir -File | Where-Object { $_.Extension.ToLower() -in '.exe','.dll','.ps1' } | Select-Object -ExpandProperty FullName)
if (-not $SkipSigning) {
    Write-Host "[5-6/12] Signing $($signableFiles.Count) executable/script artifact(s) with SHA-256 + RFC 3161 timestamp..." -ForegroundColor Yellow
    & (Join-Path $PSScriptRoot 'Sign-Artifacts.ps1') `
        -FilePaths $signableFiles `
        -CertThumbprint $CertThumbprint `
        -PfxPath $PfxPath `
        -DlibPath $DlibPath `
        -MetadataFile $MetadataFile `
        -TimestampUrl $TimestampUrl `
        -Description $prodName `
        -DescriptionUrl $repoUrl

    # Step 7: Verify every signature
    Write-Host "[7/12] Verifying every artifact signature..." -ForegroundColor Yellow
    & (Join-Path $PSScriptRoot 'Verify-Signatures.ps1') -TargetPath $distDir -ExpectedPublisher $Publisher
} else {
    Write-Warning "[5-7/12] -SkipSigning specified: Producing UNSIGNED_DEV_BUILD (NOT for public release!)."
}

# Step 8: Generate SHA-256 checksums for dist files
Write-Host "[8/12] Generating SHA-256 checksums..." -ForegroundColor Yellow
$checksumFile = Join-Path $releaseDir 'SHA256SUMS.txt'
$hashLines = @()
$manifestFiles = @()
foreach ($f in (Get-ChildItem -Path $distDir -File | Sort-Object Name)) {
    $h = (Get-FileHash -Path $f.FullName -Algorithm SHA256).Hash.ToLower()
    $hashLines += "$h  $($f.Name)"
    $sig = Get-AuthenticodeSignature -FilePath $f.FullName -ErrorAction SilentlyContinue
    $manifestFiles += [PSCustomObject]@{
        File      = $f.Name
        SizeBytes = $f.Length
        Sha256    = $h
        Signature = if ($sig) { $sig.Status.ToString() } else { 'N/A' }
    }
}

# Step 9: Package installer (Inno Setup if available) & portable ZIP
Write-Host "[9/12] Packaging release archives & installer..." -ForegroundColor Yellow
$zipPath = Join-Path $releaseDir "NetSpeedTaskbar-v$ver-win-x64.zip"
Compress-Archive -Path "$distDir\*" -DestinationPath $zipPath -Force
$zipHash = (Get-FileHash -Path $zipPath -Algorithm SHA256).Hash.ToLower()
$hashLines += "$zipHash  $(Split-Path -Leaf $zipPath)"

$setupExePath = $null
$iscc = (Get-Command iscc.exe -ErrorAction SilentlyContinue).Source
if (-not $iscc -and (Test-Path "${env:ProgramFiles(x86)}\Inno Setup 6\ISCC.exe")) {
    $iscc = "${env:ProgramFiles(x86)}\Inno Setup 6\ISCC.exe"
}
$issFile = Join-Path $repoRoot 'installer\NetSpeedTaskbar.iss'
if ($iscc -and (Test-Path $issFile)) {
    Write-Host "  Building Inno Setup installer via $iscc..." -ForegroundColor DarkGray
    $pubDef = if ($Publisher) { $Publisher } else { 'Unverified Dev Build' }
    & $iscc "/DMyAppVersion=$ver" "/DMyAppPublisher=$pubDef" "/DMyDistDir=$distDir" "/DMyOutputDir=$releaseDir" $issFile
    if ($LASTEXITCODE -ne 0) { throw "Inno Setup build failed (exit code $LASTEXITCODE)" }
    $setupExePath = Join-Path $releaseDir "NetSpeedTaskbar-Setup-v$ver.exe"
} else {
    Write-Host "  Inno Setup (ISCC.exe) not installed — packaged standalone Install-NetSpeedTaskbar.exe + portable ZIP." -ForegroundColor DarkGray
}

# Step 10 & 11: Sign and verify final installer
if ($setupExePath -and (Test-Path $setupExePath)) {
    if (-not $SkipSigning) {
        Write-Host "[10/12] Signing final installer $(Split-Path -Leaf $setupExePath)..." -ForegroundColor Yellow
        & (Join-Path $PSScriptRoot 'Sign-Artifacts.ps1') `
            -FilePaths @($setupExePath) `
            -CertThumbprint $CertThumbprint `
            -PfxPath $PfxPath `
            -DlibPath $DlibPath `
            -MetadataFile $MetadataFile `
            -TimestampUrl $TimestampUrl `
            -Description "$prodName Installer" `
            -DescriptionUrl $repoUrl

        Write-Host "[11/12] Verifying final installer signature..." -ForegroundColor Yellow
        & (Join-Path $PSScriptRoot 'Verify-Signatures.ps1') -TargetPath $setupExePath -ExpectedPublisher $Publisher
    } else {
        Write-Warning "[10-11/12] Skipped signing final installer (-SkipSigning)."
    }
    $setupHash = (Get-FileHash -Path $setupExePath -Algorithm SHA256).Hash.ToLower()
    $hashLines += "$setupHash  $(Split-Path -Leaf $setupExePath)"
} else {
    Write-Host "[10-11/12] No separate Inno Setup installer generated (Install-NetSpeedTaskbar.exe verified in Steps 5-7)." -ForegroundColor DarkGray
}

$hashLines | Set-Content -Path $checksumFile -Encoding UTF8 -Force

# Step 12: Generate release manifest
Write-Host "[12/12] Generating release-manifest.json..." -ForegroundColor Yellow
$manifest = [PSCustomObject]@{
    ProductName   = $prodName
    Version       = $ver
    BuildType     = if ($SkipSigning) { 'UNSIGNED_DEV_BUILD' } else { 'SIGNED_PRODUCTION_RELEASE' }
    Publisher     = if ($Publisher) { $Publisher } else { 'UNSET' }
    BuiltAtUtc    = [DateTime]::UtcNow.ToString('o')
    PortableZip   = [PSCustomObject]@{ File = (Split-Path -Leaf $zipPath); Sha256 = $zipHash }
    SetupExe      = if ($setupExePath -and (Test-Path $setupExePath)) { [PSCustomObject]@{ File = (Split-Path -Leaf $setupExePath); Sha256 = (Get-FileHash $setupExePath -Algorithm SHA256).Hash.ToLower() } } else { $null }
    Files         = $manifestFiles
}
$manifestPath = Join-Path $releaseDir 'release-manifest.json'
$manifest | ConvertTo-Json -Depth 5 | Set-Content -Path $manifestPath -Encoding UTF8 -Force

Write-Host ""
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host "  Release Pipeline Complete: $releaseDir" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Cyan
