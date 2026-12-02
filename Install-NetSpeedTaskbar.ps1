<#
.SYNOPSIS
    Install-NetSpeedTaskbar.ps1 - Smart App Control-compatible per-user installer for NetSpeedTaskbar
.DESCRIPTION
    Installs or upgrades NetSpeedTaskbar into %LOCALAPPDATA%\Programs\NetSpeedTaskbar
    without requiring administrator privileges (no UAC prompt).
    - Preserves %APPDATA%\NetSpeedTaskbar user config and usage history on upgrades
    - Copies only static, pre-signed release files (no dynamic script generation, no Mark-of-the-Web stripping)
    - Reads version & verified publisher metadata from version.json / Authenticode signature
    - Creates Start Menu shortcut and registers in Windows 11 Installed Apps
#>

[CmdletBinding()]
param(
    [switch]$NoLaunch,
    [switch]$Quiet,
    [string]$Publisher = ''
)

$ErrorActionPreference = 'Stop'

$srcDir = $PSScriptRoot
if (-not $srcDir) {
    $srcDir = Split-Path -Parent ([System.Diagnostics.Process]::GetCurrentProcess().MainModule.FileName)
}
if (-not $srcDir) { $srcDir = (Get-Location).Path }

# Load product metadata from version.json (single source of truth)
$meta = @{
    ProductName        = 'NetSpeedTaskbar'
    DisplayName        = 'NetSpeedTaskbar (Windows 11 Edition)'
    ProductDescription = 'Lightweight Native Windows 11 Network Speed and Diagnostics Monitor'
    Version            = '2.0.0'
    RepositoryUrl      = 'https://github.com/Kgaphola45/NetSpeed'
}
$verFile = Join-Path $srcDir 'version.json'
if (Test-Path $verFile) {
    try {
        $vJson = Get-Content $verFile -Raw | ConvertFrom-Json
        if ($vJson.ProductName)        { $meta.ProductName        = [string]$vJson.ProductName }
        if ($vJson.DisplayName)        { $meta.DisplayName        = [string]$vJson.DisplayName }
        if ($vJson.ProductDescription) { $meta.ProductDescription = [string]$vJson.ProductDescription }
        if ($vJson.Version)            { $meta.Version            = [string]$vJson.Version }
        if ($vJson.RepositoryUrl)      { $meta.RepositoryUrl      = [string]$vJson.RepositoryUrl }
    } catch { }
}

# Resolve verified publisher identity from the signed NetSpeedTaskbar.exe certificate or PE CompanyName
$srcExe = Join-Path $srcDir 'NetSpeedTaskbar.exe'
if ([string]::IsNullOrWhiteSpace($Publisher) -and (Test-Path $srcExe)) {
    try {
        $sig = Get-AuthenticodeSignature -FilePath $srcExe -ErrorAction SilentlyContinue
        if ($sig -and $sig.SignerCertificate -and $sig.SignerCertificate.Subject) {
            if ($sig.SignerCertificate.Subject -match 'CN=([^,]+)') {
                $Publisher = $Matches[1].Trim('"')
            }
        }
    } catch { }
    if ([string]::IsNullOrWhiteSpace($Publisher)) {
        try {
            $vi = [System.Diagnostics.FileVersionInfo]::GetVersionInfo($srcExe)
            if (-not [string]::IsNullOrWhiteSpace($vi.CompanyName)) {
                $Publisher = $vi.CompanyName.Trim()
            }
        } catch { }
    }
}

$installDir = Join-Path $env:LOCALAPPDATA 'Programs\NetSpeedTaskbar'
$isUpgrade  = Test-Path (Join-Path $installDir 'NetSpeedTaskbar.exe')

if (-not $Quiet) {
    Write-Host "=========================================" -ForegroundColor Cyan
    Write-Host "  NetSpeedTaskbar v$($meta.Version) $(if ($isUpgrade) { 'Upgrade' } else { 'Installation' })" -ForegroundColor White
    Write-Host "=========================================" -ForegroundColor Cyan
    Write-Host ""
    Write-Host "[1/5] Target directory : $installDir" -ForegroundColor Yellow
    if ($isUpgrade) {
        Write-Host "      Upgrade detected : User settings & usage history in %APPDATA%\NetSpeedTaskbar will be preserved." -ForegroundColor Green
    }
}

# 1. Stop active instances gracefully
if (-not $Quiet) { Write-Host "[2/5] Closing active NetSpeedTaskbar processes..." -ForegroundColor Yellow }
$processes = Get-CimInstance Win32_Process | Where-Object {
    ($_.Name -eq 'NetSpeedTaskbar.exe') -or
    ($_.CommandLine -and $_.CommandLine -match 'NetSpeedTaskbar\.ps1' -and $_.ProcessId -ne $PID)
}
foreach ($p in $processes) {
    Stop-Process -Id $p.ProcessId -Force -ErrorAction SilentlyContinue
}
Get-Process -Name 'NetSpeedTaskbar' -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
$waitTries = 0
while ((Get-Process -Name 'NetSpeedTaskbar' -ErrorAction SilentlyContinue) -and $waitTries -lt 15) {
    Start-Sleep -Milliseconds 250
    $waitTries++
}
Start-Sleep -Milliseconds 300

# 2. Copy only static, pre-signed distributable files (no dynamic script generation, no Unblock-File)
if (-not $Quiet) { Write-Host "[3/5] Copying application files..." -ForegroundColor Yellow }
if (-not (Test-Path $installDir)) {
    New-Item -ItemType Directory -Path $installDir -Force | Out-Null
}

$filesToCopy = @(
    'NetSpeedTaskbar.exe',
    'Uninstall-NetSpeedTaskbar.exe',
    'Uninstall-NetSpeedTaskbar.ps1',
    'Reset-NetSpeedTaskbar.exe',
    'Reset-NetSpeedTaskbar.ps1',
    'NetSpeedIcon.ico',
    'version.json',
    'README.md',
    'FEATURES.txt'
)

foreach ($f in $filesToCopy) {
    $srcFile = Join-Path $srcDir $f
    if (Test-Path $srcFile) {
        Copy-Item -Path $srcFile -Destination $installDir -Force
    }
}

# 3. Create Start Menu Shortcut
if (-not $Quiet) { Write-Host "[4/5] Creating Start Menu shortcut..." -ForegroundColor Yellow }
$startMenuDir = Join-Path $env:APPDATA 'Microsoft\Windows\Start Menu\Programs'
$lnkPath      = Join-Path $startMenuDir 'NetSpeedTaskbar.lnk'
$targetExe    = Join-Path $installDir 'NetSpeedTaskbar.exe'
$iconPath     = Join-Path $installDir 'NetSpeedIcon.ico'

$wshShell = New-Object -ComObject WScript.Shell
$shortcut = $wshShell.CreateShortcut($lnkPath)
$shortcut.TargetPath       = $targetExe
$shortcut.WorkingDirectory = $installDir
$shortcut.IconLocation     = "$iconPath,0"
$shortcut.Description      = $meta.ProductDescription
$shortcut.Save()

# 4. Register in Windows 11 "Installed Apps" (HKCU - zero UAC elevation required)
if (-not $Quiet) { Write-Host "[5/5] Registering in Windows 'Installed Apps'..." -ForegroundColor Yellow }
$uninstallRegPath = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\NetSpeedTaskbar'
if (-not (Test-Path $uninstallRegPath)) {
    New-Item -ItemType Directory -Path $uninstallRegPath -Force | Out-Null
}

$totalSizeKB = 0
try {
    $sizeBytes = (Get-ChildItem -Path $installDir -Recurse -File | Measure-Object -Property Length -Sum).Sum
    $totalSizeKB = [int][Math]::Ceiling($sizeBytes / 1024)
} catch { $totalSizeKB = 2048 }

$uninstExe = Join-Path $installDir 'Uninstall-NetSpeedTaskbar.exe'
$uninstPs1 = Join-Path $installDir 'Uninstall-NetSpeedTaskbar.ps1'
if (Test-Path $uninstExe) {
    $uninstallCmd      = "`"$uninstExe`""
    $quietUninstallCmd = "`"$uninstExe`" -Quiet"
} else {
    $uninstallCmd      = "powershell.exe -NoProfile -WindowStyle Hidden -File `"$uninstPs1`""
    $quietUninstallCmd = "powershell.exe -NoProfile -WindowStyle Hidden -File `"$uninstPs1`" -Quiet"
}

Set-ItemProperty -Path $uninstallRegPath -Name 'DisplayName'          -Value $meta.DisplayName -Force
Set-ItemProperty -Path $uninstallRegPath -Name 'DisplayVersion'       -Value $meta.Version -Force
if (-not [string]::IsNullOrWhiteSpace($Publisher)) {
    Set-ItemProperty -Path $uninstallRegPath -Name 'Publisher'        -Value $Publisher -Force
}
Set-ItemProperty -Path $uninstallRegPath -Name 'DisplayIcon'          -Value "$iconPath,0" -Force
Set-ItemProperty -Path $uninstallRegPath -Name 'InstallLocation'      -Value $installDir -Force
Set-ItemProperty -Path $uninstallRegPath -Name 'UninstallString'      -Value $uninstallCmd -Force
Set-ItemProperty -Path $uninstallRegPath -Name 'QuietUninstallString' -Value $quietUninstallCmd -Force
Set-ItemProperty -Path $uninstallRegPath -Name 'InstallDate'          -Value (Get-Date).ToString('yyyyMMdd') -Force
Set-ItemProperty -Path $uninstallRegPath -Name 'EstimatedSize'        -Value $totalSizeKB -Type DWord -Force
Set-ItemProperty -Path $uninstallRegPath -Name 'URLInfoAbout'         -Value $meta.RepositoryUrl -Force
Set-ItemProperty -Path $uninstallRegPath -Name 'NoModify'             -Value 1 -Type DWord -Force
Set-ItemProperty -Path $uninstallRegPath -Name 'NoRepair'             -Value 1 -Type DWord -Force

if (-not $Quiet) {
    Write-Host ""
    Write-Host "=========================================" -ForegroundColor Cyan
    Write-Host "  $(if ($isUpgrade) { 'Upgrade Complete!' } else { 'Installation Complete!' })" -ForegroundColor Green
    Write-Host "=========================================" -ForegroundColor Cyan
    Write-Host " Installed to : $installDir" -ForegroundColor White
    Write-Host " Start Menu   : NetSpeedTaskbar" -ForegroundColor White
    Write-Host " Settings     : Listed in 'Installed apps'" -ForegroundColor White
    Write-Host ""
}

if (-not $NoLaunch -and (Test-Path $targetExe)) {
    if (-not $Quiet) { Write-Host "Launching NetSpeedTaskbar..." -ForegroundColor Green }
    try {
        Start-Process -FilePath $targetExe -WorkingDirectory $installDir -ErrorAction Stop
    } catch {
        if (-not $Quiet) {
            Write-Host ""
            Write-Host "Could not launch $targetExe" -ForegroundColor Red
            Write-Host "Reason: $($_.Exception.Message)" -ForegroundColor Yellow
            if ($_.Exception.Message -match 'Application Control') {
                Write-Host "Windows Smart App Control / Application Control is blocking this unsigned local build." -ForegroundColor Yellow
                Write-Host "To run compiled .exe builds under Application Control, sign the release with a trusted Authenticode certificate (see RELEASE_SECURITY_GUIDE.md)." -ForegroundColor Gray
            }
        }
        exit 1
    }
}
