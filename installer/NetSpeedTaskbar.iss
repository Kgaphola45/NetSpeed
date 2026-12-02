; ==============================================================================
; NetSpeedTaskbar - Production Inno Setup 6 Installer Script
; Per-user install (%LOCALAPPDATA%\Programs\NetSpeedTaskbar), Zero UAC prompt,
; Upgrade-safe (preserves %APPDATA%\NetSpeedTaskbar), Smart App Control ready.
; ==============================================================================

#ifndef MyAppVersion
  #define MyAppVersion "2.0.0"
#endif
#ifndef MyAppPublisher
  #define MyAppPublisher "Verified Publisher"
#endif
#ifndef MyDistDir
  #define MyDistDir "..\dist\NetSpeedTaskbar-v2.0.0"
#endif
#ifndef MyOutputDir
  #define MyOutputDir "..\release\v2.0.0"
#endif

[Setup]
AppId={{8D6E3B7A-9F2C-4E1A-A52C-9C83B4E2011F}
AppName=NetSpeedTaskbar
AppVerName=NetSpeedTaskbar {#MyAppVersion}
AppVersion={#MyAppVersion}
AppPublisher={#MyAppPublisher}
AppPublisherURL=https://github.com/Kgaphola45/NetSpeed
AppSupportURL=https://github.com/Kgaphola45/NetSpeed
AppUpdatesURL=https://github.com/Kgaphola45/NetSpeed
DefaultDirName={localappdata}\Programs\NetSpeedTaskbar
DefaultGroupName=NetSpeedTaskbar
DisableProgramGroupPage=yes
PrivilegesRequired=lowest
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
OutputDir={#MyOutputDir}
OutputBaseFilename=NetSpeedTaskbar-Setup-v{#MyAppVersion}
SetupIconFile=..\NetSpeedIcon.ico
UninstallDisplayIcon={app}\NetSpeedTaskbar.exe
Compression=lzma2/ultra64
SolidCompression=yes
WizardStyle=modern
CloseApplications=yes
CloseApplicationsFilter=NetSpeedTaskbar.exe
RestartApplications=no
VersionInfoVersion={#MyAppVersion}.0
VersionInfoProductName=NetSpeedTaskbar
VersionInfoDescription=Lightweight Native Windows 11 Network Speed and Diagnostics Monitor
VersionInfoCompany={#MyAppPublisher}

[Languages]
Name: "english"; MessagesFile: "compiler:Default.isl"

[Tasks]
Name: "autostart"; Description: "Start NetSpeedTaskbar automatically with Windows"; GroupDescription: "Additional options:"

[Files]
Source: "{#MyDistDir}\NetSpeedTaskbar.exe"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#MyDistDir}\Reset-NetSpeedTaskbar.exe"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#MyDistDir}\NetSpeedIcon.ico"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#MyDistDir}\version.json"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#MyDistDir}\README.md"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#MyDistDir}\FEATURES.txt"; DestDir: "{app}"; Flags: ignoreversion

[Icons]
Name: "{autoprograms}\NetSpeedTaskbar"; Filename: "{app}\NetSpeedTaskbar.exe"; IconFilename: "{app}\NetSpeedIcon.ico"; Comment: "Lightweight Native Windows 11 Network Speed and Diagnostics Monitor"

[Registry]
Root: HKCU; Subkey: "Software\Microsoft\Windows\CurrentVersion\Run"; ValueType: string; ValueName: "NetSpeedTaskbar"; ValueData: """{app}\NetSpeedTaskbar.exe"""; Flags: uninsdeletevalue; Tasks: autostart

[Run]
Filename: "{app}\NetSpeedTaskbar.exe"; Description: "Launch NetSpeedTaskbar"; Flags: nowait postinstall skipifsilent
