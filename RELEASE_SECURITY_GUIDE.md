# NetSpeedTaskbar — Microsoft Trust, Code Signing & Smart App Control Guide

This document provides the complete security audit, executable signing inventory, Authenticode release pipeline, Microsoft Defender false-positive submission process, distribution analysis (Direct Website vs. Microsoft Store MSIX), and pre-release verification checklist for **NetSpeedTaskbar v2.0.0**.

---

## 1. Application Security Audit Report

### A. Smart App Control (SAC) & Trust Findings

| Severity | Finding | Status | Details & Remediation |
|---|---|---|---|
| **Critical** | Dynamic uninstaller generation (`Uninstall-NetSpeedTaskbar.ps1` / `Uninstall.bat`) at install time | **Fixed** | Replaced with static, pre-signable [Uninstall-NetSpeedTaskbar.ps1](file:///c:/Users/Emmanuel_Kgaphola/Documents/Projects/NetSpeed/Uninstall-NetSpeedTaskbar.ps1) compiled to `Uninstall-NetSpeedTaskbar.exe` and signed before distribution. |
| **Critical** | Programmatic Mark-of-the-Web removal (`Unblock-File`) in installer | **Fixed** | Removed `Unblock-File` from [Install-NetSpeedTaskbar.ps1](file:///c:/Users/Emmanuel_Kgaphola/Documents/Projects/NetSpeed/Install-NetSpeedTaskbar.ps1). Properly signed binaries do not need MOTW stripping. |
| **High** | Runtime `Add-Type -TypeDefinition` C# compilation inside `NetSpeedTaskbar.ps1` | **Architectural Action Required for Full SAC Compliance** | At runtime, `Add-Type -TypeDefinition` invokes `csc.exe` to compile a temporary unsigned `.dll` in `%TEMP%` and loads it. Under **Windows 11 Smart App Control (Enforcement Mode)**, loading an unsigned temporary `.dll` can be blocked even when `NetSpeedTaskbar.exe` itself is signed. **Recommended production fix**: pre-compile the `Win32` C# class into a static `NetSpeedNative.dll` during `Build-Release.ps1`, Authenticode-sign `NetSpeedNative.dll`, and load it with `[System.Reflection.Assembly]::LoadFrom(...)` (or migrate the app to a native compiled C#/.NET 8 WPF executable). |
| **Medium** | Legacy unsigned `.vbs` and `.bat` wrappers (`Start-NetSpeedTaskbar.vbs`, `*.bat`) | **Fixed in Production Dist** | Excluded from `dist/` and enforced by `Build-Release.ps1` Step 4. Production distribution uses pre-compiled, signed `.exe` binaries (`NetSpeedTaskbar.exe`, `Install-NetSpeedTaskbar.exe`, `Uninstall-NetSpeedTaskbar.exe`, `Reset-NetSpeedTaskbar.exe`). |
| **Medium** | `ps2exe` heuristic AV false-positive exposure | **Mitigated / Documented** | `ps2exe`-wrapped PowerShell executables occasionally trigger heuristic antivirus detections. Full PE VersionInfo metadata (`version.json`), CA-backed Authenticode signing, and official Microsoft Security Intelligence submission mitigate this; a future pure C#/.NET 8 port eliminates it permanently. |
| **Low** | Missing PE VersionInfo metadata on compiled `.exe` files | **Fixed** | `Build-Release.ps1` embeds `ProductName`, `ProductDescription`, `InternalName`, `Version`, `CompanyName`, and `NetSpeedIcon.ico` into every compiled executable. |

### B. Behaviour & Privacy Review
- **Network Communication**:
  - Default ping target is the **local router/gateway** (0 MB external traffic).
  - 3-layer Internet Health Monitor probes `1.1.1.1`/`8.8.8.8` and `dns.msftncsi.com` (user-toggleable).
  - Public IP lookup (`api.ipify.org` / `icanhazip.com`) is **strictly on-demand** when clicked.
  - Zero telemetry, zero background downloads, zero auto-updaters.
- **Process & System Access**:
  - Zero process injection, zero memory patching, zero driver installation.
  - Read-only native Win32/IP Helper/WLAN/NTDLL queries (`GetExtendedTcpTable`, `GetExtendedUdpTable`, `NtQuerySystemInformation`, `wlanapi.dll`, `dnsapi.dll`, `SetWinEventHook(WINEVENT_OUTOFCONTEXT)`).
- **Registry & Persistence**:
  - Strictly per-user `HKCU` only — zero `HKLM` writes, zero UAC elevation required:
    - Opt-in Startup: `HKCU\Software\Microsoft\Windows\CurrentVersion\Run\NetSpeedTaskbar`
    - Installed Apps: `HKCU\Software\Microsoft\Windows\CurrentVersion\Uninstall\NetSpeedTaskbar`
  - User data stored exclusively in `%APPDATA%\NetSpeedTaskbar\` (`config.json`, `app_usage.json`) and preserved across upgrades.

---

## 2. Executable Signing Inventory

Every file in the production distribution (`dist/NetSpeedTaskbar-v2.0.0/` and `release/v2.0.0/`) classified by signing requirement:

| Artifact | Type | Must Sign? | Notes |
|---|---|---|---|
| `NetSpeedTaskbar.exe` | Main Application | **YES** | SHA-256 + RFC 3161 timestamp, full PE VersionInfo & icon |
| `Install-NetSpeedTaskbar.exe` | Per-User Installer | **YES** | Zero-UAC installer (`%LOCALAPPDATA%\Programs\NetSpeedTaskbar`) |
| `Uninstall-NetSpeedTaskbar.exe` | Uninstaller | **YES** | Static pre-compiled uninstaller (replaces dynamic script) |
| `Reset-NetSpeedTaskbar.exe` | Reset Utility | **YES** | Factory / position reset helper |
| `NetSpeedTaskbar-Setup-v2.0.0.exe` | Inno Setup Installer (optional) | **YES** | Signed after packaging when Inno Setup 6 (`ISCC.exe`) is installed |
| `Install-NetSpeedTaskbar.ps1` | PowerShell Installer | **YES** | Authenticode-signed script |
| `Uninstall-NetSpeedTaskbar.ps1` | PowerShell Uninstaller | **YES** | Authenticode-signed script |
| `Reset-NetSpeedTaskbar.ps1` | PowerShell Reset Script | **YES** | Authenticode-signed script |
| `NetSpeedNative.dll` *(future)* | Pre-compiled P/Invoke DLL | **YES** | Required if replacing runtime `Add-Type` for strict SAC Enforcement |
| `NetSpeedIcon.ico`, `version.json`, `README.md`, `FEATURES.txt` | Static Assets / Docs | No | Covered by `SHA256SUMS.txt` and `release-manifest.json` |
| `Start-NetSpeedTaskbar.vbs`, `*.bat` | Legacy Dev Wrappers | **Excluded** | Not shipped in production `dist/` (blocked by `Build-Release.ps1`) |

---

## 3. Production Signing & Release Pipeline

### Prerequisites
1. Install **Windows 10/11 SDK** (provides `signtool.exe`).
2. Obtain a **Microsoft Trusted Root CA** code-signing certificate (OV or EV on a FIPS 140-2 Level 2+ hardware token / USB smart card / Cloud HSM — per CA/B Forum requirements since June 2023).
3. *(Optional)* Install **Inno Setup 6** (`ISCC.exe`) to produce `NetSpeedTaskbar-Setup-v2.0.0.exe` from [installer/NetSpeedTaskbar.iss](file:///c:/Users/Emmanuel_Kgaphola/Documents/Projects/NetSpeed/installer/NetSpeedTaskbar.iss).

### Running a Signed Production Release
```powershell
# Option A: Hardware Token / Windows Certificate Store (Recommended for OV/EV USB tokens)
$env:NETSPEED_SIGN_THUMBPRINT = "<YOUR_CERT_SHA1_THUMBPRINT>"
.\scripts\Build-Release.ps1 -Publisher "<Your Verified Certificate Legal Name>"

# Option B: Cloud HSM / Managed Signing Service (dlib + metadata.json)
.\scripts\Build-Release.ps1 `
    -Publisher "<Your Verified Certificate Legal Name>" `
    -DlibPath "C:\Path\To\SigningDlib.dll" `
    -MetadataFile "C:\Path\To\metadata.json"

# Option C: Local Unsigned Dry-Run ONLY (clearly tagged UNSIGNED_DEV_BUILD)
.\scripts\Build-Release.ps1 -SkipSigning
```

- **Zero hardcoded credentials**: Passwords/thumbprints are read from environment variables or hardware tokens only.
- **Fail-closed verification**: `Verify-Signatures.ps1` rejects missing signatures, self-signed certs, SHA-1 digests, missing RFC 3161 timestamps, and publisher mismatches.
- **Immutability**: No binary is modified after signing; `SHA256SUMS.txt` and `release-manifest.json` are generated strictly after all signatures pass.

---

## 4. Reporting False Positives to Microsoft Defender

If a freshly signed build triggers a Microsoft Defender or SmartScreen warning while establishing publisher reputation:
1. Submit the **signed** binary or installer via the official **Microsoft Security Intelligence** portal:
   `https://www.microsoft.com/en-us/wdsi/filesubmission`
2. Select **Software developer** → sign in with your Microsoft account → upload the signed `.exe` / installer → select **"Incorrectly detected as malware/malicious"** (or SmartScreen false positive).
3. Include your verified publisher name, SHA-256 hash from `SHA256SUMS.txt`, and a clear description of NetSpeedTaskbar's network monitoring purpose.
4. Track the submission ID until Microsoft updates Defender Security Intelligence definitions.

---

## 5. Distribution Options & Microsoft Store (MSIX) Assessment

### Microsoft Artifact Signing (formerly Trusted Signing) Eligibility Check
- **Individual developers**: Public Trust is currently restricted to the **United States and Canada**.
- **Organizations**: Public Trust is restricted to **US, Canada, EU, UK, Australia, New Zealand, Japan, South Korea, Singapore, Switzerland, Norway, and Israel**.
- Publishers outside those regions (including South Africa) are **not currently eligible** for Public Trust Microsoft Artifact Signing and should use either a **CA-issued OV/EV certificate** (Direct Distribution) or **Microsoft Store MSIX signing**.

### Comparison: Direct Website vs. Microsoft Store (MSIX)

| Factor | Option A: Direct Website Distribution | Option B: Microsoft Store (MSIX) |
|---|---|---|
| **Signing Requirement** | Publisher-purchased CA code-signing certificate (OV or EV on hardware token / cloud HSM) + RFC 3161 timestamp | **Microsoft signs the MSIX package automatically** upon Store certification (no third-party cert required for Store users) |
| **Estimated Cost** | ~$100–$450/year (OV/EV cert + token/HSM fees) | One-time ~$19 USD (Individual) or ~$99 USD (Company) Partner Center registration (Microsoft has also rolled out $0 individual developer registration in eligible regions) |
| **SmartScreen & SAC** | New OV and even EV certificates **do not guarantee instant SmartScreen reputation**; reputation builds via consistent signed downloads & Defender submissions. SAC requires all loaded binaries (including any `Add-Type` DLLs) to be signed. | **Strongest out-of-the-box trust**: Microsoft-signed MSIX packages pass SmartScreen and Smart App Control cleanly immediately upon publication. |
| **Technical Compatibility with NetSpeedTaskbar** | **100% compatible today** (full Win32 taskbar hooking, `WS_EX_TOOLWINDOW`, `SetWinEventHook`, `NtQuerySystemInformation`, `iphlpapi.dll`, `wlanapi.dll`). | **Requires packaging adjustments**: MSIX runs inside an AppContainer/Win32 bridge (`runFullTrust` capability required for `SetWinEventHook`, `NtQuerySystemInformation`, and `Shell_TrayWnd` interaction; startup must use `windows.startupTask` manifest extension instead of `HKCU\Run`; runtime `Add-Type` temp DLLs must be replaced with a pre-compiled DLL or C#/.NET 8 port). |

### Recommendation
1. **Short-term (Immediate Public Release)**: Use **Direct Distribution** signed with a CA-issued OV/EV code-signing certificate (hardware token or cloud HSM) via `scripts/Build-Release.ps1`, and pre-compile the C# `Win32` block into a signed `NetSpeedNative.dll` so Windows 11 Smart App Control never encounters an unsigned `%TEMP%` DLL from `Add-Type`.
2. **Medium-term (Zero SmartScreen Friction & Widest Reach)**: Port `NetSpeedTaskbar.ps1` to a native **C# / .NET 8 WPF** project and publish as a **`runFullTrust` MSIX** to the **Microsoft Store** (gaining free Microsoft Store signing, automatic updates, and immediate Smart App Control & SmartScreen trust).

---

## 6. Production Verification Checklist

Before publishing any public release, verify every item below on a clean Windows 11 machine:

- [ ] **Authenticode Signature Validity**: `.\scripts\Verify-Signatures.ps1 -TargetPath .\dist\NetSpeedTaskbar-v2.0.0 -ExpectedPublisher "<Publisher>"` exits `0`.
- [ ] **Publisher Identity**: File Properties → Digital Signatures shows the exact verified legal publisher name (consistent across all binaries).
- [ ] **Certificate Chain**: Certificate chains cleanly to a root in Microsoft's Trusted Root Program (not self-signed).
- [ ] **RFC 3161 Timestamp**: Digital Signatures tab shows a valid SHA-256 countersignature timestamp.
- [ ] **SHA-256 Integrity**: Every file in `release/v2.0.0/` matches `SHA256SUMS.txt` and `release-manifest.json`.
- [ ] **Installer Signature**: `Install-NetSpeedTaskbar.exe` / `NetSpeedTaskbar-Setup-v2.0.0.exe` passes `signtool verify /pa /all`.
- [ ] **Uninstaller Signature**: `Uninstall-NetSpeedTaskbar.exe` passes `signtool verify /pa /all`.
- [ ] **Application Startup**: Launches cleanly with zero console flash and zero UAC prompt.
- [ ] **Windows Startup Integration**: Toggling `Start with Windows` creates/removes `HKCU\...\Run\NetSpeedTaskbar` pointing to `%LOCALAPPDATA%\Programs\NetSpeedTaskbar\NetSpeedTaskbar.exe`.
- [ ] **Upgrade Installation**: Installing over an existing version stops the running process, updates binaries, and preserves `%APPDATA%\NetSpeedTaskbar\config.json` & `app_usage.json`.
- [ ] **Clean Uninstallation**: Uninstalling from Windows 11 **Settings → Apps → Installed apps** cleanly removes the Start Menu shortcut, Startup key, Uninstall entry, and install folder.
- [ ] **Smart App Control Test**: Tested on a Windows 11 system with Smart App Control in **Evaluation** or **Enforcement** mode (note: eliminate runtime `Add-Type` temp DLLs before expecting full SAC Enforcement pass).
