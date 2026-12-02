<#
.SYNOPSIS
    Uninstall-NetSpeedTaskbar.ps1 - Static, pre-signable uninstaller for NetSpeedTaskbar
.DESCRIPTION
    Cleanly uninstalls NetSpeedTaskbar from %LOCALAPPDATA%\Programs\NetSpeedTaskbar
    without requiring administrator privileges or dynamically generated scripts.
    - Terminates active NetSpeedTaskbar processes
    - Removes Start Menu shortcut
    - Removes HKCU Startup Run key
    - Removes HKCU Uninstall ("Installed Apps") registration
    - Optionally removes %APPDATA%\NetSpeedTaskbar user data (preserved in -Quiet mode unless -RemoveUserData is specified)
    - Schedules clean removal of the installation directory
#>

[CmdletBinding()]
param(
    [switch]$Quiet,
    [switch]$RemoveUserData
)

Add-Type -AssemblyName PresentationFramework -ErrorAction SilentlyContinue

$installDir = $PSScriptRoot
if (-not $installDir) {
    $installDir = Split-Path -Parent ([System.Diagnostics.Process]::GetCurrentProcess().MainModule.FileName)
}
if (-not $installDir -or -not (Test-Path $installDir)) {
    $installDir = Join-Path $env:LOCALAPPDATA 'Programs\NetSpeedTaskbar'
}

if (-not $Quiet) {
    $ans = [System.Windows.MessageBox]::Show(
        "Are you sure you want to completely uninstall NetSpeedTaskbar?",
        "Uninstall NetSpeedTaskbar",
        [System.Windows.MessageBoxButton]::YesNo,
        [System.Windows.MessageBoxImage]::Question
    )
    if ($ans -ne [System.Windows.MessageBoxResult]::Yes) { exit 0 }
}

# 1. Stop running NetSpeedTaskbar processes cleanly
try {
    $procs = Get-CimInstance Win32_Process | Where-Object {
        ($_.Name -eq 'NetSpeedTaskbar.exe') -or
        ($_.CommandLine -and $_.CommandLine -match 'NetSpeedTaskbar\.ps1' -and $_.ProcessId -ne $PID)
    }
    foreach ($p in $procs) {
        Stop-Process -Id $p.ProcessId -Force -ErrorAction SilentlyContinue
    }
    Start-Sleep -Milliseconds 350
} catch { }

# 2. Remove Start Menu Shortcut
$startMenuDir = Join-Path $env:APPDATA 'Microsoft\Windows\Start Menu\Programs'
$lnkPath = Join-Path $startMenuDir 'NetSpeedTaskbar.lnk'
if (Test-Path $lnkPath) {
    Remove-Item $lnkPath -Force -ErrorAction SilentlyContinue
}

# 3. Remove HKCU Startup Run Key
$runKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'
Remove-ItemProperty -Path $runKey -Name 'NetSpeedTaskbar' -ErrorAction SilentlyContinue

# 4. Remove HKCU Uninstall ("Installed Apps") Registry Key
$uninstallKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\NetSpeedTaskbar'
if (Test-Path $uninstallKey) {
    Remove-Item $uninstallKey -Recurse -Force -ErrorAction SilentlyContinue
}

# 5. Optionally remove user preferences & usage history in %APPDATA%\NetSpeedTaskbar
$shouldDeleteData = $RemoveUserData.IsPresent
if (-not $Quiet -and -not $shouldDeleteData) {
    $ansData = [System.Windows.MessageBox]::Show(
        "Do you also want to delete your saved preferences, data caps, and usage history?`n(Click 'No' to keep your data if you plan to reinstall later.)",
        "NetSpeedTaskbar User Data",
        [System.Windows.MessageBoxButton]::YesNo,
        [System.Windows.MessageBoxImage]::Question
    )
    if ($ansData -eq [System.Windows.MessageBoxResult]::Yes) {
        $shouldDeleteData = $true
    }
}
if ($shouldDeleteData) {
    $cfgDir = Join-Path $env:APPDATA 'NetSpeedTaskbar'
    if (Test-Path $cfgDir) {
        Remove-Item $cfgDir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# 6. Remove installation directory (safety check: only remove if inside %LOCALAPPDATA%\Programs\NetSpeedTaskbar)
$expectedInstallDir = Join-Path $env:LOCALAPPDATA 'Programs\NetSpeedTaskbar'
if ($installDir.TrimEnd('\') -ieq $expectedInstallDir.TrimEnd('\') -and (Test-Path $installDir)) {
    # Delete non-locked files immediately, then remove remaining folder cleanly after process exits
    Get-ChildItem -Path $installDir -File -ErrorAction SilentlyContinue | ForEach-Object {
        Remove-Item $_.FullName -Force -ErrorAction SilentlyContinue
    }
    Start-Process cmd.exe -ArgumentList "/c ping 127.0.0.1 -n 2 >nul & rmdir /s /q `"$installDir`"" -WindowStyle Hidden
}

if (-not $Quiet) {
    [System.Windows.MessageBox]::Show(
        "NetSpeedTaskbar was successfully uninstalled.",
        "Uninstall Complete",
        [System.Windows.MessageBoxButton]::OK,
        [System.Windows.MessageBoxImage]::Information
    ) | Out-Null
}
