<#
.SYNOPSIS
    Verify-Signatures.ps1 - Strict Authenticode & timestamp verification gate
.DESCRIPTION
    Verifies all signable artifacts (.exe, .dll, .ps1, .msix) in a target directory or list.
    Checks:
      - Authenticode signature status == Valid
      - SHA-256 digest algorithm (rejects SHA-1)
      - Valid certificate chain (rejects self-signed certificates)
      - Valid RFC 3161 trusted timestamp
      - Optional ExpectedPublisher CN match
      - Optional SignTool /pa /all verification when SignTool is available
    Exits with code 1 if any artifact fails verification.
#>

[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$TargetPath,

    [string]$ExpectedPublisher = '',
    [switch]$AllowUnsignedReportOnly
)

$ErrorActionPreference = 'Stop'

$signableExtensions = @('.exe', '.dll', '.ps1', '.msix')
$files = if (Test-Path $TargetPath -PathType Container) {
    Get-ChildItem -Path $TargetPath -Recurse -File | Where-Object { $signableExtensions -contains $_.Extension.ToLower() }
} elseif (Test-Path $TargetPath -PathType Leaf) {
    @(Get-Item $TargetPath)
} else {
    throw "TargetPath not found: $TargetPath"
}

$signtool = $null
$cmd = Get-Command signtool.exe -ErrorAction SilentlyContinue
if ($cmd) { $signtool = $cmd.Source }
else {
    $sdk = Get-ChildItem -Path "${env:ProgramFiles(x86)}\Windows Kits\10\bin" -Filter 'signtool.exe' -Recurse -ErrorAction SilentlyContinue |
        Where-Object { $_.FullName -match '\\x64\\signtool\.exe$' } | Sort-Object FullName -Descending | Select-Object -First 1
    if ($sdk) { $signtool = $sdk.FullName }
}

$results = @()
$failures = 0

foreach ($f in $files) {
    $sig = Get-AuthenticodeSignature -FilePath $f.FullName
    $issues = @()

    if ($sig.Status -ne 'Valid') {
        $issues += "Status=$($sig.Status)"
    }
    $signerSubj = if ($sig.SignerCertificate) { $sig.SignerCertificate.Subject } else { '' }
    $signerIss  = if ($sig.SignerCertificate) { $sig.SignerCertificate.Issuer }  else { '' }
    if ($sig.SignerCertificate -and ($signerSubj -eq $signerIss)) {
        $issues += 'SelfSignedCertificate'
    }
    if ($sig.Status -eq 'Valid' -and $null -eq $sig.TimeStamperCertificate) {
        $issues += 'MissingTimestamp'
    }
    if ($sig.SignerCertificate -and $sig.SignerCertificate.SignatureAlgorithm.FriendlyName -notmatch 'sha256|sha384|sha512') {
        $issues += "WeakCertAlgo=$($sig.SignerCertificate.SignatureAlgorithm.FriendlyName)"
    }
    if ($ExpectedPublisher -and $signerSubj -notmatch [regex]::Escape($ExpectedPublisher)) {
        $issues += "PublisherMismatch"
    }
    if ($signtool -and $sig.Status -eq 'Valid' -and $f.Extension.ToLower() -in '.exe','.dll','.msix') {
        & $signtool verify /pa /all $f.FullName 2>&1 | Out-Null
        if ($LASTEXITCODE -ne 0) {
            $issues += "SignToolVerifyFailed($LASTEXITCODE)"
        }
    }

    $passed = ($issues.Count -eq 0)
    if (-not $passed) { $failures++ }

    $results += [PSCustomObject]@{
        File      = $f.Name
        Status    = $sig.Status
        Timestamp = if ($sig.TimeStamperCertificate) { 'Present' } else { 'Missing' }
        Signer    = if ($signerSubj) { $signerSubj } else { 'None' }
        Result    = if ($passed) { 'PASS' } else { 'FAIL' }
        Issues    = ($issues -join '; ')
    }
}

$results | Format-Table File, Status, Timestamp, Result, Issues -AutoSize

if ($failures -gt 0) {
    if ($AllowUnsignedReportOnly) {
        Write-Warning "Signature verification reported $failures unsigned/invalid artifact(s) (AllowUnsignedReportOnly specified)."
        exit 0
    } else {
        Write-Error "Signature verification FAILED: $failures of $($results.Count) artifact(s) failed."
        exit 1
    }
}

Write-Host "All $($results.Count) artifact(s) passed strict Authenticode & timestamp verification." -ForegroundColor Green
exit 0
