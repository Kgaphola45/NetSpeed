<#
.SYNOPSIS
    Sign-Artifacts.ps1 - Production Authenticode SHA-256 + RFC 3161 signing script
.DESCRIPTION
    Signs executable components (.exe, .dll, .ps1, .msix) using Microsoft SignTool
    with SHA-256 file digest and RFC 3161 trusted timestamping.
    Never hardcodes private keys, passwords, or signing credentials.

    Supported signing methods:
      1. Hardware Token / Windows Certificate Store: -CertThumbprint <SHA1_THUMBPRINT> (or $env:NETSPEED_SIGN_THUMBPRINT)
      2. Cloud Signing / Artifact Signing dlib     : -DlibPath <path> -MetadataFile <metadata.json>
      3. PFX Certificate File                      : -PfxPath <path> (password read from $env:NETSPEED_PFX_PASSWORD)
#>

[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string[]]$FilePaths,

    [string]$CertThumbprint = $env:NETSPEED_SIGN_THUMBPRINT,
    [string]$PfxPath        = $env:NETSPEED_PFX_PATH,
    [string]$DlibPath       = $env:NETSPEED_SIGN_DLIB,
    [string]$MetadataFile   = $env:NETSPEED_SIGN_METADATA,
    [string]$TimestampUrl   = 'http://timestamp.digicert.com',
    [string]$Description    = 'NetSpeedTaskbar',
    [string]$DescriptionUrl = 'https://github.com/Kgaphola45/NetSpeed',
    [string]$SignToolPath   = ''
)

$ErrorActionPreference = 'Stop'

function Resolve-SignTool {
    if ($SignToolPath -and (Test-Path $SignToolPath)) { return $SignToolPath }
    $cmd = Get-Command signtool.exe -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    $sdk = Get-ChildItem -Path "${env:ProgramFiles(x86)}\Windows Kits\10\bin" -Filter 'signtool.exe' -Recurse -ErrorAction SilentlyContinue |
        Where-Object { $_.FullName -match '\\x64\\signtool\.exe$' } |
        Sort-Object FullName -Descending | Select-Object -First 1
    if ($sdk) { return $sdk.FullName }
    throw "signtool.exe not found. Install the Windows 10/11 SDK (Signing Tools for Desktop Apps) or pass -SignToolPath."
}

$signtool = Resolve-SignTool
Write-Host "Using SignTool: $signtool" -ForegroundColor Cyan

# Validate signing mode (no hardcoded credentials)
$mode = ''
if ($DlibPath -and $MetadataFile) {
    if (-not (Test-Path $DlibPath))     { throw "Signing dlib not found: $DlibPath" }
    if (-not (Test-Path $MetadataFile)) { throw "Signing metadata file not found: $MetadataFile" }
    $mode = 'Dlib'
} elseif ($CertThumbprint) {
    $mode = 'Thumbprint'
} elseif ($PfxPath) {
    if (-not (Test-Path $PfxPath)) { throw "PFX file not found: $PfxPath" }
    if ([string]::IsNullOrEmpty($env:NETSPEED_PFX_PASSWORD)) {
        throw "PFX password must be provided via environment variable NETSPEED_PFX_PASSWORD (never hardcoded)."
    }
    $mode = 'Pfx'
} else {
    throw "No signing credential specified. Provide -CertThumbprint (hardware token/store), -DlibPath + -MetadataFile (cloud HSM/Artifact Signing), or -PfxPath + `$env:NETSPEED_PFX_PASSWORD."
}

$timestampServers = @($TimestampUrl, 'http://timestamp.sectigo.com', 'http://timestamp.globalsign.com/tsa/r6advanced1') | Select-Object -Unique

foreach ($file in $FilePaths) {
    if (-not (Test-Path $file)) {
        throw "Artifact to sign not found: $file"
    }
    $fullPath = (Resolve-Path $file).Path
    $signed = $false

    foreach ($tsa in $timestampServers) {
        $argsList = @('sign', '/v', '/fd', 'SHA256', '/td', 'SHA256', '/tr', $tsa, '/d', $Description, '/du', $DescriptionUrl)
        switch ($mode) {
            'Dlib'       { $argsList += @('/dlib', $DlibPath, '/dmdf', $MetadataFile) }
            'Thumbprint' { $argsList += @('/sha1', $CertThumbprint.Trim()) }
            'Pfx'        { $argsList += @('/f', $PfxPath, '/p', $env:NETSPEED_PFX_PASSWORD) }
        }
        $argsList += $fullPath

        Write-Host "Signing $(Split-Path -Leaf $fullPath) (TSA: $tsa)..." -ForegroundColor Yellow
        & $signtool @argsList
        if ($LASTEXITCODE -eq 0) {
            $signed = $true
            break
        }
        Write-Warning "Signing attempt failed with TSA $tsa (exit code $LASTEXITCODE). Retrying fallback TSA..."
    }

    if (-not $signed) {
        throw "FAILED to sign artifact: $fullPath"
    }

    # Immediate post-sign verification
    $sig = Get-AuthenticodeSignature -FilePath $fullPath
    if ($sig.Status -ne 'Valid') {
        throw "Post-sign verification FAILED for $fullPath (Status: $($sig.Status) - $($sig.StatusMessage))"
    }
    if ($sig.SignerCertificate.Subject -eq $sig.SignerCertificate.Issuer) {
        throw "REJECTED self-signed certificate on production artifact: $fullPath. Use a certificate from a Microsoft Trusted Root CA."
    }
    if ($null -eq $sig.TimeStamperCertificate) {
        throw "Missing RFC 3161 trusted timestamp on artifact: $fullPath"
    }
    Write-Host "  [OK] Signed & Verified: $(Split-Path -Leaf $fullPath) | Signer: $($sig.SignerCertificate.Subject)" -ForegroundColor Green
}
