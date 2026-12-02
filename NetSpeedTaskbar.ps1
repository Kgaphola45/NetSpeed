<#
.SYNOPSIS
    NetSpeedTaskbar - Windows 11 Native Network Speed Taskbar Widget
.DESCRIPTION
    A solid, modern network speed monitor tailored specifically for Windows 11.
    - True transparent background (floats seamlessly on the Windows 11 taskbar)
    - Windows 11 Fluent aesthetic (Segoe UI Variable typography, vector glyphs)
    - Stays firmly on taskbar (immune to Win+D show desktop, non-activating, auto-topmost)
    - Draggable, position persistence, Windows 11 dark context menu, auto-start option
#>

# Resolve reliable script paths
$script:ScriptPath = $PSCommandPath
if (-not $script:ScriptPath) { $script:ScriptPath = $MyInvocation.MyCommand.Path }
if (-not $script:ScriptPath) { $script:ScriptPath = Join-Path (Get-Location).Path 'NetSpeedTaskbar.ps1' }
$script:ScriptDir = Split-Path -Parent $script:ScriptPath

# Ensure Single-Threaded Apartment (STA) for WPF
if ([System.Threading.Thread]::CurrentThread.ApartmentState -ne 'STA') {
    Start-Process powershell.exe -WindowStyle Hidden -ArgumentList "-NoProfile -ExecutionPolicy Bypass -Sta -File `"$($script:ScriptPath)`""
    exit
}

# Capture CLI automation arguments (--toggle-widget, --toggle-mini-dashboard, --open-dashboard, --run-diagnostics, --flush-dns, --check-health, --snap)
$script:StartupCliCommand = ''
if ($args -and $args.Count -gt 0) {
    foreach ($a in $args) {
        $al = ([string]$a).Trim().ToLower()
        if ($al -in '--toggle-widget','--toggle-mini-dashboard','--open-dashboard','--dashboard','--run-diagnostics','--flush-dns','--check-health','--snap','--devices') {
            $script:StartupCliCommand = $al
            break
        }
    }
}

$script:IpcPipeName = "NetSpeedTaskbar_IPC_" + [System.Environment]::UserName

# Single-Instance Enforcement (Mutex per user session + Named Pipe CLI IPC forwarding)
$mutexName = "Local\NetSpeedTaskbar_" + [System.Environment]::UserName
$script:appMutex = New-Object System.Threading.Mutex($false, $mutexName)
if (-not $script:appMutex.WaitOne(0, $false)) {
    # Another instance is already running - forward CLI command via Named Pipe if provided
    if ($script:StartupCliCommand) {
        try {
            $client = New-Object System.IO.Pipes.NamedPipeClientStream('.', $script:IpcPipeName, [System.IO.Pipes.PipeDirection]::Out)
            $client.Connect(800)
            $sw = New-Object System.IO.StreamWriter($client)
            $sw.AutoFlush = $true
            $sw.WriteLine($script:StartupCliCommand)
            $sw.Dispose()
            $client.Dispose()
        } catch { }
    }
    exit 0
}

Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Windows.Forms, System.Drawing, Microsoft.VisualBasic

# ------------------------------------------------------------------------------
# 1. Native Win32 Interop (Safe for 32-bit & 64-bit PowerShell)
# ------------------------------------------------------------------------------
$win32Def = @"
using System;
using System.Runtime.InteropServices;

public static class Win32 {
    [DllImport("user32.dll", EntryPoint = "GetWindowLongPtr", SetLastError = true)]
    private static extern IntPtr GetWindowLongPtr64(IntPtr hWnd, int nIndex);

    [DllImport("user32.dll", EntryPoint = "GetWindowLong", SetLastError = true)]
    private static extern int GetWindowLong32(IntPtr hWnd, int nIndex);

    public static IntPtr GetWindowLong(IntPtr hWnd, int nIndex) {
        if (IntPtr.Size == 8) return GetWindowLongPtr64(hWnd, nIndex);
        return new IntPtr(GetWindowLong32(hWnd, nIndex));
    }

    [DllImport("user32.dll", EntryPoint = "SetWindowLongPtr", SetLastError = true)]
    private static extern IntPtr SetWindowLongPtr64(IntPtr hWnd, int nIndex, IntPtr dwNewLong);

    [DllImport("user32.dll", EntryPoint = "SetWindowLong", SetLastError = true)]
    private static extern int SetWindowLong32(IntPtr hWnd, int nIndex, int dwNewLong);

    public static IntPtr SetWindowLong(IntPtr hWnd, int nIndex, IntPtr dwNewLong) {
        if (IntPtr.Size == 8) return SetWindowLongPtr64(hWnd, nIndex, dwNewLong);
        return new IntPtr(SetWindowLong32(hWnd, nIndex, dwNewLong.ToInt32()));
    }

    [DllImport("user32.dll")]
    public static extern bool SetWindowPos(IntPtr hWnd, IntPtr hWndInsertAfter, int X, int Y, int cx, int cy, uint uFlags);

    [DllImport("user32.dll")]
    public static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);

    [DllImport("kernel32.dll")]
    public static extern IntPtr GetConsoleWindow();

    [DllImport("user32.dll")]
    public static extern bool SetProcessDPIAware();

    public static readonly IntPtr HWND_TOPMOST   = new IntPtr(-1);
    public static readonly IntPtr HWND_NOTOPMOST = new IntPtr(-2);
    public static readonly IntPtr HWND_TOP       = new IntPtr(0);

    public const int GWL_EXSTYLE       = -20;
    public const int WS_EX_TRANSPARENT = 0x00000020;
    public const int WS_EX_TOOLWINDOW  = 0x00000080;
    public const int WS_EX_NOACTIVATE  = 0x08000000;
    public const int WS_EX_TOPMOST     = 0x00000008;

    [DllImport("user32.dll")]
    public static extern bool SetForegroundWindow(IntPtr hWnd);

    [DllImport("user32.dll", SetLastError = true)]
    public static extern bool RegisterHotKey(IntPtr hWnd, int id, uint fsModifiers, uint vk);

    [DllImport("user32.dll", SetLastError = true)]
    public static extern bool UnregisterHotKey(IntPtr hWnd, int id);

    public const uint MOD_ALT      = 0x0001;
    public const uint MOD_CONTROL  = 0x0002;
    public const uint MOD_SHIFT    = 0x0004;
    public const uint MOD_NOREPEAT = 0x4000;
    public const int  WM_HOTKEY    = 0x0312;

    public static System.Threading.Tasks.Task<string> WaitForPipeCommandAsync(string pipeName) {
        return System.Threading.Tasks.Task.Run(() => {
            try {
                using (var server = new System.IO.Pipes.NamedPipeServerStream(pipeName, System.IO.Pipes.PipeDirection.In, 1)) {
                    server.WaitForConnection();
                    using (var sr = new System.IO.StreamReader(server)) {
                        return sr.ReadLine() ?? "";
                    }
                }
            } catch {
                return "";
            }
        });
    }

    public const uint SWP_NOSIZE       = 0x0001;
    public const uint SWP_NOMOVE       = 0x0002;
    public const uint SWP_NOACTIVATE   = 0x0010;
    public const uint SWP_FRAMECHANGED = 0x0020;
    public const uint SWP_SHOWWINDOW   = 0x0040;

    public delegate void WinEventDelegate(IntPtr hWinEventHook, uint eventType, IntPtr hwnd, int idObject, int idChild, uint dwEventThread, uint dwmsEventTime);

    [DllImport("user32.dll")]
    public static extern IntPtr SetWinEventHook(uint eventMin, uint eventMax, IntPtr hmodWinEventProc, WinEventDelegate lpfnWinEventProc, uint idProcess, uint idThread, uint dwFlags);

    [DllImport("user32.dll")]
    public static extern bool UnhookWinEvent(IntPtr hWinEventHook);

    public const uint EVENT_SYSTEM_FOREGROUND = 0x0003;
    public const uint WINEVENT_OUTOFCONTEXT   = 0;

    public static void ForceTopmost(IntPtr hWnd) {
        if (hWnd == IntPtr.Zero) return;
        SetWindowPos(hWnd, HWND_TOPMOST, 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE | SWP_FRAMECHANGED | SWP_SHOWWINDOW);
    }

    [DllImport("dnsapi.dll", EntryPoint = "DnsQuery_W", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern int DnsQuery(
        string lpstrName,
        ushort wType,
        uint Options,
        IntPtr pExtra,
        ref IntPtr ppQueryResultsSet,
        IntPtr pReserved
    );

    [DllImport("dnsapi.dll", CharSet = CharSet.Auto, SetLastError = true)]
    private static extern void DnsRecordListFree(IntPtr pRecordList, int FreeType);

    private const ushort DNS_TYPE_A = 0x0001;
    private const ushort DNS_TYPE_AAAA = 0x001C;
    private const uint DNS_QUERY_BYPASS_CACHE = 0x00000008;

    public static int ProbeDns(string host) {
        IntPtr pResults = IntPtr.Zero;
        try {
            int res = DnsQuery(host, DNS_TYPE_A, DNS_QUERY_BYPASS_CACHE, IntPtr.Zero, ref pResults, IntPtr.Zero);
            if (res != 0 && pResults == IntPtr.Zero) {
                int res6 = DnsQuery(host, DNS_TYPE_AAAA, DNS_QUERY_BYPASS_CACHE, IntPtr.Zero, ref pResults, IntPtr.Zero);
                if (res6 == 0) return 0;
            }
            return res;
        } finally {
            if (pResults != IntPtr.Zero) {
                DnsRecordListFree(pResults, 1);
            }
        }
    }

    public static System.Threading.Tasks.Task<int[]> ProbeDnsAsync(string host) {
        return System.Threading.Tasks.Task.Run(() => {
            var sw = System.Diagnostics.Stopwatch.StartNew();
            int code = ProbeDns(host);
            sw.Stop();
            return new int[] { code, (int)sw.ElapsedMilliseconds };
        });
    }

    // -------------------------------------------------------------------------
    // Native Windows WLAN API (wlanapi.dll) for Wi-Fi Signal, Link Speed, Band & Channel
    // -------------------------------------------------------------------------
    public class WlanDetails {
        public bool Connected { get; set; }
        public string Ssid { get; set; }
        public int SignalQuality { get; set; }
        public int RssiDbm { get; set; }
        public double RxMbps { get; set; }
        public double TxMbps { get; set; }
        public int Channel { get; set; }
        public string Band { get; set; }
        public int FrequencyKHz { get; set; }
        public string PhyLabel { get; set; }
    }

    [DllImport("wlanapi.dll")]
    private static extern uint WlanOpenHandle(uint dwClientVersion, IntPtr pReserved, out uint pdwNegotiatedVersion, out IntPtr phClientHandle);

    [DllImport("wlanapi.dll")]
    private static extern uint WlanCloseHandle(IntPtr hClientHandle, IntPtr pReserved);

    [DllImport("wlanapi.dll")]
    private static extern uint WlanEnumInterfaces(IntPtr hClientHandle, IntPtr pReserved, out IntPtr ppInterfaceList);

    [DllImport("wlanapi.dll")]
    private static extern uint WlanQueryInterface(IntPtr hClientHandle, ref Guid pInterfaceGuid, uint OpCode, IntPtr pReserved, out uint pdwDataSize, out IntPtr ppData, IntPtr pWlanOpcodeValueType);

    [DllImport("wlanapi.dll")]
    private static extern uint WlanGetNetworkBssList(IntPtr hClientHandle, ref Guid pInterfaceGuid, IntPtr pDot11Ssid, uint dot11BssType, bool bSecurityEnabled, IntPtr pReserved, out IntPtr ppWlanBssList);

    [DllImport("wlanapi.dll")]
    private static extern void WlanFreeMemory(IntPtr pMemory);

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct WLAN_INTERFACE_INFO {
        public Guid InterfaceGuid;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 256)]
        public string strInterfaceDescription;
        public uint isState;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct DOT11_SSID {
        public uint uSSIDLength;
        [MarshalAs(UnmanagedType.ByValArray, SizeConst = 32)]
        public byte[] ucSSID;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct WLAN_ASSOCIATION_ATTRIBUTES {
        public DOT11_SSID dot11Ssid;
        public uint dot11BssType;
        [MarshalAs(UnmanagedType.ByValArray, SizeConst = 6)]
        public byte[] dot11Bssid;
        public uint dot11PhyType;
        public uint uDot11PhyIndex;
        public uint wlanSignalQuality;
        public uint ulRxRate;
        public uint ulTxRate;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct WLAN_SECURITY_ATTRIBUTES {
        [MarshalAs(UnmanagedType.Bool)]
        public bool bSecurityEnabled;
        [MarshalAs(UnmanagedType.Bool)]
        public bool bOneXEnabled;
        public uint dot11AuthAlgorithm;
        public uint dot11CipherAlgorithm;
    }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct WLAN_CONNECTION_ATTRIBUTES {
        public uint isState;
        public uint wlanConnectionMode;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 256)]
        public string strProfileName;
        public WLAN_ASSOCIATION_ATTRIBUTES wlanAssociationAttributes;
        public WLAN_SECURITY_ATTRIBUTES wlanSecurityAttributes;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct WLAN_RATE_SET {
        public uint uRateSetLength;
        [MarshalAs(UnmanagedType.ByValArray, SizeConst = 126)]
        public ushort[] usRateSet;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct WLAN_BSS_ENTRY {
        public DOT11_SSID dot11Ssid;
        public uint uPhyId;
        [MarshalAs(UnmanagedType.ByValArray, SizeConst = 6)]
        public byte[] dot11Bssid;
        public uint dot11BssType;
        public uint dot11BssPhyType;
        public int lRssi;
        public uint uLinkQuality;
        [MarshalAs(UnmanagedType.U1)]
        public byte bInRegDomain;
        public ushort usBeaconPeriod;
        public ulong ullTimestamp;
        public ulong ullHostTimestamp;
        public ushort usCapabilityInformation;
        public uint ulChCenterFrequency;
        public WLAN_RATE_SET wlanRateSet;
        public uint ulIeOffset;
        public uint ulIeSize;
    }

    private const uint WLAN_INTF_OPCODE_CURRENT_CONNECTION = 7;
    private const uint WLAN_INTF_OPCODE_CHANNEL_NUMBER     = 8;
    private const uint WLAN_INTF_OPCODE_RSSI               = 0x10000102;
    private const uint WLAN_INTERFACE_STATE_CONNECTED      = 1;
    private const uint DOT11_BSS_TYPE_ANY                  = 3;

    private static string GetWifiPhyLabel(uint phyType) {
        switch (phyType) {
            case 4:  return "Wi-Fi 2";
            case 5:  return "Wi-Fi 1";
            case 6:  return "Wi-Fi 3";
            case 7:  return "Wi-Fi 4";
            case 8:  return "Wi-Fi 5";
            case 10: return "Wi-Fi 6";
            case 11: return "Wi-Fi 7";
            default: return "";
        }
    }

    private static string WifiFreqToBand(int freqKHz, int channel) {
        if (freqKHz >= 5925000 && freqKHz <= 7125000) return "6 GHz";
        if (freqKHz >= 4900000 && freqKHz < 5925000)  return "5 GHz";
        if (freqKHz >= 2400000 && freqKHz <= 2500000) return "2.4 GHz";
        if (channel >= 1 && channel <= 14)            return "2.4 GHz";
        if (channel > 14)                             return "5 GHz";
        return "--";
    }

    private static int WifiFreqToChannel(int freqKHz) {
        if (freqKHz >= 2412000 && freqKHz <= 2472000) return (freqKHz - 2407000) / 5000;
        if (freqKHz == 2484000)                       return 14;
        if (freqKHz >= 5035000 && freqKHz <= 5885000) return (freqKHz - 5000000) / 5000;
        if (freqKHz >= 5955000 && freqKHz <= 7115000) return (freqKHz - 5950000) / 5000;
        return 0;
    }

    private static bool BssidEquals(byte[] a, byte[] b) {
        if (a == null || b == null || a.Length < 6 || b.Length < 6) return false;
        for (int i = 0; i < 6; i++) if (a[i] != b[i]) return false;
        return true;
    }

    public static WlanDetails GetWifiDetails(string preferredInterfaceId) {
        IntPtr hClient = IntPtr.Zero;
        IntPtr pIfList = IntPtr.Zero;
        try {
            uint negVer;
            if (WlanOpenHandle(2, IntPtr.Zero, out negVer, out hClient) != 0 || hClient == IntPtr.Zero) return null;
            if (WlanEnumInterfaces(hClient, IntPtr.Zero, out pIfList) != 0 || pIfList == IntPtr.Zero) return null;

            Guid preferredGuid = Guid.Empty;
            bool hasPreferred = !string.IsNullOrEmpty(preferredInterfaceId) && Guid.TryParse(preferredInterfaceId, out preferredGuid);

            int count = Marshal.ReadInt32(pIfList, 0);
            int itemSize = Marshal.SizeOf(typeof(WLAN_INTERFACE_INFO));
            IntPtr pBase = new IntPtr(pIfList.ToInt64() + 8);

            // Prefer matching interface GUID first, then fall back to any connected Wi-Fi adapter
            Guid selectedGuid = Guid.Empty;
            for (int pass = 0; pass < 2 && selectedGuid == Guid.Empty; pass++) {
                if (pass == 0 && !hasPreferred) continue;
                for (int i = 0; i < count; i++) {
                    IntPtr pItem = new IntPtr(pBase.ToInt64() + (long)i * itemSize);
                    WLAN_INTERFACE_INFO info = (WLAN_INTERFACE_INFO)Marshal.PtrToStructure(pItem, typeof(WLAN_INTERFACE_INFO));
                    if (info.isState != WLAN_INTERFACE_STATE_CONNECTED) continue;
                    if (pass == 0 && info.InterfaceGuid != preferredGuid) continue;
                    selectedGuid = info.InterfaceGuid;
                    break;
                }
            }
            if (selectedGuid == Guid.Empty) return null;

            IntPtr pConn = IntPtr.Zero;
            uint dataSize;
            if (WlanQueryInterface(hClient, ref selectedGuid, WLAN_INTF_OPCODE_CURRENT_CONNECTION, IntPtr.Zero, out dataSize, out pConn, IntPtr.Zero) != 0 || pConn == IntPtr.Zero)
                return null;

            try {
                WLAN_CONNECTION_ATTRIBUTES conn = (WLAN_CONNECTION_ATTRIBUTES)Marshal.PtrToStructure(pConn, typeof(WLAN_CONNECTION_ATTRIBUTES));
                var assoc = conn.wlanAssociationAttributes;

                string ssid = "";
                if (assoc.dot11Ssid.uSSIDLength > 0 && assoc.dot11Ssid.ucSSID != null) {
                    int len = (int)Math.Min(assoc.dot11Ssid.uSSIDLength, (uint)assoc.dot11Ssid.ucSSID.Length);
                    ssid = System.Text.Encoding.UTF8.GetString(assoc.dot11Ssid.ucSSID, 0, len);
                }

                int channel = 0;
                IntPtr pChan = IntPtr.Zero;
                uint chanSize;
                if (WlanQueryInterface(hClient, ref selectedGuid, WLAN_INTF_OPCODE_CHANNEL_NUMBER, IntPtr.Zero, out chanSize, out pChan, IntPtr.Zero) == 0 && pChan != IntPtr.Zero) {
                    try { channel = Marshal.ReadInt32(pChan); } finally { WlanFreeMemory(pChan); }
                }

                int rssi = (int)Math.Round((assoc.wlanSignalQuality / 2.0) - 100.0);
                IntPtr pRssi = IntPtr.Zero;
                uint rssiSize;
                if (WlanQueryInterface(hClient, ref selectedGuid, WLAN_INTF_OPCODE_RSSI, IntPtr.Zero, out rssiSize, out pRssi, IntPtr.Zero) == 0 && pRssi != IntPtr.Zero) {
                    try { rssi = Marshal.ReadInt32(pRssi); } finally { WlanFreeMemory(pRssi); }
                }

                int freqKHz = 0;
                IntPtr pBssList = IntPtr.Zero;
                if (WlanGetNetworkBssList(hClient, ref selectedGuid, IntPtr.Zero, DOT11_BSS_TYPE_ANY, false, IntPtr.Zero, out pBssList) == 0 && pBssList != IntPtr.Zero) {
                    try {
                        int bssCount = Marshal.ReadInt32(pBssList, 4);
                        int bssSize = Marshal.SizeOf(typeof(WLAN_BSS_ENTRY));
                        IntPtr pBss = new IntPtr(pBssList.ToInt64() + 8);
                        for (int b = 0; b < bssCount; b++) {
                            WLAN_BSS_ENTRY entry = (WLAN_BSS_ENTRY)Marshal.PtrToStructure(pBss, typeof(WLAN_BSS_ENTRY));
                            pBss = new IntPtr(pBss.ToInt64() + bssSize);
                            if (BssidEquals(entry.dot11Bssid, assoc.dot11Bssid)) {
                                freqKHz = (int)entry.ulChCenterFrequency;
                                if (entry.lRssi < 0) rssi = entry.lRssi;
                                if (freqKHz > 0) {
                                    int freqChan = WifiFreqToChannel(freqKHz);
                                    if (freqChan > 0) channel = freqChan;
                                }
                                break;
                            }
                        }
                    } finally {
                        WlanFreeMemory(pBssList);
                    }
                }

                string band = WifiFreqToBand(freqKHz, channel);
                string phy = GetWifiPhyLabel(assoc.dot11PhyType);
                if (phy == "Wi-Fi 6" && band == "6 GHz") phy = "Wi-Fi 6E";

                return new WlanDetails {
                    Connected     = true,
                    Ssid          = ssid,
                    SignalQuality = (int)assoc.wlanSignalQuality,
                    RssiDbm       = rssi,
                    RxMbps        = Math.Round(assoc.ulRxRate / 1000.0, 0),
                    TxMbps        = Math.Round(assoc.ulTxRate / 1000.0, 0),
                    Channel       = channel,
                    Band          = band,
                    FrequencyKHz  = freqKHz,
                    PhyLabel      = phy
                };
            } finally {
                WlanFreeMemory(pConn);
            }
        } catch {
            return null;
        } finally {
            if (pIfList != IntPtr.Zero) WlanFreeMemory(pIfList);
            if (hClient != IntPtr.Zero) WlanCloseHandle(hClient, IntPtr.Zero);
        }
    }

    // -------------------------------------------------------------------------
    // Native Per-Process Network Socket + I/O Attribution (Zero Admin Required)
    // Uses iphlpapi.dll (TCP/UDP v4+v6) + ntdll.dll NtQuerySystemInformation
    // -------------------------------------------------------------------------
    public class ProcNetSnap {
        public int Pid { get; set; }
        public string Name { get; set; }
        public long ReadBytes { get; set; }
        public long WriteBytes { get; set; }
    }

    [DllImport("ntdll.dll")]
    private static extern int NtQuerySystemInformation(int SystemInformationClass, IntPtr SystemInformation, int SystemInformationLength, out int ReturnLength);

    [DllImport("iphlpapi.dll", SetLastError = true)]
    private static extern uint GetExtendedTcpTable(IntPtr pTcpTable, ref int pdwSize, bool bOrder, int ulAf, int TableClass, uint Reserved);

    [DllImport("iphlpapi.dll", SetLastError = true)]
    private static extern uint GetExtendedUdpTable(IntPtr pUdpTable, ref int pdwSize, bool bOrder, int ulAf, int TableClass, uint Reserved);

    [StructLayout(LayoutKind.Sequential)]
    private struct MIB_TCPROW_OWNER_PID {
        public uint dwState;
        public uint dwLocalAddr;
        public uint dwLocalPort;
        public uint dwRemoteAddr;
        public uint dwRemotePort;
        public uint dwOwningPid;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct MIB_TCP6ROW_OWNER_PID {
        [MarshalAs(UnmanagedType.ByValArray, SizeConst = 16)]
        public byte[] ucLocalAddr;
        public uint dwLocalScopeId;
        public uint dwLocalPort;
        [MarshalAs(UnmanagedType.ByValArray, SizeConst = 16)]
        public byte[] ucRemoteAddr;
        public uint dwRemoteScopeId;
        public uint dwRemotePort;
        public uint dwState;
        public uint dwOwningPid;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct MIB_UDPROW_OWNER_PID {
        public uint dwLocalAddr;
        public uint dwLocalPort;
        public uint dwOwningPid;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct MIB_UDP6ROW_OWNER_PID {
        [MarshalAs(UnmanagedType.ByValArray, SizeConst = 16)]
        public byte[] ucLocalAddr;
        public uint dwLocalScopeId;
        public uint dwLocalPort;
        public uint dwOwningPid;
    }

    private static bool IsLoopbackOrZeroV4(uint addr) {
        return (addr & 0xFF) == 127 || addr == 0;
    }

    private static bool IsLoopbackOrZeroV6(byte[] addr) {
        if (addr == null || addr.Length < 16) return true;
        bool allZero = true;
        for (int i = 0; i < 15; i++) {
            if (addr[i] != 0) { allZero = false; break; }
        }
        return allZero && (addr[15] == 0 || addr[15] == 1);
    }

    private static bool IsLoopbackOnlyV6(byte[] addr) {
        if (addr == null || addr.Length < 16) return false;
        for (int i = 0; i < 15; i++) {
            if (addr[i] != 0) return false;
        }
        return addr[15] == 1;
    }

    public static System.Collections.Generic.HashSet<int> GetActiveNetworkPids() {
        var pids = new System.Collections.Generic.HashSet<int>();
        // IPv4 TCP
        int size = 0;
        GetExtendedTcpTable(IntPtr.Zero, ref size, false, 2, 4, 0);
        if (size > 0) {
            IntPtr buf = Marshal.AllocHGlobal(size);
            try {
                if (GetExtendedTcpTable(buf, ref size, false, 2, 4, 0) == 0) {
                    int count = Marshal.ReadInt32(buf, 0);
                    int rowSize = Marshal.SizeOf(typeof(MIB_TCPROW_OWNER_PID));
                    IntPtr ptr = new IntPtr(buf.ToInt64() + 4);
                    for (int i = 0; i < count; i++) {
                        var row = (MIB_TCPROW_OWNER_PID)Marshal.PtrToStructure(ptr, typeof(MIB_TCPROW_OWNER_PID));
                        ptr = new IntPtr(ptr.ToInt64() + rowSize);
                        if (row.dwState >= 3 && row.dwState <= 10 && !IsLoopbackOrZeroV4(row.dwRemoteAddr) && row.dwOwningPid > 4) {
                            pids.Add((int)row.dwOwningPid);
                        }
                    }
                }
            } finally { Marshal.FreeHGlobal(buf); }
        }
        // IPv6 TCP
        size = 0;
        GetExtendedTcpTable(IntPtr.Zero, ref size, false, 23, 4, 0);
        if (size > 0) {
            IntPtr buf = Marshal.AllocHGlobal(size);
            try {
                if (GetExtendedTcpTable(buf, ref size, false, 23, 4, 0) == 0) {
                    int count = Marshal.ReadInt32(buf, 0);
                    int rowSize = Marshal.SizeOf(typeof(MIB_TCP6ROW_OWNER_PID));
                    IntPtr ptr = new IntPtr(buf.ToInt64() + 4);
                    for (int i = 0; i < count; i++) {
                        var row = (MIB_TCP6ROW_OWNER_PID)Marshal.PtrToStructure(ptr, typeof(MIB_TCP6ROW_OWNER_PID));
                        ptr = new IntPtr(ptr.ToInt64() + rowSize);
                        if (row.dwState >= 3 && row.dwState <= 10 && !IsLoopbackOrZeroV6(row.ucRemoteAddr) && row.dwOwningPid > 4) {
                            pids.Add((int)row.dwOwningPid);
                        }
                    }
                }
            } finally { Marshal.FreeHGlobal(buf); }
        }
        // IPv4 UDP (captures QUIC/HTTP3/WebRTC/gaming/VoIP)
        size = 0;
        GetExtendedUdpTable(IntPtr.Zero, ref size, false, 2, 1, 0);
        if (size > 0) {
            IntPtr buf = Marshal.AllocHGlobal(size);
            try {
                if (GetExtendedUdpTable(buf, ref size, false, 2, 1, 0) == 0) {
                    int count = Marshal.ReadInt32(buf, 0);
                    int rowSize = Marshal.SizeOf(typeof(MIB_UDPROW_OWNER_PID));
                    IntPtr ptr = new IntPtr(buf.ToInt64() + 4);
                    for (int i = 0; i < count; i++) {
                        var row = (MIB_UDPROW_OWNER_PID)Marshal.PtrToStructure(ptr, typeof(MIB_UDPROW_OWNER_PID));
                        ptr = new IntPtr(ptr.ToInt64() + rowSize);
                        if ((row.dwLocalAddr & 0xFF) != 127 && row.dwOwningPid > 4) {
                            pids.Add((int)row.dwOwningPid);
                        }
                    }
                }
            } finally { Marshal.FreeHGlobal(buf); }
        }
        // IPv6 UDP
        size = 0;
        GetExtendedUdpTable(IntPtr.Zero, ref size, false, 23, 1, 0);
        if (size > 0) {
            IntPtr buf = Marshal.AllocHGlobal(size);
            try {
                if (GetExtendedUdpTable(buf, ref size, false, 23, 1, 0) == 0) {
                    int count = Marshal.ReadInt32(buf, 0);
                    int rowSize = Marshal.SizeOf(typeof(MIB_UDP6ROW_OWNER_PID));
                    IntPtr ptr = new IntPtr(buf.ToInt64() + 4);
                    for (int i = 0; i < count; i++) {
                        var row = (MIB_UDP6ROW_OWNER_PID)Marshal.PtrToStructure(ptr, typeof(MIB_UDP6ROW_OWNER_PID));
                        ptr = new IntPtr(ptr.ToInt64() + rowSize);
                        if (!IsLoopbackOnlyV6(row.ucLocalAddr) && row.dwOwningPid > 4) {
                            pids.Add((int)row.dwOwningPid);
                        }
                    }
                }
            } finally { Marshal.FreeHGlobal(buf); }
        }
        return pids;
    }

    public static System.Collections.Generic.List<ProcNetSnap> SnapshotNetworkProcesses() {
        var result = new System.Collections.Generic.List<ProcNetSnap>();
        IntPtr buf = IntPtr.Zero;
        try {
            var activePids = GetActiveNetworkPids();
            if (activePids.Count == 0) return result;

            int bufSize = 512 * 1024;
            int retLen;
            int status;
            while (true) {
                buf = Marshal.AllocHGlobal(bufSize);
                status = NtQuerySystemInformation(5, buf, bufSize, out retLen);
                if (status == unchecked((int)0xC0000004)) {
                    Marshal.FreeHGlobal(buf);
                    buf = IntPtr.Zero;
                    bufSize = Math.Max(bufSize * 2, retLen + 65536);
                    continue;
                }
                break;
            }
            if (status != 0) return result;

            bool is64 = IntPtr.Size == 8;
            int offImgLen = 56;
            int offImgBuf = is64 ? 64 : 60;
            int offPid    = is64 ? 80 : 68;
            int offRead   = is64 ? 232 : 160;
            int offWrite  = is64 ? 240 : 168;

            long offset = 0;
            while (true) {
                IntPtr pEntry = new IntPtr(buf.ToInt64() + offset);
                int nextOffset = Marshal.ReadInt32(pEntry, 0);
                int pid = is64 ? (int)Marshal.ReadInt64(pEntry, offPid) : Marshal.ReadInt32(pEntry, offPid);

                if (pid > 4 && activePids.Contains(pid)) {
                    short nameLen = Marshal.ReadInt16(pEntry, offImgLen);
                    IntPtr nameBuf = Marshal.ReadIntPtr(pEntry, offImgBuf);
                    string name = (nameLen > 0 && nameBuf != IntPtr.Zero) ? Marshal.PtrToStringUni(nameBuf, nameLen / 2) : ("PID_" + pid);
                    long readBytes = Marshal.ReadInt64(pEntry, offRead);
                    long writeBytes = Marshal.ReadInt64(pEntry, offWrite);

                    result.Add(new ProcNetSnap {
                        Pid        = pid,
                        Name       = name,
                        ReadBytes  = readBytes,
                        WriteBytes = writeBytes
                    });
                }

                if (nextOffset == 0) break;
                offset += nextOffset;
            }
        } catch {
            // Safely ignore transient query errors
        } finally {
            if (buf != IntPtr.Zero) Marshal.FreeHGlobal(buf);
        }
        return result;
    }

    public static System.Threading.Tasks.Task<System.Collections.Generic.List<ProcNetSnap>> SnapshotNetworkProcessesAsync() {
        return System.Threading.Tasks.Task.Run(() => SnapshotNetworkProcesses());
    }

    // -------------------------------------------------------------------------
    // Fullscreen / Exclusive Game Detection & Per-Monitor Helpers
    // -------------------------------------------------------------------------
    [StructLayout(LayoutKind.Sequential)]
    public struct RECT {
        public int Left;
        public int Top;
        public int Right;
        public int Bottom;
    }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct MONITORINFOEX {
        public int cbSize;
        public RECT rcMonitor;
        public RECT rcWork;
        public uint dwFlags;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)]
        public string szDevice;
    }

    [DllImport("user32.dll")]
    private static extern IntPtr GetForegroundWindow();

    [DllImport("user32.dll")]
    private static extern bool GetWindowRect(IntPtr hWnd, out RECT lpRect);

    [DllImport("user32.dll")]
    private static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint lpdwProcessId);

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    private static extern int GetClassName(IntPtr hWnd, System.Text.StringBuilder lpClassName, int nMaxCount);

    [DllImport("user32.dll")]
    private static extern bool IsWindowVisible(IntPtr hWnd);

    [DllImport("user32.dll")]
    private static extern IntPtr MonitorFromWindow(IntPtr hwnd, uint dwFlags);

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    private static extern bool GetMonitorInfo(IntPtr hMonitor, ref MONITORINFOEX lpmi);

    [DllImport("shell32.dll")]
    private static extern int SHQueryUserNotificationState(out int pquns);

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    private static extern IntPtr FindWindow(string lpClassName, string lpWindowName);

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    private static extern IntPtr FindWindowEx(IntPtr hwndParent, IntPtr hwndChildAfter, string lpszClass, string lpszWindow);

    public class TaskbarDockInfo {
        public bool Found { get; set; }
        public int TrayLeft { get; set; }
        public int TrayTop { get; set; }
        public int TrayRight { get; set; }
        public int TrayBottom { get; set; }
        public int NotifyLeft { get; set; }
        public int NotifyRight { get; set; }
        public bool HasNotifyRect { get; set; }
    }

    public static TaskbarDockInfo GetTaskbarDockInfo(int monLeft, int monTop, int monRight, int monBottom, bool isPrimary) {
        try {
            IntPtr trayHwnd = IntPtr.Zero;
            if (isPrimary) {
                trayHwnd = FindWindow("Shell_TrayWnd", null);
            } else {
                // Find the Shell_SecondaryTrayWnd that sits on the target secondary monitor
                IntPtr hSec = IntPtr.Zero;
                while (true) {
                    hSec = FindWindowEx(IntPtr.Zero, hSec, "Shell_SecondaryTrayWnd", null);
                    if (hSec == IntPtr.Zero) break;
                    RECT sr;
                    if (GetWindowRect(hSec, out sr)) {
                        int cx = (sr.Left + sr.Right) / 2;
                        int cy = (sr.Top + sr.Bottom) / 2;
                        if (cx >= monLeft && cx <= monRight && cy >= monTop && cy <= monBottom) {
                            trayHwnd = hSec;
                            break;
                        }
                    }
                }
            }

            if (trayHwnd == IntPtr.Zero) return null;
            RECT tr;
            if (!GetWindowRect(trayHwnd, out tr)) return null;
            if ((tr.Right - tr.Left) <= 0 || (tr.Bottom - tr.Top) <= 0) return null;

            var info = new TaskbarDockInfo {
                Found      = true,
                TrayLeft   = tr.Left,
                TrayTop    = tr.Top,
                TrayRight  = tr.Right,
                TrayBottom = tr.Bottom,
                NotifyLeft = tr.Right,
                NotifyRight = tr.Right,
                HasNotifyRect = false
            };

            // Locate TrayNotifyWnd (primary) or ClockButton / TrayNotifyWnd (secondary)
            IntPtr notifyHwnd = FindWindowEx(trayHwnd, IntPtr.Zero, "TrayNotifyWnd", null);
            if (notifyHwnd == IntPtr.Zero && !isPrimary) {
                notifyHwnd = FindWindowEx(trayHwnd, IntPtr.Zero, "ClockButton", null);
            }
            if (notifyHwnd != IntPtr.Zero) {
                RECT nr;
                if (GetWindowRect(notifyHwnd, out nr) && nr.Left > tr.Left && nr.Left < tr.Right && (nr.Right - nr.Left) > 8) {
                    info.NotifyLeft    = nr.Left;
                    info.NotifyRight   = nr.Right;
                    info.HasNotifyRect = true;
                }
            }
            return info;
        } catch {
            return null;
        }
    }

    private const uint MONITOR_DEFAULTTONEAREST = 2;

    private static readonly System.Collections.Generic.HashSet<string> CommonGameProcesses =
        new System.Collections.Generic.HashSet<string>(StringComparer.OrdinalIgnoreCase) {
            "cs2", "csgo", "valorant", "valorant-win64-shipping", "league of legends",
            "fortniteclient-win64-shipping", "eldenring", "cyberpunk2077", "gta5", "gtav",
            "rdr2", "r5apex", "overwatch", "dota2", "cod", "modernwarfare", "helldivers2",
            "bg3", "bg3_dx11", "starfield", "genshinimpact", "rocketleague", "destiny2",
            "tslgame", "rainbowsix", "fc24", "fc25", "fifa23", "wow", "wowclassic",
            "ffxiv_dx11", "haloinfinite", "doometernalx64vk", "witcher3", "fallout4",
            "skyrimse", "palworld-win64-shipping", "minecraft.windows", "robloxplayerbeta",
            "escapefromtarkov", "rustclient", "dayz_x64", "bf2042", "forzahorizon5",
            "pathofexile", "pathofexilesteam", "diablo iv", "pubg", "warframe.x64",
            "blackdesert64", "lostark", "marvelrivals-win64-shipping", "deadlock"
        };

    public static bool IsFullscreenOnWidgetMonitor(IntPtr widgetHwnd) {
        try {
            if (widgetHwnd == IntPtr.Zero) return false;
            IntPtr fg = GetForegroundWindow();
            if (fg == IntPtr.Zero || fg == widgetHwnd) return false;
            if (!IsWindowVisible(fg)) return false;

            // Ignore desktop shell / taskbar windows
            var cls = new System.Text.StringBuilder(128);
            GetClassName(fg, cls, cls.Capacity);
            string clsName = cls.ToString();
            if (clsName == "Progman" || clsName == "WorkerW" || clsName == "Shell_TrayWnd" ||
                clsName == "Shell_SecondaryTrayWnd" || clsName == "Windows.UI.Core.CoreWindow" ||
                clsName == "TaskListThumbnailWnd" || clsName == "NotifyIconOverflowWindow") {
                return false;
            }

            // Check if foreground window is on the same monitor as our widget
            IntPtr fgMon = MonitorFromWindow(fg, MONITOR_DEFAULTTONEAREST);
            IntPtr wMon  = MonitorFromWindow(widgetHwnd, MONITOR_DEFAULTTONEAREST);
            if (fgMon == IntPtr.Zero || wMon == IntPtr.Zero || fgMon != wMon) {
                return false;
            }

            // 1. Check Windows native Shell notification state (QUNS_RUNNING_D3D_FULL_SCREEN = 3, QUNS_BUSY = 2, QUNS_PRESENTATION_MODE = 4)
            int quns = 0;
            if (SHQueryUserNotificationState(out quns) == 0) {
                if (quns == 3 || quns == 4) return true;
            }

            // 2. Check if foreground window covers the entire monitor (borderless fullscreen game / fullscreen video)
            MONITORINFOEX mi = new MONITORINFOEX();
            mi.cbSize = Marshal.SizeOf(typeof(MONITORINFOEX));
            if (GetMonitorInfo(fgMon, ref mi)) {
                RECT wr;
                if (GetWindowRect(fg, out wr)) {
                    int monW = mi.rcMonitor.Right - mi.rcMonitor.Left;
                    int monH = mi.rcMonitor.Bottom - mi.rcMonitor.Top;
                    int winW = wr.Right - wr.Left;
                    int winH = wr.Bottom - wr.Top;

                    bool coversMonitor = (wr.Left <= mi.rcMonitor.Left + 2 &&
                                          wr.Top  <= mi.rcMonitor.Top + 2 &&
                                          wr.Right  >= mi.rcMonitor.Right - 2 &&
                                          wr.Bottom >= mi.rcMonitor.Bottom - 2 &&
                                          winW >= monW - 4 && winH >= monH - 4);
                    if (coversMonitor) {
                        return true;
                    }
                }
            }

            // 3. Check if foreground process is a known game executable on the widget's monitor
            uint fgPid = 0;
            GetWindowThreadProcessId(fg, out fgPid);
            if (fgPid > 4) {
                try {
                    using (var proc = System.Diagnostics.Process.GetProcessById((int)fgPid)) {
                        if (CommonGameProcesses.Contains(proc.ProcessName)) {
                            return true;
                        }
                    }
                } catch { }
            }
        } catch { }
        return false;
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct DWM_MARGINS {
        public int cxLeftWidth;
        public int cxRightWidth;
        public int cyTopHeight;
        public int cyBottomHeight;
    }

    [DllImport("dwmapi.dll", PreserveSig = true)]
    private static extern int DwmSetWindowAttribute(IntPtr hwnd, int dwAttribute, ref int pvAttribute, int cbAttribute);

    [DllImport("dwmapi.dll", PreserveSig = true)]
    private static extern int DwmExtendFrameIntoClientArea(IntPtr hwnd, ref DWM_MARGINS pMarInset);

    public static int MakeColorRef(byte r, byte g, byte b) {
        return (b << 16) | (g << 8) | r;
    }

    private static int GetWindowsBuildNumber() {
        try {
            using (var key = Microsoft.Win32.Registry.LocalMachine.OpenSubKey(@"SOFTWARE\Microsoft\Windows NT\CurrentVersion")) {
                if (key != null) {
                    var ub = key.GetValue("CurrentBuildNumber") as string;
                    int b;
                    if (!string.IsNullOrEmpty(ub) && int.TryParse(ub, out b)) return b;
                }
            }
        } catch { }
        return Environment.OSVersion.Version.Build;
    }

    public static bool ApplyWindowChrome(IntPtr hwnd, bool isDark, int captionColorRef, int textColorRef, int borderColorRef, bool tryMica) {
        bool micaApplied = false;
        if (hwnd == IntPtr.Zero) return false;
        try {
            int build = GetWindowsBuildNumber();
            int darkVal = isDark ? 1 : 0;
            // DWMWA_USE_IMMERSIVE_DARK_MODE (20 on Win10 20H1+ / Win11, 19 on older Win10 1903/1909)
            if (DwmSetWindowAttribute(hwnd, 20, ref darkVal, sizeof(int)) != 0) {
                try { DwmSetWindowAttribute(hwnd, 19, ref darkVal, sizeof(int)); } catch { }
            }

            if (build >= 22000) {
                // DWMWA_BORDER_COLOR (34), DWMWA_CAPTION_COLOR (35), DWMWA_TEXT_COLOR (36)
                try { DwmSetWindowAttribute(hwnd, 34, ref borderColorRef, sizeof(int)); } catch { }
                try { DwmSetWindowAttribute(hwnd, 35, ref captionColorRef, sizeof(int)); } catch { }
                try { DwmSetWindowAttribute(hwnd, 36, ref textColorRef, sizeof(int)); } catch { }
            }

            if (tryMica && build >= 22621) {
                try {
                    // Extend frame into client area so Mica renders behind transparent WPF root
                    var m = new DWM_MARGINS { cxLeftWidth = -1, cxRightWidth = -1, cyTopHeight = -1, cyBottomHeight = -1 };
                    DwmExtendFrameIntoClientArea(hwnd, ref m);
                    // DWMWA_SYSTEMBACKDROP_TYPE = 38, DWMSBT_MAINWINDOW (Mica) = 2
                    int backdrop = 2;
                    if (DwmSetWindowAttribute(hwnd, 38, ref backdrop, sizeof(int)) == 0) {
                        micaApplied = true;
                    }
                } catch { micaApplied = false; }
            }
        } catch { }
        return micaApplied;
    }

    public static bool GetSystemAppsUseLightTheme() {
        try {
            using (var key = Microsoft.Win32.Registry.CurrentUser.OpenSubKey(@"SOFTWARE\Microsoft\Windows\CurrentVersion\Themes\Personalize")) {
                if (key != null) {
                    object val = key.GetValue("AppsUseLightTheme");
                    if (val != null) return Convert.ToInt32(val) == 1;
                }
            }
        } catch { }
        return false;
    }

    public static string GetWindowsAccentHex(bool isDark) {
        try {
            using (var key = Microsoft.Win32.Registry.CurrentUser.OpenSubKey(@"SOFTWARE\Microsoft\Windows\DWM")) {
                if (key != null) {
                    object val = key.GetValue("AccentColor");
                    if (val != null) {
                        uint abgr = unchecked((uint)Convert.ToInt32(val));
                        byte r = (byte)(abgr & 0xFF);
                        byte g = (byte)((abgr >> 8) & 0xFF);
                        byte b = (byte)((abgr >> 16) & 0xFF);
                        // Ensure readable contrast in dark mode by gently lifting very dark accents
                        if (isDark && (0.299 * r + 0.587 * g + 0.114 * b) < 110) {
                            r = (byte)Math.Min(255, r + 65);
                            g = (byte)Math.Min(255, g + 65);
                            b = (byte)Math.Min(255, b + 65);
                        }
                        return string.Format("#{0:X2}{1:X2}{2:X2}", r, g, b);
                    }
                }
            }
        } catch { }
        return isDark ? "#60CDFF" : "#0067C0";
    }
}
"@
if (-not ([System.Management.Automation.PSTypeName]'Win32').Type) {
    Add-Type -TypeDefinition $win32Def -Language CSharp
}
# Note: Do not call SetProcessDPIAware() as WPF manages Per-Monitor DPI natively,
# and calling it forces legacy system DPI virtualization across secondary monitors.

# Hide host console window if launched directly
$consoleHwnd = [Win32]::GetConsoleWindow()
if ($consoleHwnd -ne [IntPtr]::Zero) {
    [Win32]::ShowWindow($consoleHwnd, 0) | Out-Null
}

# ------------------------------------------------------------------------------
# 2. Config & Persistence Management
# ------------------------------------------------------------------------------
$configDir  = Join-Path $env:APPDATA 'NetSpeedTaskbar'
$configFile = Join-Path $configDir 'config.json'
if (-not (Test-Path $configDir)) { New-Item -ItemType Directory -Path $configDir -Force | Out-Null }

$defaultConfig = @{
    Left               = $null
    Top                = $null
    Locked             = $false
    AutoDockToTray     = $false            # Automatically dock beside TrayNotifyWnd & nudge as tray expands/contracts
    PinnedMonitor      = ''                # '' = Auto (unpinned), or monitor DeviceName (e.g. \\.\DISPLAY2)
    LastMonitor        = ''                # Last monitor DeviceName used (preserves monitor across display changes)
    MonitorPositions   = @{}               # Per-monitor relative offsets (OffsetRight, OffsetBottom) keyed by DeviceName
    AutoHideFullscreen = $true             # Automatically hide when fullscreen video / game is active on widget monitor
    ClickThrough       = $false            # WS_EX_TRANSPARENT click-through mode (auto-enables tray icon)
    ShowTrayIcon       = $false            # Show persistent System Tray icon (right-click opens same menu)
    ShowTaskbarWidget  = $true             # Show floating taskbar widget (can hide for tray-only mode)
    ShowMiniDashboard  = $false            # Show optional Floating Mini Dashboard window
    MiniDashLeft       = $null             # Saved X position of Floating Mini Dashboard
    MiniDashTop        = $null             # Saved Y position of Floating Mini Dashboard
    DashboardTheme     = 'System'          # Unified Window theme: System, Dark, Light
    LastDashboardPage  = 'Overview'        # Preserves last selected page in Unified Window
    DashboardWidth     = 1040              # Persisted Unified Window width
    DashboardHeight    = 700               # Persisted Unified Window height
    DashboardLeft      = -1                # Persisted Unified Window X (-1 = CenterScreen)
    DashboardTop       = -1                # Persisted Unified Window Y (-1 = CenterScreen)
    SidebarCollapsed   = $false            # Persisted sidebar collapse state (icons-only mode)
    ShowSpeedBar       = $false            # Optional subtle horizontal saturation bar beneath taskbar numbers
    IspPlanMbps        = 100.0             # ISP plan speed in Mbps used to scale the Taskbar Speed Bar
    GlobalHotkeysEnabled = $false          # Optional global hotkeys (Ctrl+Alt+N/M/D/W)
    Theme              = 'Auto'            # Auto, Fluent, FluentLight, BluePurple, White, Cyber
    Layout             = 'Stacked'         # Stacked (2 rows), Inline (1 row)
    IntervalMs         = 1000              # 500, 1000, 2000
    Adapter            = 'Auto'            # Auto, All, or Specific Adapter Name
    SpeedUnit          = 'Bytes'           # Bytes, Bits
    PingTarget         = 'Gateway'         # Gateway (0 MB, free), 8.8.8.8, 1.1.1.1, Off, or custom IP
    LastPingTarget     = 'Gateway'         # Remembered ping target when toggling Latency Monitoring off/on
    PacketLossMonitoringEnabled = $true    # Enable/Disable rolling packet loss monitoring
    HealthMonitorEnabled = $true           # 3-layer Internet Health Monitor (Gateway, Internet, DNS)
    HealthInternetTarget = 'Auto'          # Auto (1.1.1.1 + 8.8.8.8), 1.1.1.1, 8.8.8.8, or custom IP
    HealthDnsHost        = 'dns.msftncsi.com' # Hostname used for live bypass-cache DNS resolution test
    HealthAlertEnabled   = $false          # Optional Windows notification on outage / recovery
    AlertPingEnabled           = $false    # Smart Alert: Ping exceeds threshold (ms)
    AlertPingThresholdMs       = 150       # Default: 150 ms
    AlertLossEnabled           = $false    # Smart Alert: Packet loss exceeds threshold (%)
    AlertLossThresholdPct      = 5.0       # Default: 5%
    AlertLowSpeedEnabled       = $false    # Smart Alert: Download speed drops below threshold (Mbps)
    AlertLowSpeedThresholdMbps = 1.0       # Default: 1 Mbps
    AlertLowSpeedActiveOnly    = $true     # Only alert on low speed when actively transferring (> 50 KB/s)
    AlertDisconnectEnabled     = $false    # Smart Alert: Internet disconnects for N seconds
    AlertDisconnectSeconds     = 30        # Default: 30 seconds
    AlertCooldownSeconds       = 60        # Minimum seconds between repeated alerts per rule
    DoubleClickAction  = 'TaskMgr'         # TaskMgr, Snap, NetworkSettings, Connections
    MiddleClickAction  = 'NetworkSettings' # TaskMgr, Snap, NetworkSettings, Connections
    Opacity            = 1.0               # 1.0, 0.85, 0.70, 0.50
    FontSizePreset     = 'Standard'        # Small, Standard, Large
    DataCapGB          = 0                 # 0 = Disabled (legacy compatibility)
    DataCapValue       = 0                 # Numeric limit (e.g. 500, 200, 1.5)
    DataCapUnit        = 'GB'              # 'MB' or 'GB'
    DataCapPeriod      = 'Monthly'         # Monthly, Daily
    CapWarnPercent     = 80                # 70, 80, 90, 95
    DailyUsageDate     = ''                # 'yyyy-MM-dd'
    DailyRxBytes       = 0L
    DailyTxBytes       = 0L
    MonthlyUsageMonth  = ''                # 'yyyy-MM'
    MonthlyRxBytes     = 0L
    MonthlyTxBytes     = 0L
}

function Load-Config {
    if (Test-Path $configFile) {
        try {
            $json = Get-Content $configFile -Raw | ConvertFrom-Json
            $cfg = $defaultConfig.Clone()
            foreach ($prop in $json.PSObject.Properties) {
                $cfg[$prop.Name] = $prop.Value
            }
            # Ensure proper numeric typing for 64-bit byte counters
            $cfg.DailyRxBytes   = [long]$cfg.DailyRxBytes
            $cfg.DailyTxBytes   = [long]$cfg.DailyTxBytes
            $cfg.MonthlyRxBytes = [long]$cfg.MonthlyRxBytes
            $cfg.MonthlyTxBytes = [long]$cfg.MonthlyTxBytes
            $cfg.DataCapGB      = [double]$cfg.DataCapGB
            if ($null -ne $cfg.DataCapValue) {
                $cfg.DataCapValue = [double]$cfg.DataCapValue
            } else {
                $cfg.DataCapValue = [double]$cfg.DataCapGB
            }
            if (-not $cfg.DataCapUnit) {
                $cfg.DataCapUnit = 'GB'
            }
            $cfg.CapWarnPercent = [int]$cfg.CapWarnPercent
            $cfg.HealthMonitorEnabled = [bool]$cfg.HealthMonitorEnabled
            $cfg.HealthAlertEnabled   = [bool]$cfg.HealthAlertEnabled
            if (-not $cfg.LastPingTarget) { $cfg.LastPingTarget = if ($cfg.PingTarget -and $cfg.PingTarget -notin 'Off','Disabled') { [string]$cfg.PingTarget } else { 'Gateway' } }
            if ($null -ne $cfg.PacketLossMonitoringEnabled) { $cfg.PacketLossMonitoringEnabled = [bool]$cfg.PacketLossMonitoringEnabled } else { $cfg.PacketLossMonitoringEnabled = $true }
            if (-not $cfg.HealthInternetTarget) { $cfg.HealthInternetTarget = 'Auto' }
            if (-not $cfg.HealthDnsHost)        { $cfg.HealthDnsHost = 'dns.msftncsi.com' }
            if ($null -ne $cfg.AlertPingEnabled)           { $cfg.AlertPingEnabled           = [bool]$cfg.AlertPingEnabled }           else { $cfg.AlertPingEnabled           = $false }
            if ($null -ne $cfg.AlertPingThresholdMs)       { $cfg.AlertPingThresholdMs       = [int]$cfg.AlertPingThresholdMs }        else { $cfg.AlertPingThresholdMs       = 150 }
            if ($null -ne $cfg.AlertLossEnabled)           { $cfg.AlertLossEnabled           = [bool]$cfg.AlertLossEnabled }           else { $cfg.AlertLossEnabled           = $false }
            if ($null -ne $cfg.AlertLossThresholdPct)      { $cfg.AlertLossThresholdPct      = [double]$cfg.AlertLossThresholdPct }    else { $cfg.AlertLossThresholdPct      = 5.0 }
            if ($null -ne $cfg.AlertLowSpeedEnabled)       { $cfg.AlertLowSpeedEnabled       = [bool]$cfg.AlertLowSpeedEnabled }       else { $cfg.AlertLowSpeedEnabled       = $false }
            if ($null -ne $cfg.AlertLowSpeedThresholdMbps) { $cfg.AlertLowSpeedThresholdMbps = [double]$cfg.AlertLowSpeedThresholdMbps } else { $cfg.AlertLowSpeedThresholdMbps = 1.0 }
            if ($null -ne $cfg.AlertLowSpeedActiveOnly)    { $cfg.AlertLowSpeedActiveOnly    = [bool]$cfg.AlertLowSpeedActiveOnly }    else { $cfg.AlertLowSpeedActiveOnly    = $true }
            if ($null -ne $cfg.AlertDisconnectEnabled)     { $cfg.AlertDisconnectEnabled     = [bool]$cfg.AlertDisconnectEnabled }     else { $cfg.AlertDisconnectEnabled     = $false }
            if ($null -ne $cfg.AlertDisconnectSeconds)     { $cfg.AlertDisconnectSeconds     = [int]$cfg.AlertDisconnectSeconds }      else { $cfg.AlertDisconnectSeconds     = 30 }
            if ($null -ne $cfg.AlertCooldownSeconds)       { $cfg.AlertCooldownSeconds       = [int]$cfg.AlertCooldownSeconds }        else { $cfg.AlertCooldownSeconds       = 60 }
            if ($null -ne $cfg.AutoHideFullscreen) { $cfg.AutoHideFullscreen = [bool]$cfg.AutoHideFullscreen } else { $cfg.AutoHideFullscreen = $true }
            if ($null -ne $cfg.AutoDockToTray)     { $cfg.AutoDockToTray     = [bool]$cfg.AutoDockToTray }     else { $cfg.AutoDockToTray     = $false }
            if ($null -ne $cfg.ClickThrough)       { $cfg.ClickThrough       = [bool]$cfg.ClickThrough }       else { $cfg.ClickThrough       = $false }
            if ($null -ne $cfg.ShowTrayIcon)       { $cfg.ShowTrayIcon       = [bool]$cfg.ShowTrayIcon }       else { $cfg.ShowTrayIcon       = $false }
            if ($null -ne $cfg.ShowTaskbarWidget)  { $cfg.ShowTaskbarWidget  = [bool]$cfg.ShowTaskbarWidget }  else { $cfg.ShowTaskbarWidget  = $true }
            if ($null -ne $cfg.ShowMiniDashboard)  { $cfg.ShowMiniDashboard  = [bool]$cfg.ShowMiniDashboard }  else { $cfg.ShowMiniDashboard  = $false }
            if (-not $cfg.DashboardTheme)          { $cfg.DashboardTheme     = 'System' }
            if (-not $cfg.LastDashboardPage)       { $cfg.LastDashboardPage  = 'Overview' }
            if ($null -ne $cfg.DashboardWidth -and [double]$cfg.DashboardWidth -ge 900)  { $cfg.DashboardWidth  = [double]$cfg.DashboardWidth }  else { $cfg.DashboardWidth  = 1040.0 }
            if ($null -ne $cfg.DashboardHeight -and [double]$cfg.DashboardHeight -ge 580) { $cfg.DashboardHeight = [double]$cfg.DashboardHeight } else { $cfg.DashboardHeight = 700.0 }
            if ($null -ne $cfg.DashboardLeft)      { $cfg.DashboardLeft      = [double]$cfg.DashboardLeft } else { $cfg.DashboardLeft = -1.0 }
            if ($null -ne $cfg.DashboardTop)       { $cfg.DashboardTop       = [double]$cfg.DashboardTop }  else { $cfg.DashboardTop  = -1.0 }
            if ($null -ne $cfg.SidebarCollapsed)   { $cfg.SidebarCollapsed   = [bool]$cfg.SidebarCollapsed } else { $cfg.SidebarCollapsed = $false }
            if ($null -ne $cfg.ShowSpeedBar)       { $cfg.ShowSpeedBar       = [bool]$cfg.ShowSpeedBar }       else { $cfg.ShowSpeedBar = $false }
            if ($null -ne $cfg.IspPlanMbps -and [double]$cfg.IspPlanMbps -gt 0) { $cfg.IspPlanMbps = [double]$cfg.IspPlanMbps } else { $cfg.IspPlanMbps = 100.0 }
            if ($null -ne $cfg.GlobalHotkeysEnabled) { $cfg.GlobalHotkeysEnabled = [bool]$cfg.GlobalHotkeysEnabled } else { $cfg.GlobalHotkeysEnabled = $false }
            # Safety guard: never allow both taskbar widget hidden AND tray icon hidden, or click-through without tray icon
            if ($cfg.ClickThrough -and -not $cfg.ShowTrayIcon) { $cfg.ShowTrayIcon = $true }
            if (-not $cfg.ShowTaskbarWidget -and -not $cfg.ShowTrayIcon) { $cfg.ShowTaskbarWidget = $true }
            if (-not $cfg.PinnedMonitor)        { $cfg.PinnedMonitor = '' }
            if (-not $cfg.LastMonitor)          { $cfg.LastMonitor = '' }
            # Convert MonitorPositions PSCustomObject from JSON back to mutable hashtable
            $monMap = @{}
            if ($cfg.MonitorPositions -is [hashtable]) {
                $monMap = $cfg.MonitorPositions
            } elseif ($null -ne $cfg.MonitorPositions) {
                foreach ($mp in $cfg.MonitorPositions.PSObject.Properties) {
                    if ($null -ne $mp.Value) {
                        $monMap[$mp.Name] = @{
                            OffsetRight  = [double]$mp.Value.OffsetRight
                            OffsetBottom = [double]$mp.Value.OffsetBottom
                        }
                    }
                }
            }
            $cfg.MonitorPositions = $monMap
            return $cfg
        } catch { }
    }
    return $defaultConfig.Clone()
}

$script:Config = Load-Config

function Save-Config {
    try {
        $script:Config | ConvertTo-Json -Depth 4 | Set-Content $configFile -Force
    } catch { }
}

# ------------------------------------------------------------------------------
# 2b. Per-App Usage History Persistence & Attribution Engine
# ------------------------------------------------------------------------------
$appUsageFile = Join-Path $configDir 'app_usage.json'

$script:FriendlyAppNames = @{
    'msedge.exe'              = 'Microsoft Edge'
    'chrome.exe'              = 'Google Chrome'
    'firefox.exe'             = 'Mozilla Firefox'
    'brave.exe'               = 'Brave Browser'
    'opera.exe'               = 'Opera'
    'vivaldi.exe'             = 'Vivaldi'
    'samsunginternet.exe'     = 'Samsung Internet'
    'svchost.exe'             = 'Windows Services'
    'onedrive.exe'            = 'OneDrive'
    'steam.exe'               = 'Steam'
    'steamwebhelper.exe'      = 'Steam'
    'discord.exe'             = 'Discord'
    'spotify.exe'             = 'Spotify'
    'teams.exe'               = 'Microsoft Teams'
    'ms-teams.exe'            = 'Microsoft Teams'
    'code.exe'                = 'VS Code'
    'qbittorrent.exe'         = 'qBittorrent'
    'utorrent.exe'            = 'uTorrent'
    'epicgameslauncher.exe'   = 'Epic Games'
    'whatsapp.exe'            = 'WhatsApp'
    'telegram.exe'            = 'Telegram'
    'slack.exe'               = 'Slack'
    'zoom.exe'                = 'Zoom'
    'dropbox.exe'             = 'Dropbox'
    'googledrivefs.exe'       = 'Google Drive'
    'phoneexperiencehost.exe' = 'Phone Link'
    'outlook.exe'             = 'Outlook'
    'olk.exe'                 = 'Outlook'
    'node.exe'                = 'Node.js'
    'python.exe'              = 'Python'
    'powershell.exe'          = 'PowerShell'
    'pwsh.exe'                = 'PowerShell'
    'curl.exe'                = 'cURL'
    'git.exe'                 = 'Git'
    'git-remote-https.exe'    = 'Git'
    'winget.exe'              = 'WinGet'
    'searchhost.exe'          = 'Windows Search'
    'widgets.exe'             = 'Windows Widgets'
    '_system'                 = 'System / Other'
}

function Get-FriendlyAppName([string]$exeName) {
    if ([string]::IsNullOrWhiteSpace($exeName)) { return 'System / Other' }
    $k = $exeName.Trim().ToLower()
    if ($script:FriendlyAppNames.ContainsKey($k)) {
        return $script:FriendlyAppNames[$k]
    }
    $clean = $exeName.Trim()
    if ($clean.Length -gt 1) {
        return ($clean.Substring(0, 1).ToUpper() + $clean.Substring(1))
    }
    return $clean
}

function New-EmptyAppUsageStore {
    return @{
        DailyDate    = [DateTime]::Now.ToString('yyyy-MM-dd')
        MonthlyMonth = [DateTime]::Now.ToString('yyyy-MM')
        Daily        = @{}
        Monthly      = @{}
        DailyArchive = @{}
    }
}

function Convert-PsObjToAppMap($psObj) {
    $map = @{}
    if ($null -eq $psObj) { return $map }
    foreach ($p in $psObj.PSObject.Properties) {
        $v = $p.Value
        if ($null -ne $v) {
            $exe = if ($v.Exe) { [string]$v.Exe } else { [string]$p.Name }
            $name = if ($v.Name) { [string]$v.Name } else { Get-FriendlyAppName $exe }
            $map[$p.Name.ToLower()] = @{
                Name = $name
                Exe  = $exe
                Rx   = [long]$v.Rx
                Tx   = [long]$v.Tx
            }
        }
    }
    return $map
}

function Load-AppUsage {
    $store = New-EmptyAppUsageStore
    if (Test-Path $appUsageFile) {
        try {
            $json = Get-Content $appUsageFile -Raw | ConvertFrom-Json
            if ($json.DailyDate)    { $store.DailyDate    = [string]$json.DailyDate }
            if ($json.MonthlyMonth) { $store.MonthlyMonth = [string]$json.MonthlyMonth }
            if ($json.Daily)        { $store.Daily        = Convert-PsObjToAppMap $json.Daily }
            if ($json.Monthly)      { $store.Monthly      = Convert-PsObjToAppMap $json.Monthly }
            if ($json.DailyArchive) {
                $arch = @{}
                foreach ($dp in $json.DailyArchive.PSObject.Properties) {
                    $dv = $dp.Value
                    if ($null -ne $dv) {
                        $arch[$dp.Name] = @{
                            TotalRx = [long]$dv.TotalRx
                            TotalTx = [long]$dv.TotalTx
                            Apps    = Convert-PsObjToAppMap $dv.Apps
                        }
                    }
                }
                $store.DailyArchive = $arch
            }
        } catch { }
    }
    return $store
}

$script:AppUsage      = Load-AppUsage
$script:appUsageDirty = $false

function Archive-CurrentDailyAppUsage([string]$oldDate) {
    if ([string]::IsNullOrWhiteSpace($oldDate)) { return }
    if ($script:AppUsage.Daily.Count -eq 0) { return }
    $totRx = 0L; $totTx = 0L
    $topApps = @{}
    $sorted = $script:AppUsage.Daily.GetEnumerator() |
        Sort-Object { $_.Value.Rx + $_.Value.Tx } -Descending |
        Select-Object -First 25
    foreach ($kv in $sorted) {
        $totRx += [long]$kv.Value.Rx
        $totTx += [long]$kv.Value.Tx
        $topApps[$kv.Key] = @{
            Name = $kv.Value.Name
            Exe  = $kv.Value.Exe
            Rx   = [long]$kv.Value.Rx
            Tx   = [long]$kv.Value.Tx
        }
    }
    if (($totRx + $totTx) -gt 0) {
        $script:AppUsage.DailyArchive[$oldDate] = @{
            TotalRx = $totRx
            TotalTx = $totTx
            Apps    = $topApps
        }
    }
    # Prune archive to last 31 days
    $keys = @($script:AppUsage.DailyArchive.Keys | Sort-Object -Descending)
    if ($keys.Count -gt 31) {
        for ($i = 31; $i -lt $keys.Count; $i++) {
            $script:AppUsage.DailyArchive.Remove($keys[$i])
        }
    }
}

function Ensure-AppUsageRollover {
    $todayNow = [DateTime]::Now.ToString('yyyy-MM-dd')
    $monthNow = [DateTime]::Now.ToString('yyyy-MM')
    if ($script:AppUsage.DailyDate -ne $todayNow) {
        Archive-CurrentDailyAppUsage $script:AppUsage.DailyDate
        $script:AppUsage.DailyDate = $todayNow
        $script:AppUsage.Daily     = @{}
        $script:appUsageDirty      = $true
    }
    if ($script:AppUsage.MonthlyMonth -ne $monthNow) {
        $script:AppUsage.MonthlyMonth = $monthNow
        $script:AppUsage.Monthly      = @{}
        $script:appUsageDirty         = $true
    }
}

Ensure-AppUsageRollover

function Save-AppUsage {
    try {
        Ensure-AppUsageRollover
        $script:AppUsage | ConvertTo-Json -Depth 5 | Set-Content $appUsageFile -Force
        $script:appUsageDirty = $false
    } catch { }
}

function Add-AppUsageBytes([string]$exeKey, [string]$displayName, [string]$exeRaw, [long]$rxBytes, [long]$txBytes) {
    if ($rxBytes -le 0 -and $txBytes -le 0) { return }
    Ensure-AppUsageRollover

    if (-not $script:AppUsage.Daily.ContainsKey($exeKey)) {
        $script:AppUsage.Daily[$exeKey] = @{ Name = $displayName; Exe = $exeRaw; Rx = 0L; Tx = 0L }
    }
    $script:AppUsage.Daily[$exeKey].Rx += $rxBytes
    $script:AppUsage.Daily[$exeKey].Tx += $txBytes

    if (-not $script:AppUsage.Monthly.ContainsKey($exeKey)) {
        $script:AppUsage.Monthly[$exeKey] = @{ Name = $displayName; Exe = $exeRaw; Rx = 0L; Tx = 0L }
    }
    $script:AppUsage.Monthly[$exeKey].Rx += $rxBytes
    $script:AppUsage.Monthly[$exeKey].Tx += $txBytes

    $script:appUsageDirty = $true
}

function Get-AppUsageSortedList([hashtable]$appMap, [string]$sortBy = 'Total') {
    $list = @()
    if (-not $appMap -or $appMap.Count -eq 0) { return $list }
    $grandTotal = 0L
    foreach ($kv in $appMap.GetEnumerator()) {
        $grandTotal += ([long]$kv.Value.Rx + [long]$kv.Value.Tx)
    }
    foreach ($kv in $appMap.GetEnumerator()) {
        $rx  = [long]$kv.Value.Rx
        $tx  = [long]$kv.Value.Tx
        $tot = $rx + $tx
        if ($tot -le 0) { continue }
        $pct = if ($grandTotal -gt 0) { ($tot / [double]$grandTotal) * 100.0 } else { 0.0 }
        $list += [PSCustomObject]@{
            Key   = $kv.Key
            Name  = [string]$kv.Value.Name
            Exe   = [string]$kv.Value.Exe
            Rx    = $rx
            Tx    = $tx
            Total = $tot
            Pct   = $pct
        }
    }
    switch ($sortBy) {
        'Download' { return @($list | Sort-Object Rx -Descending) }
        'Upload'   { return @($list | Sort-Object Tx -Descending) }
        default    { return @($list | Sort-Object Total -Descending) }
    }
}

# Per-App Background Attribution State
$script:appWindowRx      = 0L
$script:appWindowTx      = 0L
$script:prevProcIo       = @{}
$script:procIoSeeded     = $false
$script:appSnapTask      = $null
$script:appSnapPendingRx = 0L
$script:appSnapPendingTx = 0L
$script:appHistoryWindow = $null
$script:appHistoryRefreshAction = $null

function Start-AppUsageSnapshot {
    if ($null -ne $script:appSnapTask) { return }
    if ($script:procIoSeeded -and $script:appWindowRx -le 0 -and $script:appWindowTx -le 0) { return }

    $script:appSnapPendingRx = $script:appWindowRx
    $script:appSnapPendingTx = $script:appWindowTx
    $script:appWindowRx      = 0L
    $script:appWindowTx      = 0L

    try {
        $script:appSnapTask = [Win32]::SnapshotNetworkProcessesAsync()
    } catch {
        $script:appSnapTask = $null
    }
}

function Check-AppUsageSnapshot {
    if ($null -eq $script:appSnapTask -or -not $script:appSnapTask.IsCompleted) { return }

    $wRx = $script:appSnapPendingRx
    $wTx = $script:appSnapPendingTx
    $script:appSnapPendingRx = 0L
    $script:appSnapPendingTx = 0L

    $snaps = $null
    try {
        if (-not $script:appSnapTask.IsFaulted -and -not $script:appSnapTask.IsCanceled) {
            $snaps = $script:appSnapTask.Result
        }
    } catch { }
    finally {
        $script:appSnapTask = $null
    }

    if ($null -eq $snaps) { return }

    $newProcIo = @{}
    $appDeltas = @{}

    foreach ($s in $snaps) {
        $pidKey = [int]$s.Pid
        $rawName = [string]$s.Name
        $exeLower = $rawName.ToLower()
        $newProcIo[$pidKey] = @{
            Name       = $exeLower
            ReadBytes  = [long]$s.ReadBytes
            WriteBytes = [long]$s.WriteBytes
        }

        if ($script:procIoSeeded -and $script:prevProcIo.ContainsKey($pidKey)) {
            $prev = $script:prevProcIo[$pidKey]
            if ($prev.Name -eq $exeLower) {
                $dRead  = [Math]::Max(0L, ([long]$s.ReadBytes - [long]$prev.ReadBytes))
                $dWrite = [Math]::Max(0L, ([long]$s.WriteBytes - [long]$prev.WriteBytes))
                if ($dRead -gt 0 -or $dWrite -gt 0) {
                    $friendly = Get-FriendlyAppName $rawName
                    # Group helper processes that map to the same friendly app (e.g. steamwebhelper + steam -> steam.exe)
                    $groupKey = $friendly.ToLower()
                    if (-not $appDeltas.ContainsKey($groupKey)) {
                        $appDeltas[$groupKey] = @{
                            Key    = $groupKey
                            Name   = $friendly
                            Exe    = $rawName
                            dRead  = 0L
                            dWrite = 0L
                        }
                    }
                    $appDeltas[$groupKey].dRead  += $dRead
                    $appDeltas[$groupKey].dWrite += $dWrite
                }
            }
        }
    }

    $script:prevProcIo = $newProcIo

    if (-not $script:procIoSeeded) {
        $script:procIoSeeded = $true
        return
    }

    if ($wRx -le 0 -and $wTx -le 0) { return }

    if ($appDeltas.Count -eq 0) {
        Add-AppUsageBytes '_system' 'System / Other' 'System' $wRx $wTx
        return
    }

    $sumRead  = 0.0
    $sumWrite = 0.0
    $sumBoth  = 0.0
    foreach ($a in $appDeltas.Values) {
        $sumRead  += [double]$a.dRead
        $sumWrite += [double]$a.dWrite
        $sumBoth  += [double]($a.dRead + $a.dWrite)
    }

    $allocRx = 0L
    $allocTx = 0L
    foreach ($a in $appDeltas.Values) {
        $rxShare = 0L
        if ($wRx -gt 0) {
            if ($sumRead -gt 0) {
                $rxShare = [long][Math]::Round($wRx * ([double]$a.dRead / $sumRead))
            } elseif ($sumBoth -gt 0) {
                $rxShare = [long][Math]::Round($wRx * ([double]($a.dRead + $a.dWrite) / $sumBoth))
            }
        }
        $txShare = 0L
        if ($wTx -gt 0) {
            if ($sumWrite -gt 0) {
                $txShare = [long][Math]::Round($wTx * ([double]$a.dWrite / $sumWrite))
            } elseif ($sumBoth -gt 0) {
                $txShare = [long][Math]::Round($wTx * ([double]($a.dRead + $a.dWrite) / $sumBoth))
            }
        }
        if ($rxShare -gt 0 -or $txShare -gt 0) {
            Add-AppUsageBytes $a.Key $a.Name $a.Exe $rxShare $txShare
            $allocRx += $rxShare
            $allocTx += $txShare
        }
    }

    # Reconcile any small rounding remainder to the top active app in this window
    $remRx = [Math]::Max(0L, $wRx - $allocRx)
    $remTx = [Math]::Max(0L, $wTx - $allocTx)
    if ($remRx -gt 0 -or $remTx -gt 0) {
        $topApp = $appDeltas.Values | Sort-Object { $_.dRead + $_.dWrite } -Descending | Select-Object -First 1
        if ($topApp) {
            Add-AppUsageBytes $topApp.Key $topApp.Name $topApp.Exe $remRx $remTx
        }
    }
}

function Export-AppUsageCsv([string]$period = 'Monthly') {
    try {
        Ensure-AppUsageRollover
        $dlg = New-Object System.Windows.Forms.SaveFileDialog
        $dlg.Title  = "Export Per-App Network Usage ($period)"
        $dlg.Filter = "CSV Files (*.csv)|*.csv|All Files (*.*)|*.*"
        $stamp = if ($period -eq 'Daily') { $script:AppUsage.DailyDate } else { $script:AppUsage.MonthlyMonth }
        $dlg.FileName = "NetSpeed_AppUsage_${period}_${stamp}.csv"

        if ($dlg.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
            $map = if ($period -eq 'Daily') { $script:AppUsage.Daily } else { $script:AppUsage.Monthly }
            $rows = Get-AppUsageSortedList $map 'Total'
            $csvLines = New-Object 'System.Collections.Generic.List[string]'
            $csvLines.Add("Period,DateOrMonth,Source,Application,Executable,DownloadBytes,UploadBytes,TotalBytes,Download,Upload,Total,SharePercent")
            foreach ($r in $rows) {
                $safeName = '"' + ($r.Name -replace '"', '""') + '"'
                $safeExe  = '"' + ($r.Exe  -replace '"', '""') + '"'
                $csvLines.Add(("{0},{1},EstimatedPerApp,{2},{3},{4},{5},{6},{7},{8},{9},{10:0.0}%" -f `
                    $period, $stamp, $safeName, $safeExe, $r.Rx, $r.Tx, $r.Total, `
                    (Format-DataSize $r.Rx), (Format-DataSize $r.Tx), (Format-DataSize $r.Total), $r.Pct))
            }
            $csvLines | Set-Content -Path $dlg.FileName -Encoding UTF8 -Force
            [System.Windows.MessageBox]::Show("Exported $($rows.Count) applications to:`n$($dlg.FileName)", "NetSpeedTaskbar - Export Complete", [System.Windows.MessageBoxButton]::OK, [System.Windows.MessageBoxImage]::Information) | Out-Null
        }
    } catch { }
}

function Get-DataCapBytes {
    $val = if ($script:Config.DataCapValue -gt 0) { [double]$script:Config.DataCapValue } else { [double]$script:Config.DataCapGB }
    if ($val -le 0) { return 0.0 }
    $unit = if ($script:Config.DataCapUnit) { [string]$script:Config.DataCapUnit } else { 'GB' }
    if ($unit -eq 'MB') { return ($val * 1MB) }
    return ($val * 1GB)
}

function Get-DataCapDisplay {
    $val = if ($script:Config.DataCapValue -gt 0) { [double]$script:Config.DataCapValue } else { [double]$script:Config.DataCapGB }
    if ($val -le 0) { return 'Disabled' }
    $unit = if ($script:Config.DataCapUnit) { [string]$script:Config.DataCapUnit } else { 'GB' }
    return ("{0:0.##} {1}" -f $val, $unit)
}

function Set-DataCapSetting([double]$value, [string]$unit) {
    $script:Config.DataCapValue = $value
    $script:Config.DataCapUnit  = if ($unit) { $unit.ToUpper() } else { 'GB' }
    if ($script:Config.DataCapUnit -eq 'MB') {
        $script:Config.DataCapGB = [Math]::Round($value / 1024.0, 4)
    } else {
        $script:Config.DataCapGB = $value
    }
    $script:alertWarnTriggered     = $false
    $script:alertExceededTriggered = $false
    Save-Config
    Check-DataCapAlert
}

# ------------------------------------------------------------------------------
# 3. Themes Definition (Windows 11 Palettes)
# ------------------------------------------------------------------------------
$Themes = @{
    'Fluent' = @{
        DownColor = '#38E1B0'  # Windows 11 Mint / Seafoam
        UpColor   = '#FFA447'  # Windows 11 Warm Amber
        ValColor  = '#FFFFFF'  # Crisp White
        UnitColor = '#B2C4D4'  # Soft Slate
    }
    'FluentLight' = @{
        DownColor = '#00875A'  # High-Contrast Forest Emerald
        UpColor   = '#D9531E'  # High-Contrast Burnt Orange
        ValColor  = '#1A1A1A'  # Deep Charcoal / Black
        UnitColor = '#475569'  # Slate Gray
    }
    'BluePurple' = @{
        DownColor = '#60CDFF'  # Windows 11 Fluent Blue
        UpColor   = '#D177FF'  # Fluent Purple
        ValColor  = '#FFFFFF'
        UnitColor = '#B2C4D4'
    }
    'White' = @{
        DownColor = '#E0E0E0'  # Minimal White
        UpColor   = '#B0B0B0'  # Silver
        ValColor  = '#FFFFFF'
        UnitColor = '#90A0B0'
    }
    'Cyber' = @{
        DownColor = '#00FFB2'  # Electric Mint
        UpColor   = '#FF3377'  # Neon Pink
        ValColor  = '#FFFFFF'
        UnitColor = '#A4C0E0'
    }
}

# ------------------------------------------------------------------------------
# 4. WPF XAML UI (Clean, Zero-Background, Windows 11 Fluent Aesthetic)
# ------------------------------------------------------------------------------
$xaml = @"
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="NetSpeedTaskbar"
        Width="104" Height="42"
        WindowStyle="None"
        AllowsTransparency="True"
        Background="Transparent"
        Topmost="True"
        ShowInTaskbar="False"
        ShowActivated="False"
        Focusable="False"
        ResizeMode="NoResize">
    
    <Window.Resources>
        <!-- Windows 11 Dark Fluent Brushes -->
        <SolidColorBrush x:Key="MenuBgBrush" Color="#F21E1E1E"/>
        <SolidColorBrush x:Key="MenuBorderBrush" Color="#2EFFFFFF"/>
        <SolidColorBrush x:Key="MenuFgBrush" Color="#F2F2F2"/>
        <SolidColorBrush x:Key="MenuHoverBrush" Color="#1EFFFFFF"/>
        <SolidColorBrush x:Key="MenuDisabledBrush" Color="#55FFFFFF"/>

        <!-- Windows 11 Context Menu Dark Style -->
        <Style TargetType="ContextMenu">
            <Setter Property="Background" Value="{StaticResource MenuBgBrush}"/>
            <Setter Property="Foreground" Value="{StaticResource MenuFgBrush}"/>
            <Setter Property="BorderBrush" Value="{StaticResource MenuBorderBrush}"/>
            <Setter Property="BorderThickness" Value="1"/>
            <Setter Property="FontFamily" Value="Segoe UI Variable Text, Segoe UI"/>
            <Setter Property="FontSize" Value="12"/>
            <Setter Property="Padding" Value="4"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="ContextMenu">
                        <Border Background="{TemplateBinding Background}"
                                BorderBrush="{TemplateBinding BorderBrush}"
                                BorderThickness="{TemplateBinding BorderThickness}"
                                CornerRadius="8"
                                Padding="{TemplateBinding Padding}">
                            <Border.Effect>
                                <DropShadowEffect BlurRadius="14" Direction="270" ShadowDepth="4" Color="#000000" Opacity="0.7"/>
                            </Border.Effect>
                            <StackPanel IsItemsHost="True" KeyboardNavigation.DirectionalNavigation="Cycle"/>
                        </Border>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>

        <!-- Windows 11 Dark MenuItem Style with Dark Submenu Popups -->
        <Style TargetType="MenuItem">
            <Setter Property="Background" Value="Transparent"/>
            <Setter Property="Foreground" Value="{StaticResource MenuFgBrush}"/>
            <Setter Property="FontFamily" Value="Segoe UI Variable Text, Segoe UI"/>
            <Setter Property="FontSize" Value="12"/>
            <Setter Property="Padding" Value="8,5"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="MenuItem">
                        <Grid>
                            <Border Name="ItemBorder" Background="{TemplateBinding Background}" CornerRadius="4" Padding="{TemplateBinding Padding}" Margin="1">
                                <Grid>
                                    <Grid.ColumnDefinitions>
                                        <ColumnDefinition Width="18"/>
                                        <ColumnDefinition Width="*"/>
                                        <ColumnDefinition Width="16"/>
                                    </Grid.ColumnDefinitions>
                                    <!-- Checkmark Glyph -->
                                    <Path Name="CheckGlyph" Grid.Column="0" Data="M 2 5.5 L 5 8.5 L 10 2.5"
                                          Stroke="#38E1B0" StrokeThickness="1.8" StrokeStartLineCap="Round" StrokeEndLineCap="Round"
                                          VerticalAlignment="Center" HorizontalAlignment="Left" Visibility="Collapsed"/>
                                    <!-- Header Text -->
                                    <ContentPresenter Grid.Column="1" ContentSource="Header" RecognizesAccessKey="True" VerticalAlignment="Center" Margin="2,0,8,0"/>
                                    <!-- Submenu Arrow -->
                                    <Path Name="SubmenuArrow" Grid.Column="2" Data="M 1 1 L 5 5 L 1 9"
                                          Stroke="#8FA3B8" StrokeThickness="1.5" StrokeStartLineCap="Round" StrokeEndLineCap="Round"
                                          VerticalAlignment="Center" HorizontalAlignment="Right" Visibility="Collapsed"/>
                                </Grid>
                            </Border>
                            <!-- Submenu Popup (DARK THEME) -->
                            <Popup Name="SubMenuPopup" AllowsTransparency="True" Placement="Right" VerticalOffset="-4" HorizontalOffset="2"
                                   IsOpen="{Binding Path=IsSubmenuOpen, RelativeSource={RelativeSource TemplatedParent}}" Focusable="False">
                                <Border Background="{StaticResource MenuBgBrush}"
                                        BorderBrush="{StaticResource MenuBorderBrush}"
                                        BorderThickness="1"
                                        CornerRadius="8"
                                        Padding="4">
                                    <Border.Effect>
                                        <DropShadowEffect BlurRadius="14" Direction="270" ShadowDepth="4" Color="#000000" Opacity="0.7"/>
                                    </Border.Effect>
                                    <StackPanel IsItemsHost="True" KeyboardNavigation.DirectionalNavigation="Cycle"/>
                                </Border>
                            </Popup>
                        </Grid>
                        <ControlTemplate.Triggers>
                            <Trigger Property="IsHighlighted" Value="True">
                                <Setter TargetName="ItemBorder" Property="Background" Value="{StaticResource MenuHoverBrush}"/>
                            </Trigger>
                            <Trigger Property="IsChecked" Value="True">
                                <Setter TargetName="CheckGlyph" Property="Visibility" Value="Visible"/>
                            </Trigger>
                            <Trigger Property="HasItems" Value="True">
                                <Setter TargetName="SubmenuArrow" Property="Visibility" Value="Visible"/>
                            </Trigger>
                            <Trigger Property="IsEnabled" Value="False">
                                <Setter Property="Foreground" Value="{StaticResource MenuDisabledBrush}"/>
                            </Trigger>
                        </ControlTemplate.Triggers>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>

        <Style TargetType="Separator">
            <Setter Property="Background" Value="{StaticResource MenuBorderBrush}"/>
            <Setter Property="Margin" Value="6,4"/>
            <Setter Property="Height" Value="1"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="Separator">
                        <Rectangle Fill="{TemplateBinding Background}" Height="1" Margin="{TemplateBinding Margin}"/>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>

        <!-- Windows 11 Fluent Dark ToolTip Style -->
        <Style TargetType="ToolTip">
            <Setter Property="Background" Value="#F0181818"/>
            <Setter Property="Foreground" Value="#FFFFFF"/>
            <Setter Property="BorderBrush" Value="#33FFFFFF"/>
            <Setter Property="BorderThickness" Value="1"/>
            <Setter Property="FontFamily" Value="Segoe UI Variable Text, Segoe UI"/>
            <Setter Property="FontSize" Value="11"/>
            <Setter Property="Padding" Value="10,8"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="ToolTip">
                        <Border Background="{TemplateBinding Background}"
                                BorderBrush="{TemplateBinding BorderBrush}"
                                BorderThickness="{TemplateBinding BorderThickness}"
                                CornerRadius="8"
                                Padding="{TemplateBinding Padding}">
                            <Border.Effect>
                                <DropShadowEffect BlurRadius="12" Direction="270" ShadowDepth="4" Color="#000000" Opacity="0.6"/>
                            </Border.Effect>
                            <ContentPresenter/>
                        </Border>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>
    </Window.Resources>

    <!-- Outer Interactive Border (Transparent, subtle rounded hover pill) -->
    <Border Name="WidgetContainer"
            Background="#01000000"
            CornerRadius="6"
            Padding="6,2"
            Cursor="Hand"
            SnapsToDevicePixels="True"
            ToolTipService.InitialShowDelay="150"
            ToolTipService.ShowDuration="30000">
        
        <Border.ToolTip>
            <ToolTip Name="WidgetToolTip">
                <StackPanel Width="232">
                    <!-- Header: Active Adapter & Ping Latency / Failure Badge -->
                    <Grid Margin="0,0,0,5">
                        <Grid.ColumnDefinitions>
                            <ColumnDefinition Width="*"/>
                            <ColumnDefinition Width="Auto"/>
                        </Grid.ColumnDefinitions>
                        <TextBlock Name="TipAdapterName" Grid.Column="0" Text="Checking..." FontWeight="SemiBold" FontSize="11" Foreground="#FFFFFF" TextTrimming="CharacterEllipsis" Margin="0,0,6,0"/>
                        <StackPanel Grid.Column="1" Orientation="Horizontal" VerticalAlignment="Center">
                            <Ellipse Name="TipPingDot" Width="6" Height="6" Fill="#808080" Margin="0,1,4,0"/>
                            <TextBlock Name="TipPingText" Text="-- ms" FontSize="10" Foreground="#A0B4C8"/>
                        </StackPanel>
                    </Grid>

                    <!-- IP and Gateway Info -->
                    <Grid Margin="0,0,0,5">
                        <Grid.ColumnDefinitions>
                            <ColumnDefinition Width="Auto"/>
                            <ColumnDefinition Width="*"/>
                        </Grid.ColumnDefinitions>
                        <TextBlock Text="IP / Gateway:" FontSize="10" Foreground="#8FA3B8"/>
                        <TextBlock Name="TipIpGateway" Grid.Column="1" HorizontalAlignment="Right" Text="-- / --" FontSize="10" Foreground="#D0E0F0"/>
                    </Grid>

                    <!-- Wi-Fi Details (Signal, Link Speed, Band & Channel via Windows WLAN API) -->
                    <StackPanel Name="TipWifiSection" Visibility="Collapsed" Margin="0,0,0,5">
                        <Rectangle Height="1" Fill="#20FFFFFF" Margin="0,0,0,4"/>
                        <Grid Margin="0,1">
                            <Grid.ColumnDefinitions>
                                <ColumnDefinition Width="Auto"/>
                                <ColumnDefinition Width="*"/>
                            </Grid.ColumnDefinitions>
                            <TextBlock Text="Wi-Fi Signal:" FontSize="9.5" Foreground="#8FA3B8"/>
                            <StackPanel Grid.Column="1" Orientation="Horizontal" HorizontalAlignment="Right" VerticalAlignment="Center">
                                <Ellipse Name="TipWifiSignalDot" Width="5" Height="5" Fill="#38E1B0" VerticalAlignment="Center" Margin="0,1,4,0"/>
                                <TextBlock Name="TipWifiSignal" Text="--%" FontSize="9.5" FontWeight="SemiBold" Foreground="#D0E0F0"/>
                            </StackPanel>
                        </Grid>
                        <Grid Margin="0,1">
                            <Grid.ColumnDefinitions>
                                <ColumnDefinition Width="Auto"/>
                                <ColumnDefinition Width="*"/>
                            </Grid.ColumnDefinitions>
                            <TextBlock Text="Link Speed:" FontSize="9.5" Foreground="#8FA3B8"/>
                            <TextBlock Name="TipWifiLinkSpeed" Grid.Column="1" HorizontalAlignment="Right" Text="-- Mbps" FontSize="9.5" Foreground="#D0E0F0"/>
                        </Grid>
                        <Grid Margin="0,1">
                            <Grid.ColumnDefinitions>
                                <ColumnDefinition Width="Auto"/>
                                <ColumnDefinition Width="*"/>
                            </Grid.ColumnDefinitions>
                            <TextBlock Text="Band / Ch:" FontSize="9.5" Foreground="#8FA3B8"/>
                            <TextBlock Name="TipWifiBandChannel" Grid.Column="1" HorizontalAlignment="Right" Text="--" FontSize="9.5" Foreground="#D0E0F0"/>
                        </Grid>
                    </StackPanel>

                    <Rectangle Height="1" Fill="#20FFFFFF" Margin="0,0,0,5"/>

                    <!-- Connection Quality Score (0-100 Colored Badge) -->
                    <StackPanel Name="TipQualitySection" Margin="0,0,0,5">
                        <Grid Margin="0,1">
                            <Grid.ColumnDefinitions>
                                <ColumnDefinition Width="Auto"/>
                                <ColumnDefinition Width="*"/>
                            </Grid.ColumnDefinitions>
                            <TextBlock Text="Quality Score:" FontSize="10" Foreground="#8FA3B8" VerticalAlignment="Center"/>
                            <Border Name="TipQualityBadge" Grid.Column="1" HorizontalAlignment="Right"
                                    Background="#26808080" BorderBrush="#66808080" BorderThickness="1"
                                    CornerRadius="9" Padding="7,1">
                                <TextBlock Name="TipQualityText" Text="-- Â· Checking" FontSize="9.5" FontWeight="SemiBold" Foreground="#A0B4C8" Typography.NumeralAlignment="Tabular"/>
                            </Border>
                        </Grid>
                        <TextBlock Name="TipQualityMeta" Text="Jitter: -- Â· Loss: --" FontSize="9" Foreground="#6C7F94" HorizontalAlignment="Right" Margin="0,1,0,0"/>
                        <Rectangle Height="1" Fill="#20FFFFFF" Margin="0,4,0,0"/>
                    </StackPanel>

                    <!-- Internet Health Monitor (3-Layer Check: Gateway, Internet, DNS) -->
                    <StackPanel Name="TipHealthSection" Margin="0,0,0,5">
                        <Grid Margin="0,1">
                            <Grid.ColumnDefinitions>
                                <ColumnDefinition Width="Auto"/>
                                <ColumnDefinition Width="*"/>
                            </Grid.ColumnDefinitions>
                            <TextBlock Text="Health:" FontSize="10" Foreground="#8FA3B8"/>
                            <TextBlock Name="TipHealthSummary" Grid.Column="1" HorizontalAlignment="Right" Text="Checking..." FontSize="10" FontWeight="SemiBold" Foreground="#A0B4C8" TextTrimming="CharacterEllipsis" Margin="6,0,0,0"/>
                        </Grid>
                        <!-- Layer 1: Gateway Connectivity -->
                        <Grid Margin="6,1,0,0">
                            <Grid.ColumnDefinitions>
                                <ColumnDefinition Width="Auto"/>
                                <ColumnDefinition Width="Auto"/>
                                <ColumnDefinition Width="*"/>
                            </Grid.ColumnDefinitions>
                            <Ellipse Name="TipHealthGwDot" Grid.Column="0" Width="5" Height="5" Fill="#808080" VerticalAlignment="Center" Margin="0,1,5,0"/>
                            <TextBlock Grid.Column="1" Text="Gateway" FontSize="9.5" Foreground="#8FA3B8"/>
                            <TextBlock Name="TipHealthGwText" Grid.Column="2" HorizontalAlignment="Right" Text="Checking..." FontSize="9.5" Foreground="#D0E0F0" TextTrimming="CharacterEllipsis"/>
                        </Grid>
                        <!-- Layer 2: Internet Connectivity -->
                        <Grid Margin="6,1,0,0">
                            <Grid.ColumnDefinitions>
                                <ColumnDefinition Width="Auto"/>
                                <ColumnDefinition Width="Auto"/>
                                <ColumnDefinition Width="*"/>
                            </Grid.ColumnDefinitions>
                            <Ellipse Name="TipHealthNetDot" Grid.Column="0" Width="5" Height="5" Fill="#808080" VerticalAlignment="Center" Margin="0,1,5,0"/>
                            <TextBlock Grid.Column="1" Text="Internet" FontSize="9.5" Foreground="#8FA3B8"/>
                            <TextBlock Name="TipHealthNetText" Grid.Column="2" HorizontalAlignment="Right" Text="Checking..." FontSize="9.5" Foreground="#D0E0F0" TextTrimming="CharacterEllipsis"/>
                        </Grid>
                        <!-- Layer 3: DNS Resolution -->
                        <Grid Margin="6,1,0,0">
                            <Grid.ColumnDefinitions>
                                <ColumnDefinition Width="Auto"/>
                                <ColumnDefinition Width="Auto"/>
                                <ColumnDefinition Width="*"/>
                            </Grid.ColumnDefinitions>
                            <Ellipse Name="TipHealthDnsDot" Grid.Column="0" Width="5" Height="5" Fill="#808080" VerticalAlignment="Center" Margin="0,1,5,0"/>
                            <TextBlock Grid.Column="1" Text="DNS" FontSize="9.5" Foreground="#8FA3B8"/>
                            <TextBlock Name="TipHealthDnsText" Grid.Column="2" HorizontalAlignment="Right" Text="Checking..." FontSize="9.5" Foreground="#D0E0F0" TextTrimming="CharacterEllipsis"/>
                        </Grid>
                        <Rectangle Height="1" Fill="#20FFFFFF" Margin="0,5,0,0"/>
                    </StackPanel>

                    <!-- Live Combined Speed -->
                    <Grid Margin="0,1">
                        <Grid.ColumnDefinitions>
                            <ColumnDefinition Width="Auto"/>
                            <ColumnDefinition Width="*"/>
                        </Grid.ColumnDefinitions>
                        <TextBlock Text="Live Speed:" FontSize="10" Foreground="#8FA3B8"/>
                        <TextBlock Name="TipLiveSpeed" Grid.Column="1" HorizontalAlignment="Right" Text="-- KB/s" FontSize="10" Foreground="#D0E0F0"/>
                    </Grid>

                    <!-- Top Bandwidth Consumer -->
                    <Grid Margin="0,1">
                        <Grid.ColumnDefinitions>
                            <ColumnDefinition Width="Auto"/>
                            <ColumnDefinition Width="*"/>
                        </Grid.ColumnDefinitions>
                        <TextBlock Text="Top Consumer:" FontSize="10" Foreground="#8FA3B8"/>
                        <TextBlock Name="TipTopConsumer" Grid.Column="1" HorizontalAlignment="Right" Text="Scanning..." FontSize="10" FontWeight="SemiBold" Foreground="#60CDFF" TextTrimming="CharacterEllipsis" MaxWidth="138"/>
                    </Grid>

                    <!-- Top App This Month -->
                    <Grid Margin="0,1">
                        <Grid.ColumnDefinitions>
                            <ColumnDefinition Width="Auto"/>
                            <ColumnDefinition Width="*"/>
                        </Grid.ColumnDefinitions>
                        <TextBlock Text="Top This Month:" FontSize="10" Foreground="#8FA3B8"/>
                        <TextBlock Name="TipTopMonthApp" Grid.Column="1" HorizontalAlignment="Right" Text="Collecting..." FontSize="10" FontWeight="SemiBold" Foreground="#D177FF" TextTrimming="CharacterEllipsis" MaxWidth="138"/>
                    </Grid>

                    <!-- Session Data: Download -->
                    <Grid Margin="0,1">
                        <Grid.ColumnDefinitions>
                            <ColumnDefinition Width="Auto"/>
                            <ColumnDefinition Width="*"/>
                        </Grid.ColumnDefinitions>
                        <TextBlock Text="Session Down:" FontSize="10" Foreground="#8FA3B8"/>
                        <TextBlock Name="TipSessionDown" Grid.Column="1" HorizontalAlignment="Right" Text="0 B" FontSize="10" FontWeight="SemiBold" Foreground="#38E1B0"/>
                    </Grid>

                    <!-- Session Data: Upload -->
                    <Grid Margin="0,1">
                        <Grid.ColumnDefinitions>
                            <ColumnDefinition Width="Auto"/>
                            <ColumnDefinition Width="*"/>
                        </Grid.ColumnDefinitions>
                        <TextBlock Text="Session Upload:" FontSize="10" Foreground="#8FA3B8"/>
                        <TextBlock Name="TipSessionUp" Grid.Column="1" HorizontalAlignment="Right" Text="0 B" FontSize="10" FontWeight="SemiBold" Foreground="#FFA447"/>
                    </Grid>

                    <Rectangle Height="1" Fill="#20FFFFFF" Margin="0,3,0,3"/>

                    <!-- Today Usage -->
                    <Grid Margin="0,1">
                        <Grid.ColumnDefinitions>
                            <ColumnDefinition Width="Auto"/>
                            <ColumnDefinition Width="*"/>
                        </Grid.ColumnDefinitions>
                        <TextBlock Text="Today:" FontSize="10" Foreground="#8FA3B8"/>
                        <TextBlock Name="TipTodayUsage" Grid.Column="1" HorizontalAlignment="Right" Text="0 B" FontSize="10" FontWeight="SemiBold" Foreground="#FFFFFF"/>
                    </Grid>

                    <!-- This Month Usage -->
                    <Grid Margin="0,1">
                        <Grid.ColumnDefinitions>
                            <ColumnDefinition Width="Auto"/>
                            <ColumnDefinition Width="*"/>
                        </Grid.ColumnDefinitions>
                        <TextBlock Text="This Month:" FontSize="10" Foreground="#8FA3B8"/>
                        <TextBlock Name="TipMonthUsage" Grid.Column="1" HorizontalAlignment="Right" Text="0 B" FontSize="10" FontWeight="SemiBold" Foreground="#FFFFFF"/>
                    </Grid>

                    <!-- Data Cap Limit Progress Section -->
                    <StackPanel Name="TipCapSection" Visibility="Collapsed" Margin="0,2,0,0">
                        <Grid Margin="0,1">
                            <Grid.ColumnDefinitions>
                                <ColumnDefinition Width="*"/>
                                <ColumnDefinition Width="Auto"/>
                            </Grid.ColumnDefinitions>
                            <TextBlock Name="TipCapLabel" Text="Cap Limit (100 GB):" FontSize="9" Foreground="#8FA3B8"/>
                            <TextBlock Name="TipCapPercent" Grid.Column="1" Text="0%" FontSize="9" FontWeight="SemiBold" Foreground="#38E1B0"/>
                        </Grid>
                        <!-- Progress Track and Fill -->
                        <Border Height="4" Background="#26FFFFFF" CornerRadius="2" Margin="0,2,0,0">
                            <Border Name="TipCapFill" HorizontalAlignment="Left" Width="0" Height="4" Background="#38E1B0" CornerRadius="2"/>
                        </Border>
                        <TextBlock Name="TipCapStatus" Text="" FontSize="9" Margin="0,2,0,0" Foreground="#FFA447" Visibility="Collapsed" TextWrapping="Wrap"/>
                    </StackPanel>

                    <Rectangle Height="1" Fill="#20FFFFFF" Margin="0,4,0,4"/>

                    <!-- Real-Time Sparkline Speed Graph (30s) -->
                    <Grid Height="34" Margin="0,1">
                        <Border Background="#12FFFFFF" CornerRadius="4" BorderBrush="#16FFFFFF" BorderThickness="1"/>
                        <Canvas Name="TipGraphCanvas" Width="232" Height="34" ClipToBounds="True">
                            <Polyline Name="TipGraphDown" Stroke="#38E1B0" StrokeThickness="1.5"/>
                            <Polyline Name="TipGraphUp" Stroke="#FFA447" StrokeThickness="1.5"/>
                        </Canvas>
                    </Grid>
                    <Grid Margin="0,1,0,0">
                        <Grid.ColumnDefinitions>
                            <ColumnDefinition Width="*"/>
                            <ColumnDefinition Width="Auto"/>
                        </Grid.ColumnDefinitions>
                        <TextBlock Text="History (30s)" FontSize="9" Foreground="#6C7F94"/>
                        <TextBlock Name="TipGraphPeak" Grid.Column="1" Text="Peak: 0 KB/s" FontSize="9" Foreground="#6C7F94"/>
                    </Grid>
                </StackPanel>
            </ToolTip>
        </Border.ToolTip>

        <Border.Effect>
            <!-- DropShadow ensures 100% legibility on light/dark taskbars & wallpapers -->
            <DropShadowEffect BlurRadius="4" ShadowDepth="1" Direction="315" Color="#000000" Opacity="0.8"/>
        </Border.Effect>

        <Grid Name="MainContent" VerticalAlignment="Center" HorizontalAlignment="Center">
            <!-- Internet Health Failure Dot Indicator (shown only when unhealthy) -->
            <Ellipse Name="HealthStatusDot" Width="4" Height="4" Fill="#FF4D4D" HorizontalAlignment="Left" VerticalAlignment="Top" Margin="-3,-2,0,0" Visibility="Collapsed"/>
            <!-- Cap Alert Dot Indicator -->
            <Ellipse Name="CapWarningDot" Width="4" Height="4" Fill="#FFA447" HorizontalAlignment="Right" VerticalAlignment="Top" Margin="0,-2,-3,0" Visibility="Collapsed"/>
            
            <!-- STACKED LAYOUT (2 Rows) -->
            <Grid Name="StackedLayout" Visibility="Visible">
                <Grid.RowDefinitions>
                    <RowDefinition Height="Auto"/>
                    <RowDefinition Height="Auto"/>
                </Grid.RowDefinitions>
                <Grid.ColumnDefinitions>
                    <ColumnDefinition Width="14"/>
                    <ColumnDefinition Width="*"/>
                </Grid.ColumnDefinitions>

                <!-- Download Row -->
                <Path Name="IconDownStacked" Grid.Row="0" Grid.Column="0"
                      Data="M 4 1.5 L 4 7.5 M 1.5 5 L 4 7.5 L 6.5 5"
                      Stroke="#38E1B0" StrokeThickness="1.6"
                      StrokeStartLineCap="Round" StrokeEndLineCap="Round" StrokeLineJoin="Round"
                      VerticalAlignment="Center" HorizontalAlignment="Left" Margin="0,1,0,0"/>
                <TextBlock Grid.Row="0" Grid.Column="1"
                           FontFamily="Segoe UI Variable Text, Segoe UI"
                           Typography.NumeralAlignment="Tabular"
                           VerticalAlignment="Center" Margin="2,0,0,0">
                    <Run Name="ValDownStacked" Text="0.0" FontWeight="SemiBold" FontSize="11" Foreground="#FFFFFF"/>
                    <Run Name="UnitDownStacked" Text=" KB/s" FontWeight="Normal" FontSize="9" Foreground="#B2C4D4"/>
                </TextBlock>

                <!-- Upload Row -->
                <Path Name="IconUpStacked" Grid.Row="1" Grid.Column="0"
                      Data="M 4 7.5 L 4 1.5 M 1.5 4 L 4 1.5 L 6.5 4"
                      Stroke="#FFA447" StrokeThickness="1.6"
                      StrokeStartLineCap="Round" StrokeEndLineCap="Round" StrokeLineJoin="Round"
                      VerticalAlignment="Center" HorizontalAlignment="Left" Margin="0,1,0,0"/>
                <TextBlock Grid.Row="1" Grid.Column="1"
                           FontFamily="Segoe UI Variable Text, Segoe UI"
                           Typography.NumeralAlignment="Tabular"
                           VerticalAlignment="Center" Margin="2,0,0,0">
                    <Run Name="ValUpStacked" Text="0.0" FontWeight="SemiBold" FontSize="11" Foreground="#FFFFFF"/>
                    <Run Name="UnitUpStacked" Text=" KB/s" FontWeight="Normal" FontSize="9" Foreground="#B2C4D4"/>
                </TextBlock>
            </Grid>

            <!-- INLINE LAYOUT (1 Row) -->
            <StackPanel Name="InlineLayout" Orientation="Horizontal" VerticalAlignment="Center" Visibility="Collapsed">
                <Path Name="IconDownInline"
                      Data="M 4 1.5 L 4 7.5 M 1.5 5 L 4 7.5 L 6.5 5"
                      Stroke="#38E1B0" StrokeThickness="1.6"
                      StrokeStartLineCap="Round" StrokeEndLineCap="Round" StrokeLineJoin="Round"
                      VerticalAlignment="Center" Margin="0,1,2,0"/>
                <TextBlock FontFamily="Segoe UI Variable Text, Segoe UI" Typography.NumeralAlignment="Tabular" VerticalAlignment="Center">
                    <Run Name="ValDownInline" Text="0.0" FontWeight="SemiBold" FontSize="11" Foreground="#FFFFFF"/>
                    <Run Name="UnitDownInline" Text=" KB/s" FontWeight="Normal" FontSize="9" Foreground="#B2C4D4"/>
                </TextBlock>

                <Rectangle Width="1" Height="14" Fill="#33FFFFFF" Margin="6,0,6,0"/>

                <Path Name="IconUpInline"
                      Data="M 4 7.5 L 4 1.5 M 1.5 4 L 4 1.5 L 6.5 4"
                      Stroke="#FFA447" StrokeThickness="1.6"
                      StrokeStartLineCap="Round" StrokeEndLineCap="Round" StrokeLineJoin="Round"
                      VerticalAlignment="Center" Margin="0,1,2,0"/>
                <TextBlock FontFamily="Segoe UI Variable Text, Segoe UI" Typography.NumeralAlignment="Tabular" VerticalAlignment="Center">
                    <Run Name="ValUpInline" Text="0.0" FontWeight="SemiBold" FontSize="11" Foreground="#FFFFFF"/>
                    <Run Name="UnitUpInline" Text=" KB/s" FontWeight="Normal" FontSize="9" Foreground="#B2C4D4"/>
                </TextBlock>
            </StackPanel>

            <!-- OPTIONAL TASKBAR SPEED BAR (ISP-Plan Scaled Bandwidth Saturation Fill) -->
            <Border Name="SpeedBarTrack" Height="2.5" VerticalAlignment="Bottom" HorizontalAlignment="Stretch"
                    Background="#2AFFFFFF" CornerRadius="1.25" Margin="0,0,0,-2" Visibility="Collapsed">
                <StackPanel Orientation="Horizontal" HorizontalAlignment="Left">
                    <Border Name="SpeedBarDownFill" Width="0" Height="2.5" Background="#38E1B0" CornerRadius="1.25,0,0,1.25"/>
                    <Border Name="SpeedBarUpFill"   Width="0" Height="2.5" Background="#FFA447" CornerRadius="0,1.25,1.25,0"/>
                </StackPanel>
            </Border>

        </Grid>
    </Border>
</Window>
"@

$reader = [System.Xml.XmlReader]::Create([System.IO.StringReader]::new($xaml))
$win = [System.Windows.Markup.XamlReader]::Load($reader)

# Get named elements
$container       = $win.FindName('WidgetContainer')
$stackedLayout   = $win.FindName('StackedLayout')
$inlineLayout    = $win.FindName('InlineLayout')

$iconDownStacked = $win.FindName('IconDownStacked')
$iconUpStacked   = $win.FindName('IconUpStacked')
$valDownStacked  = $win.FindName('ValDownStacked')
$unitDownStacked = $win.FindName('UnitDownStacked')
$valUpStacked    = $win.FindName('ValUpStacked')
$unitUpStacked   = $win.FindName('UnitUpStacked')

$iconDownInline  = $win.FindName('IconDownInline')
$iconUpInline    = $win.FindName('IconUpInline')
$valDownInline   = $win.FindName('ValDownInline')
$unitDownInline  = $win.FindName('UnitDownInline')
$valUpInline     = $win.FindName('ValUpInline')
$unitUpInline    = $win.FindName('UnitUpInline')
$speedBarTrack   = $win.FindName('SpeedBarTrack')
$speedBarDown    = $win.FindName('SpeedBarDownFill')
$speedBarUp      = $win.FindName('SpeedBarUpFill')

$tipAdapterName     = $win.FindName('TipAdapterName')
$tipPingDot         = $win.FindName('TipPingDot')
$tipPingText        = $win.FindName('TipPingText')
$tipIpGateway       = $win.FindName('TipIpGateway')
$tipWifiSection     = $win.FindName('TipWifiSection')
$tipWifiSignalDot   = $win.FindName('TipWifiSignalDot')
$tipWifiSignal      = $win.FindName('TipWifiSignal')
$tipWifiLinkSpeed   = $win.FindName('TipWifiLinkSpeed')
$tipWifiBandChannel = $win.FindName('TipWifiBandChannel')
$tipQualityBadge    = $win.FindName('TipQualityBadge')
$tipQualityText     = $win.FindName('TipQualityText')
$tipQualityMeta     = $win.FindName('TipQualityMeta')
$tipHealthSection   = $win.FindName('TipHealthSection')
$tipHealthSummary = $win.FindName('TipHealthSummary')
$tipHealthGwDot   = $win.FindName('TipHealthGwDot')
$tipHealthGwText  = $win.FindName('TipHealthGwText')
$tipHealthNetDot  = $win.FindName('TipHealthNetDot')
$tipHealthNetText = $win.FindName('TipHealthNetText')
$tipHealthDnsDot  = $win.FindName('TipHealthDnsDot')
$tipHealthDnsText = $win.FindName('TipHealthDnsText')
$healthStatusDot  = $win.FindName('HealthStatusDot')
$tipLiveSpeed     = $win.FindName('TipLiveSpeed')
$tipTopConsumer   = $win.FindName('TipTopConsumer')
$tipTopMonthApp   = $win.FindName('TipTopMonthApp')
$tipSessionDown  = $win.FindName('TipSessionDown')
$tipSessionUp    = $win.FindName('TipSessionUp')
$tipTodayUsage   = $win.FindName('TipTodayUsage')
$tipMonthUsage   = $win.FindName('TipMonthUsage')
$tipCapSection   = $win.FindName('TipCapSection')
$tipCapLabel     = $win.FindName('TipCapLabel')
$tipCapPercent   = $win.FindName('TipCapPercent')
$tipCapFill      = $win.FindName('TipCapFill')
$tipCapStatus    = $win.FindName('TipCapStatus')
$capWarningDot   = $win.FindName('CapWarningDot')
$tipGraphDown    = $win.FindName('TipGraphDown')
$tipGraphUp      = $win.FindName('TipGraphUp')
$tipGraphPeak    = $win.FindName('TipGraphPeak')

# ------------------------------------------------------------------------------
# 5. UI Setup & Themes Application
# ------------------------------------------------------------------------------
$brushConverter = New-Object System.Windows.Media.BrushConverter

function Get-TaskbarIsLight {
    try {
        $regVal = (Get-ItemProperty -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize' -Name 'SystemUsesLightTheme' -ErrorAction SilentlyContinue).SystemUsesLightTheme
        return ($regVal -eq 1)
    } catch {
        return $false
    }
}

$script:lastTaskbarIsLight = Get-TaskbarIsLight

function Set-ThemeColors {
    param([string]$name)
    if (-not $name) { $name = 'Auto' }
    $script:Config.Theme = $name

    $effectiveName = $name
    if ($name -eq 'Auto') {
        $effectiveName = if (Get-TaskbarIsLight) { 'FluentLight' } else { 'Fluent' }
    }

    if (-not $Themes.ContainsKey($effectiveName)) { $effectiveName = 'Fluent' }
    $t = $Themes[$effectiveName]

    $downBrush = $brushConverter.ConvertFromString($t.DownColor)
    $upBrush   = $brushConverter.ConvertFromString($t.UpColor)
    $valBrush  = $brushConverter.ConvertFromString($t.ValColor)
    $unitBrush = $brushConverter.ConvertFromString($t.UnitColor)

    # Data Cap Alarm: Change text color to red at 90% if ($usedB -gt $capB*0.9)
    $capB  = Get-DataCapBytes
    $usedB = if ($script:Config.DataCapPeriod -eq 'Daily') {
        [double]($script:Config.DailyRxBytes + $script:Config.DailyTxBytes)
    } else {
        [double]($script:Config.MonthlyRxBytes + $script:Config.MonthlyTxBytes)
    }
    if ($capB -gt 0 -and $usedB -gt ($capB * 0.9)) {
        $valBrush = $brushConverter.ConvertFromString('#FF4365')
    }

    $iconDownStacked.Stroke = $downBrush
    $iconUpStacked.Stroke   = $upBrush
    $valDownStacked.Foreground  = $valBrush
    $valUpStacked.Foreground    = $valBrush
    $unitDownStacked.Foreground = $unitBrush
    $unitUpStacked.Foreground   = $unitBrush

    $iconDownInline.Stroke = $downBrush
    $iconUpInline.Stroke   = $upBrush
    $valDownInline.Foreground  = $valBrush
    $valUpInline.Foreground    = $valBrush
    $unitDownInline.Foreground = $unitBrush
    $unitUpInline.Foreground   = $unitBrush
    if ($speedBarDown) { $speedBarDown.Background = $downBrush }
    if ($speedBarUp)   { $speedBarUp.Background   = $upBrush }

    # Dynamic drop shadow for high contrast on light vs dark taskbars
    if ($container -and $container.Effect -is [System.Windows.Media.Effects.DropShadowEffect]) {
        if ($effectiveName -eq 'FluentLight') {
            $container.Effect.Color   = [System.Windows.Media.Color]::FromArgb(255, 255, 255, 255)
            $container.Effect.Opacity = 0.7
            $container.Effect.BlurRadius = 3
        } else {
            $container.Effect.Color   = [System.Windows.Media.Color]::FromArgb(255, 0, 0, 0)
            $container.Effect.Opacity = 0.8
            $container.Effect.BlurRadius = 4
        }
    }
}

$FontPresets = @{
    'Small' = @{
        ValSize      = 9.5
        UnitSize     = 8.0
        StackedW     = 92
        StackedH     = 36
        InlineW      = 155
        InlineH      = 24
    }
    'Standard' = @{
        ValSize      = 11.0
        UnitSize     = 9.0
        StackedW     = 104
        StackedH     = 42
        InlineW      = 180
        InlineH      = 28
    }
    'Large' = @{
        ValSize      = 13.0
        UnitSize     = 10.5
        StackedW     = 124
        StackedH     = 48
        InlineW      = 215
        InlineH      = 34
    }
}

function Set-FontSizePreset([string]$preset) {
    if (-not $FontPresets.ContainsKey($preset)) { $preset = 'Standard' }
    $p = $FontPresets[$preset]
    $script:Config.FontSizePreset = $preset

    $valDownStacked.FontSize  = $p.ValSize
    $valUpStacked.FontSize    = $p.ValSize
    $valDownInline.FontSize   = $p.ValSize
    $valUpInline.FontSize     = $p.ValSize

    $unitDownStacked.FontSize = $p.UnitSize
    $unitUpStacked.FontSize   = $p.UnitSize
    $unitDownInline.FontSize  = $p.UnitSize
    $unitUpInline.FontSize    = $p.UnitSize

    if ($script:Config.Layout -eq 'Inline') {
        $win.Width  = $p.InlineW
        $win.Height = $p.InlineH
    } else {
        $win.Width  = $p.StackedW
        $win.Height = $p.StackedH
    }
    if ($script:Config.AutoDockToTray -and (Get-Command Update-SmartAutoDock -ErrorAction SilentlyContinue)) { Update-SmartAutoDock $true }
}

function Set-LayoutMode {
    param([string]$mode)
    $preset = if ($FontPresets.ContainsKey($script:Config.FontSizePreset)) { $script:Config.FontSizePreset } else { 'Standard' }
    $p = $FontPresets[$preset]

    if ($mode -eq 'Inline') {
        $stackedLayout.Visibility = [System.Windows.Visibility]::Collapsed
        $inlineLayout.Visibility  = [System.Windows.Visibility]::Visible
        $win.Width  = $p.InlineW
        $win.Height = $p.InlineH
        $script:Config.Layout = 'Inline'
    } else {
        $stackedLayout.Visibility = [System.Windows.Visibility]::Visible
        $inlineLayout.Visibility  = [System.Windows.Visibility]::Collapsed
        $win.Width  = $p.StackedW
        $win.Height = $p.StackedH
        $script:Config.Layout = 'Stacked'
    }
    if ($script:Config.AutoDockToTray -and (Get-Command Update-SmartAutoDock -ErrorAction SilentlyContinue)) { Update-SmartAutoDock $true }
}

function Set-WidgetOpacity([double]$val) {
    if ($val -lt 0.3 -or $val -gt 1.0) { $val = 1.0 }
    $script:Config.Opacity = $val
    $win.Opacity = $val
}

Set-ThemeColors $script:Config.Theme

$initFont = if ($script:Config.FontSizePreset) { $script:Config.FontSizePreset } else { 'Standard' }
Set-FontSizePreset $initFont

$initLayout = if ($script:Config.Layout) { $script:Config.Layout } else { 'Stacked' }
Set-LayoutMode $initLayout

$initOpacity = if ($null -ne $script:Config.Opacity) { [double]$script:Config.Opacity } else { 1.0 }
Set-WidgetOpacity $initOpacity

# Hover effect: subtle rounded Windows 11 pill highlight on mouse hover
$hoverBrush       = $brushConverter.ConvertFromString('#16FFFFFF')
$transparentBrush = $brushConverter.ConvertFromString('#01000000')

$container.Add_MouseEnter({
    $container.Background = $hoverBrush
})
$container.Add_MouseLeave({
    $container.Background = $transparentBrush
})

# ------------------------------------------------------------------------------
# 6. Windows 11 Taskbar Snapping & Multi-Monitor / Auto-Hide Support
# ------------------------------------------------------------------------------
function Get-WpfScaleFactor {
    $scale = 1.0
    try {
        if ([System.Windows.SystemParameters]::PrimaryScreenWidth -gt 0 -and [System.Windows.Forms.Screen]::PrimaryScreen.Bounds.Width -gt 0) {
            $scale = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds.Width / [System.Windows.SystemParameters]::PrimaryScreenWidth
        }
    } catch { }
    if ($scale -le 0) { $scale = 1.0 }
    return $scale
}

function Get-ScreenDipBounds([System.Windows.Forms.Screen]$scr) {
    if (-not $scr) { $scr = [System.Windows.Forms.Screen]::PrimaryScreen }
    if ($scr.Primary) {
        $primW = [System.Windows.SystemParameters]::PrimaryScreenWidth
        $primH = [System.Windows.SystemParameters]::PrimaryScreenHeight
        $work  = [System.Windows.SystemParameters]::WorkArea
        $tbH   = $primH - $work.Height
        $isAH  = ($tbH -lt 10)
        if ($isAH) { $tbH = 48.0 }
        return @{
            Left          = 0.0
            Top           = 0.0
            Right         = $primW
            Bottom        = $primH
            Width         = $primW
            Height        = $primH
            WorkBottom    = $work.Bottom
            TaskbarHeight = $tbH
            IsAutoHide    = $isAH
        }
    }
    $scale = Get-WpfScaleFactor
    $b = $scr.Bounds
    $w = $scr.WorkingArea
    $tbPhys = $b.Bottom - $w.Bottom
    $isAH = ($tbPhys -lt 10)
    $tbDip = if ($isAH) { 48.0 } else { $tbPhys / $scale }
    return @{
        Left          = $b.Left / $scale
        Top           = $b.Top / $scale
        Right         = $b.Right / $scale
        Bottom        = $b.Bottom / $scale
        Width         = $b.Width / $scale
        Height        = $b.Height / $scale
        WorkBottom    = $w.Bottom / $scale
        TaskbarHeight = $tbDip
        IsAutoHide    = $isAH
    }
}

function Get-CurrentScreen {
    try {
        $scale = Get-WpfScaleFactor
        $winW  = if ($win.ActualWidth -gt 0) { $win.ActualWidth } else { $win.Width }
        $winH  = if ($win.ActualHeight -gt 0) { $win.ActualHeight } else { $win.Height }
        $pt = New-Object System.Drawing.Point([int](($win.Left + ($winW / 2.0)) * $scale), [int](($win.Top + ($winH / 2.0)) * $scale))
        return [System.Windows.Forms.Screen]::FromPoint($pt)
    } catch {
        return [System.Windows.Forms.Screen]::PrimaryScreen
    }
}

function Find-ScreenByDeviceName([string]$devName) {
    if ([string]::IsNullOrWhiteSpace($devName)) { return $null }
    try {
        foreach ($s in [System.Windows.Forms.Screen]::AllScreens) {
            if ($s.DeviceName -eq $devName) { return $s }
        }
    } catch { }
    return $null
}

function Save-PerMonitorPosition {
    param(
        [System.Windows.Forms.Screen]$screen = $null,
        [bool]$saveNow = $true
    )
    if (-not $screen) { $screen = Get-CurrentScreen }
    if (-not $screen) { return }
    $b = Get-ScreenDipBounds $screen
    if (-not ($script:Config.MonitorPositions -is [hashtable])) {
        $script:Config.MonitorPositions = @{}
    }
    $script:Config.MonitorPositions[$screen.DeviceName] = @{
        OffsetRight  = [Math]::Round($b.Right - $win.Left, 2)
        OffsetBottom = [Math]::Round($b.Bottom - $win.Top, 2)
    }
    $script:Config.LastMonitor = $screen.DeviceName
    $script:Config.Left        = $win.Left
    $script:Config.Top         = $win.Top
    if ($saveNow) { Save-Config }
}

function Snap-ToTaskbar {
    param(
        [System.Windows.Forms.Screen]$targetScreen = $null,
        [bool]$persist = $true
    )
    if (-not $targetScreen) { $targetScreen = [System.Windows.Forms.Screen]::PrimaryScreen }
    $b = Get-ScreenDipBounds $targetScreen

    $winWidth  = if ($win.ActualWidth -gt 0) { $win.ActualWidth } else { $win.Width }
    $winHeight = if ($win.ActualHeight -gt 0) { $win.ActualHeight } else { $win.Height }

    $win.Left = [Math]::Max($b.Left + 10, ($b.Right - $winWidth - 240))
    if ($b.IsAutoHide) {
        $win.Top = $b.Bottom - $winHeight - 4
    } else {
        $win.Top = $b.WorkBottom + [Math]::Max(0, ($b.TaskbarHeight - $winHeight) / 2.0)
    }

    if ($persist) {
        Save-PerMonitorPosition -screen $targetScreen -saveNow $true
    }
}

function Snap-ToPrimaryTaskbar {
    param([bool]$persist = $true)
    Snap-ToTaskbar -targetScreen ([System.Windows.Forms.Screen]::PrimaryScreen) -persist $persist
}

function Restore-PositionOnScreen {
    param(
        [System.Windows.Forms.Screen]$targetScreen,
        [bool]$persist = $false
    )
    if (-not $targetScreen) { $targetScreen = [System.Windows.Forms.Screen]::PrimaryScreen }
    $b = Get-ScreenDipBounds $targetScreen
    $winW = if ($win.ActualWidth -gt 0) { $win.ActualWidth } else { $win.Width }
    $winH = if ($win.ActualHeight -gt 0) { $win.ActualHeight } else { $win.Height }

    if ($script:Config.MonitorPositions -is [hashtable] -and $script:Config.MonitorPositions.ContainsKey($targetScreen.DeviceName)) {
        $mp = $script:Config.MonitorPositions[$targetScreen.DeviceName]
        $calcL = $b.Right  - [double]$mp.OffsetRight
        $calcT = $b.Bottom - [double]$mp.OffsetBottom

        # Clamp safely inside the target monitor's bounds (handles resolution / DPI shrinks)
        $minL = $b.Left
        $maxL = [Math]::Max($b.Left, $b.Right - $winW)
        $minT = $b.Top
        $maxT = [Math]::Max($b.Top, $b.Bottom - $winH)

        $win.Left = [Math]::Max($minL, [Math]::Min($maxL, $calcL))
        $win.Top  = [Math]::Max($minT, [Math]::Min($maxT, $calcT))
        if ($persist) {
            $script:Config.Left = $win.Left
            $script:Config.Top  = $win.Top
            Save-Config
        }
    } else {
        Snap-ToTaskbar -targetScreen $targetScreen -persist $persist
    }
}

function Get-TaskbarAlignment {
    try {
        $v = (Get-ItemProperty -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced' -Name 'TaskbarAl' -ErrorAction SilentlyContinue).TaskbarAl
        if ($null -ne $v) { return [int]$v }
    } catch { }
    return 1 # Windows 11 default: Center
}

$script:lastTaskbarAlign = Get-TaskbarAlignment

function Update-SmartAutoDock {
    param([bool]$force = $false)
    if (-not $script:Config.AutoDockToTray) { return }
    try {
        # Resolve target monitor (Pinned -> LastMonitor -> Primary)
        $targetScreen = $null
        if (-not [string]::IsNullOrWhiteSpace($script:Config.PinnedMonitor)) {
            $targetScreen = Find-ScreenByDeviceName $script:Config.PinnedMonitor
        }
        if (-not $targetScreen -and -not [string]::IsNullOrWhiteSpace($script:Config.LastMonitor)) {
            $targetScreen = Find-ScreenByDeviceName $script:Config.LastMonitor
        }
        if (-not $targetScreen) {
            $targetScreen = [System.Windows.Forms.Screen]::PrimaryScreen
        }

        $scale = Get-WpfScaleFactor
        $phys  = $targetScreen.Bounds
        $bDip  = Get-ScreenDipBounds $targetScreen
        $winW  = if ($win.ActualWidth -gt 0)  { $win.ActualWidth }  else { $win.Width }
        $winH  = if ($win.ActualHeight -gt 0) { $win.ActualHeight } else { $win.Height }

        $dock = [Win32]::GetTaskbarDockInfo($phys.Left, $phys.Top, $phys.Right, $phys.Bottom, $targetScreen.Primary)
        $curAlign = Get-TaskbarAlignment
        if ($curAlign -ne $script:lastTaskbarAlign) {
            $script:lastTaskbarAlign = $curAlign
            $force = $true
        }

        $gapDip = 8.0
        if ($dock -and $dock.Found -and $dock.HasNotifyRect) {
            $notifyLeftDip = $dock.NotifyLeft / $scale
            $trayLeftDip   = $dock.TrayLeft / $scale
            $trayTopDip    = $dock.TrayTop / $scale
            $trayHDip      = ($dock.TrayBottom - $dock.TrayTop) / $scale

            $targetLeft = [Math]::Max($trayLeftDip + 12.0, ($notifyLeftDip - $winW - $gapDip))
            $targetTop  = if ($trayHDip -ge 20.0) {
                $trayTopDip + [Math]::Max(0.0, ($trayHDip - $winH) / 2.0)
            } else {
                $bDip.Bottom - $winH - 4.0
            }
        } else {
            # Graceful fallback when TrayNotifyWnd is unavailable (e.g. secondary monitor without notify tray or auto-hide collapsed)
            $fallbackMargin = if ($targetScreen.Primary) { 240.0 } else { 110.0 }
            $targetLeft = [Math]::Max($bDip.Left + 10.0, ($bDip.Right - $winW - $fallbackMargin))
            $targetTop  = if ($bDip.IsAutoHide) {
                $bDip.Bottom - $winH - 4.0
            } else {
                $bDip.WorkBottom + [Math]::Max(0.0, ($bDip.TaskbarHeight - $winH) / 2.0)
            }
        }

        if ($force -or [Math]::Abs($win.Left - $targetLeft) -ge 1.5 -or [Math]::Abs($win.Top - $targetTop) -ge 1.5) {
            $win.Left = $targetLeft
            $win.Top  = $targetTop
        }
    } catch { }
}

function Reconcile-MonitorPosition {
    try {
        # 0. If Smart Auto-Dock Next to System Tray is active, dock dynamically beside TrayNotifyWnd
        if ($script:Config.AutoDockToTray) {
            Update-SmartAutoDock $true
            return
        }
        # 1. If pinned to a specific monitor, honor it if connected; otherwise fall back to Primary without losing the pin
        if (-not [string]::IsNullOrWhiteSpace($script:Config.PinnedMonitor)) {
            $pinnedScr = Find-ScreenByDeviceName $script:Config.PinnedMonitor
            if ($pinnedScr) {
                Restore-PositionOnScreen -targetScreen $pinnedScr -persist $false
            } else {
                # Fallback when pinned monitor disconnects
                Restore-PositionOnScreen -targetScreen ([System.Windows.Forms.Screen]::PrimaryScreen) -persist $false
            }
            return
        }

        # 2. If unpinned, stay anchored to the last monitor used (even if another monitor was added/removed or resolution changed)
        if (-not [string]::IsNullOrWhiteSpace($script:Config.LastMonitor)) {
            $lastScr = Find-ScreenByDeviceName $script:Config.LastMonitor
            if ($lastScr) {
                Restore-PositionOnScreen -targetScreen $lastScr -persist $false
                return
            }
        }

        # 3. Legacy fallback: restore saved global coordinates if still inside virtual desktop bounds
        if ($null -ne $script:Config.Left -and $null -ne $script:Config.Top) {
            $virtL = [System.Windows.SystemParameters]::VirtualScreenLeft
            $virtT = [System.Windows.SystemParameters]::VirtualScreenTop
            $virtR = $virtL + [System.Windows.SystemParameters]::VirtualScreenWidth
            $virtB = $virtT + [System.Windows.SystemParameters]::VirtualScreenHeight

            $savedL = [double]$script:Config.Left
            $savedT = [double]$script:Config.Top

            if ($savedL -ge ($virtL - 10) -and $savedL -le ($virtR - 40) -and
                $savedT -ge ($virtT - 10) -and $savedT -le ($virtB - 20)) {
                $win.Left = $savedL
                $win.Top  = $savedT
                Save-PerMonitorPosition -screen (Get-CurrentScreen) -saveNow $false
                return
            }
        }

        Snap-ToPrimaryTaskbar -persist $true
    } catch {
        try { Snap-ToPrimaryTaskbar -persist $false } catch { }
    }
}

# Initial monitor placement on startup
Reconcile-MonitorPosition

# Debounced timer for WM_DISPLAYCHANGE / WM_DPICHANGED / DisplaySettingsChanged
$script:displayReconcileTimer = New-Object System.Windows.Threading.DispatcherTimer
$script:displayReconcileTimer.Interval = [TimeSpan]::FromMilliseconds(350)
$script:displayReconcileTimer.Add_Tick({
    $script:displayReconcileTimer.Stop()
    Reconcile-MonitorPosition
    if ($script:hwnd -ne [IntPtr]::Zero -and -not $script:isAutoHidden -and $script:Config.ShowTaskbarWidget) {
        [Win32]::ForceTopmost($script:hwnd)
    }
})

function Schedule-MonitorReconcile {
    try {
        $script:displayReconcileTimer.Stop()
        $script:displayReconcileTimer.Start()
    } catch { }
}

$script:displaySettingsHandler = [System.EventHandler]{
    param($s, $e)
    try {
        $win.Dispatcher.BeginInvoke([Action]{ Schedule-MonitorReconcile }) | Out-Null
    } catch { }
}
try {
    [Microsoft.Win32.SystemEvents]::add_DisplaySettingsChanged($script:displaySettingsHandler)
} catch { }

# ------------------------------------------------------------------------------
# 7. Drag & Drop Repositioning & Configurable Click Actions
# ------------------------------------------------------------------------------
function Invoke-ClickAction([string]$action) {
    switch ($action) {
        'TaskMgr' {
            try { Start-Process taskmgr.exe } catch { }
        }
        'AppUsage' {
            try { Show-AppUsageHistoryWindow 'Monthly' } catch { }
        }
        'Analytics' {
            try { Show-UnifiedDashboardWindow -Page 'Overview' } catch { }
        }
        'Dashboard' {
            try { Show-UnifiedDashboardWindow } catch { }
        }
        'MiniDash' {
            try { Set-MiniDashboardVisible (-not [bool]$script:Config.ShowMiniDashboard) $true } catch { }
        }
        'NetworkSettings' {
            try { Start-Process 'ms-settings:network' } catch { }
        }
        'Connections' {
            try { Start-Process ncpa.cpl } catch { }
        }
        'Snap' {
            Snap-ToPrimaryTaskbar
        }
    }
}

$container.Add_MouseLeftButtonDown({
    param($s, $e)
    if ($e.ClickCount -ge 2) {
        Invoke-ClickAction $script:Config.DoubleClickAction
        return
    }
    if (-not $script:Config.Locked) {
        try {
            $win.DragMove()
            if ($script:Config.AutoDockToTray) {
                $script:Config.AutoDockToTray = $false
                if ($menuAutoDock) { $menuAutoDock.IsChecked = $false }
            }
            Save-PerMonitorPosition -screen (Get-CurrentScreen) -saveNow $true
        } catch { }
    }
})

$container.Add_MouseDown({
    param($s, $e)
    if ($e.ChangedButton -eq [System.Windows.Input.MouseButton]::Middle) {
        Invoke-ClickAction $script:Config.MiddleClickAction
    }
})

# ------------------------------------------------------------------------------
# 8. Top Bandwidth Consumers (Background Non-Blocking Sampler)
# ------------------------------------------------------------------------------
$script:topConsumerPs       = $null
$script:topConsumerAsync    = $null
$script:topConsumersData    = @()
$script:lastTopConsumerTime = [DateTime]::MinValue
$script:updateTopConsumersUIAction = $null

function Start-TopConsumerSample {
    param([bool]$force = $false)
    if ($script:topConsumerPs -ne $null) { return }
    if (-not $force -and [DateTime]::Now.Subtract($script:lastTopConsumerTime).TotalSeconds -lt 8) { return }

    try {
        $ps = [powershell]::Create()
        [void]$ps.AddScript({
            try {
                $inv = [System.Globalization.CultureInfo]::InvariantCulture
                $netPids = Get-NetTCPConnection -State Established,SynSent -ErrorAction SilentlyContinue | Select-Object -ExpandProperty OwningProcess -Unique
                $netProcNames = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
                $procMap = @{}
                if ($netPids) {
                    Get-Process -Id $netPids -ErrorAction SilentlyContinue | ForEach-Object {
                        $pname = $_.ProcessName
                        $procMap[$pname.ToLower()] = $pname
                        [void]$netProcNames.Add($pname)
                    }
                }

                $samples = (Get-Counter "\Process(*)\IO Data Bytes/sec" -ErrorAction SilentlyContinue).CounterSamples |
                    Where-Object { $_.CookedValue -gt 1024 -and $_.InstanceName -notmatch "^(_total|idle|system)$" }

                if (-not $samples) { return @() }

                $grouped = $samples | Group-Object { $_.InstanceName -replace "#\d+$", "" } |
                    Where-Object { $netProcNames.Count -eq 0 -or $netProcNames.Contains($_.Name) } |
                    Select-Object Name, @{Name="BytesPerSec"; Expression={ ($_.Group | Measure-Object -Property CookedValue -Sum).Sum }} |
                    Sort-Object BytesPerSec -Descending |
                    Select-Object -First 3

                $results = @()
                foreach ($g in $grouped) {
                    $bps = [double]$g.BytesPerSec
                    $rawName = $g.Name
                    $pName = if ($procMap.ContainsKey($rawName.ToLower())) { $procMap[$rawName.ToLower()] } else { $rawName }
                    if ($pName -notmatch "\.[a-zA-Z0-9]+$") { $pName = "$pName.exe" }
                    if ($pName.Length -gt 1) {
                        $pName = $pName.Substring(0, 1).ToUpper() + $pName.Substring(1)
                    }

                    $speed = if ($bps -ge 1GB) { [string]::Format($inv, "{0:0.##} GB/s", ($bps / 1GB)) }
                             elseif ($bps -ge 10MB) { [string]::Format($inv, "{0:0.#} MB/s", ($bps / 1MB)) }
                             elseif ($bps -ge 1MB) { [string]::Format($inv, "{0:0.##} MB/s", ($bps / 1MB)) }
                             elseif ($bps -ge 100KB) { [string]::Format($inv, "{0:0} KB/s", ($bps / 1KB)) }
                             elseif ($bps -ge 1KB) { [string]::Format($inv, "{0:0.#} KB/s", ($bps / 1KB)) }
                             else { [string]::Format($inv, "{0:0} B/s", $bps) }

                    $results += [PSCustomObject]@{
                        Name        = $pName
                        BytesPerSec = $bps
                        Speed       = $speed
                        Display     = "$pName - $speed"
                    }
                }
                return $results
            } catch {
                return @()
            }
        })
        $script:topConsumerPs    = $ps
        $script:topConsumerAsync = $ps.BeginInvoke()
    } catch {
        if ($ps) { $ps.Dispose() }
        $script:topConsumerPs    = $null
        $script:topConsumerAsync = $null
    }
}

function Check-TopConsumerSample {
    if ($script:topConsumerAsync -and $script:topConsumerAsync.IsCompleted) {
        try {
            $res = $script:topConsumerPs.EndInvoke($script:topConsumerAsync)
            $script:topConsumersData = @($res)
            $script:lastTopConsumerTime = [DateTime]::Now
            if ($script:updateTopConsumersUIAction) {
                & $script:updateTopConsumersUIAction
            }
        } catch { }
        finally {
            if ($script:topConsumerPs) {
                $script:topConsumerPs.Dispose()
                $script:topConsumerPs    = $null
                $script:topConsumerAsync = $null
            }
        }
    }
}

# ------------------------------------------------------------------------------
# 8b. Internet Health Monitor (3-Layer Non-Blocking Sampler: Gateway, Internet, DNS)
# ------------------------------------------------------------------------------
$script:healthPs                  = $null
$script:healthAsync               = $null
$script:healthData                = $null
$script:lastHealthCheckTime       = [DateTime]::MinValue
$script:healthFailStreak          = 0
$script:healthOutageAlertSent     = $false
$script:lastHealthAlertKey        = ''
$script:updateHealthMenuUIAction  = $null

function Start-HealthMonitorSample {
    param([bool]$force = $false)
    if (-not $script:Config.HealthMonitorEnabled) { return }
    if ($script:healthPs -ne $null) { return }
    if (-not $force -and [DateTime]::Now.Subtract($script:lastHealthCheckTime).TotalSeconds -lt 4.5) { return }

    # Snapshot active adapter & default gateway on main thread (fast)
    $hasAdapter = $false
    $gwIp = ''
    try {
        $ifaces = Get-TargetInterfaces
        if ($ifaces -and $ifaces.Count -gt 0) {
            $hasAdapter = $true
            $g = $ifaces[0].GetIPProperties().GatewayAddresses |
                Where-Object { $_.Address.ToString() -ne '0.0.0.0' -and $_.Address.ToString() -ne '::' }
            if ($g) {
                $gwIp = $g[0].Address.ToString()
                $script:currentGateway = $gwIp
            }
        }
    } catch { }

    $internetTarget = if ($script:Config.HealthInternetTarget) { [string]$script:Config.HealthInternetTarget } else { 'Auto' }
    $dnsHost        = if ($script:Config.HealthDnsHost) { [string]$script:Config.HealthDnsHost } else { 'dns.msftncsi.com' }

    try {
        $ps = [powershell]::Create()
        [void]$ps.AddScript({
            param([bool]$hasAdapter, [string]$gwIp, [string]$internetTarget, [string]$dnsHost)

            function Format-PingFail([string]$status) {
                switch ($status) {
                    'TimedOut'                      { return 'Timeout' }
                    'DestinationNetworkUnreachable' { return 'Unreachable' }
                    'DestinationHostUnreachable'    { return 'Unreachable' }
                    'DestinationProhibited'         { return 'Blocked' }
                    'HardwareError'                 { return 'Link Error' }
                    default                         { return $(if ($status) { $status } else { 'Error' }) }
                }
            }

            function Format-DnsFail([int]$code) {
                switch ($code) {
                    1460  { return 'Timeout' }
                    9002  { return 'Server Fail' }
                    9003  { return 'NXDOMAIN' }
                    9005  { return 'Refused' }
                    9501  { return 'No Records' }
                    1231  { return 'Unreachable' }
                    10051 { return 'Unreachable' }
                    10065 { return 'Unreachable' }
                    default { return "Error $code" }
                }
            }

            if (-not $hasAdapter) {
                return [PSCustomObject]@{
                    OverallState = 'Fail'
                    ShortStatus  = 'No Adapter'
                    DetailStatus = 'Disconnected (No Active Adapter)'
                    CheckedAt    = [DateTime]::Now
                    Gateway      = [PSCustomObject]@{ Ok = $false; State = 'Fail'; Ms = -1; Target = '--'; Text = 'No Adapter' }
                    Internet     = [PSCustomObject]@{ Ok = $false; State = 'Fail'; Ms = -1; Target = $internetTarget; Text = 'Unavailable' }
                    Dns          = [PSCustomObject]@{ Ok = $false; State = 'Fail'; Ms = -1; Target = $dnsHost; Text = 'Unavailable' }
                }
            }

            $pingsToDispose = New-Object 'System.Collections.Generic.List[System.IDisposable]'
            try {
                # 1. Start Gateway ping task (if gateway IP exists)
                $hasGatewayIp = -not [string]::IsNullOrWhiteSpace($gwIp) -and $gwIp -ne '--'
                $gwTask = $null
                if ($hasGatewayIp) {
                    try {
                        $pGw = [System.Net.NetworkInformation.Ping]::new()
                        $pingsToDispose.Add($pGw)
                        $gwTask = $pGw.SendPingAsync($gwIp, 1000)
                    } catch { }
                }

                # 2. Start Internet IP ping task(s) (bypasses DNS)
                $netTasks = @()
                $netTargets = if ($internetTarget -eq 'Auto') { @('1.1.1.1', '8.8.8.8') } else { @($internetTarget) }
                foreach ($nt in $netTargets) {
                    try {
                        $pNet = [System.Net.NetworkInformation.Ping]::new()
                        $pingsToDispose.Add($pNet)
                        $netTasks += [PSCustomObject]@{ Target = $nt; Task = $pNet.SendPingAsync($nt, 1400) }
                    } catch { }
                }

                # 3. Start DNS resolution task (live bypass-cache Win32 DnsQuery)
                $dnsTask = $null
                try {
                    $dnsTask = [Win32]::ProbeDnsAsync($dnsHost)
                } catch { }

                # Collect all tasks and wait up to 1800ms total in parallel
                $allTasks = New-Object 'System.Collections.Generic.List[System.Threading.Tasks.Task]'
                if ($gwTask) { $allTasks.Add($gwTask) }
                foreach ($ntObj in $netTasks) { if ($ntObj.Task) { $allTasks.Add($ntObj.Task) } }
                if ($dnsTask) { $allTasks.Add($dnsTask) }
                if ($allTasks.Count -gt 0) {
                    try { [void][System.Threading.Tasks.Task]::WaitAll($allTasks.ToArray(), 1800) } catch { }
                }

                # Evaluate Layer 1: Gateway
                $gwOk = $false; $gwMs = -1; $gwText = 'Failed'
                if (-not $hasGatewayIp) {
                    $gwText = 'No Gateway (DHCP)'
                } elseif ($gwTask -and $gwTask.IsCompleted -and -not $gwTask.IsFaulted -and -not $gwTask.IsCanceled) {
                    $rep = $gwTask.Result
                    if ($rep.Status -eq [System.Net.NetworkInformation.IPStatus]::Success) {
                        $gwOk = $true
                        $gwMs = [int]$rep.RoundtripTime
                        $gwText = "OK ($gwMs ms)"
                    } else {
                        $gwText = "Failed ($(Format-PingFail $rep.Status.ToString()))"
                    }
                } elseif ($gwTask -and -not $gwTask.IsCompleted) {
                    $gwText = 'Failed (Timeout)'
                } else {
                    $gwText = 'Failed (Unreachable)'
                }

                # Evaluate Layer 2: Internet
                $netOk = $false; $netMs = -1; $netTargetUsed = ($netTargets -join ' / '); $netFailReason = 'Timeout'
                foreach ($ntObj in $netTasks) {
                    $t = $ntObj.Task
                    if ($t -and $t.IsCompleted -and -not $t.IsFaulted -and -not $t.IsCanceled) {
                        $rep = $t.Result
                        if ($rep.Status -eq [System.Net.NetworkInformation.IPStatus]::Success) {
                            $rtt = [int]$rep.RoundtripTime
                            if (-not $netOk -or $rtt -lt $netMs) {
                                $netOk = $true
                                $netMs = $rtt
                                $netTargetUsed = $ntObj.Target
                            }
                        } else {
                            $netFailReason = Format-PingFail $rep.Status.ToString()
                        }
                    } elseif ($t -and $t.IsFaulted) {
                        $netFailReason = 'Unreachable'
                    }
                }
                $netText = if ($netOk) { "OK ($netMs ms)" } else { "Failed ($netFailReason)" }

                # Evaluate Layer 3: DNS
                $dnsOk = $false; $dnsMs = -1; $dnsText = 'Failed (Timeout)'
                if ($dnsTask -and $dnsTask.IsCompleted -and -not $dnsTask.IsFaulted -and -not $dnsTask.IsCanceled) {
                    $dnsRes = $dnsTask.Result
                    $dnsCode = [int]$dnsRes[0]
                    $dnsElapsed = [int]$dnsRes[1]
                    if ($dnsCode -eq 0) {
                        $dnsOk = $true
                        $dnsMs = $dnsElapsed
                        $dnsText = "OK ($dnsMs ms)"
                    } else {
                        $dnsText = "Failed ($(Format-DnsFail $dnsCode))"
                    }
                } elseif ($dnsTask -and -not $dnsTask.IsCompleted) {
                    $dnsText = 'Failed (Timeout)'
                } else {
                    $dnsText = 'Failed (Resolve Error)'
                }

                # Exact Root-Cause Diagnosis across the 3 layers
                $gwState  = if ($gwOk) { 'Ok' } else { 'Fail' }
                $netState = if ($netOk) { 'Ok' } else { 'Fail' }
                $dnsState = if ($dnsOk) { 'Ok' } else { 'Fail' }

                if ($gwOk -and $netOk -and $dnsOk) {
                    $overallState = 'Healthy'
                    $shortStatus  = 'Healthy'
                    $detailStatus = 'Healthy'
                } elseif ($gwOk -and $netOk -and -not $dnsOk) {
                    $overallState = 'Fail'
                    $shortStatus  = 'DNS Failed'
                    $detailStatus = 'DNS Resolution Failed'
                } elseif ($gwOk -and -not $netOk -and -not $dnsOk) {
                    $overallState = 'Fail'
                    $shortStatus  = 'No Internet'
                    $detailStatus = 'No Internet (ISP / Modem Down)'
                } elseif ($gwOk -and -not $netOk -and $dnsOk) {
                    $overallState = 'Warn'
                    $shortStatus  = 'ICMP Blocked'
                    $detailStatus = 'Internet Ping Blocked (DNS OK)'
                    $netState     = 'Warn'
                    $netText      = 'ICMP Blocked'
                } elseif (-not $hasGatewayIp -and -not $netOk) {
                    $overallState = 'Fail'
                    $shortStatus  = 'No Gateway'
                    $detailStatus = 'No Default Gateway (DHCP)'
                } elseif (-not $gwOk -and $netOk -and $dnsOk) {
                    $overallState = 'Warn'
                    $shortStatus  = 'Healthy'
                    $detailStatus = 'Internet OK (Gateway Blocks Ping)'
                    $gwState      = 'Warn'
                    $gwText       = 'ICMP Blocked'
                } elseif (-not $gwOk -and $netOk -and -not $dnsOk) {
                    $overallState = 'Fail'
                    $shortStatus  = 'DNS Failed'
                    $detailStatus = 'DNS Failed (Gateway Blocks Ping)'
                    $gwState      = 'Warn'
                    $gwText       = 'ICMP Blocked'
                } else {
                    $overallState = 'Fail'
                    $shortStatus  = 'Gateway Down'
                    $detailStatus = 'Gateway Unreachable (Router/Wi-Fi)'
                }

                return [PSCustomObject]@{
                    OverallState = $overallState
                    ShortStatus  = $shortStatus
                    DetailStatus = $detailStatus
                    CheckedAt    = [DateTime]::Now
                    Gateway      = [PSCustomObject]@{ Ok = $gwOk;  State = $gwState;  Ms = $gwMs;  Target = $(if ($hasGatewayIp) { $gwIp } else { '--' }); Text = $gwText }
                    Internet     = [PSCustomObject]@{ Ok = $netOk; State = $netState; Ms = $netMs; Target = $netTargetUsed; Text = $netText }
                    Dns          = [PSCustomObject]@{ Ok = $dnsOk; State = $dnsState; Ms = $dnsMs; Target = $dnsHost; Text = $dnsText }
                }
            } catch {
                return $null
            } finally {
                foreach ($d in $pingsToDispose) {
                    try { $d.Dispose() } catch { }
                }
            }
        }).AddArgument($hasAdapter).AddArgument($gwIp).AddArgument($internetTarget).AddArgument($dnsHost)

        $script:healthPs    = $ps
        $script:healthAsync = $ps.BeginInvoke()
    } catch {
        if ($ps) { $ps.Dispose() }
        $script:healthPs    = $null
        $script:healthAsync = $null
    }
}

function Check-HealthMonitorSample {
    if ($script:healthAsync -and $script:healthAsync.IsCompleted) {
        try {
            $res = $script:healthPs.EndInvoke($script:healthAsync)
            if ($res -and $res.Count -gt 0 -and $null -ne $res[0]) {
                $h = $res[0]
                $script:healthData = $h
                $script:lastHealthCheckTime = [DateTime]::Now

                # Record Internet RTT / loss into rolling Connection Quality window
                if ($h.Internet.Ok -and $h.Internet.Ms -ge 0) {
                    Record-QualityPingSample ([int]$h.Internet.Ms)
                } elseif ($h.ShortStatus -notin 'ICMP Blocked') {
                    Record-QualityPingSample -1
                }

                # Optional Outage / Recovery Native Windows Notification (debounced to 2 consecutive failures)
                if ($h.OverallState -eq 'Fail') {
                    $script:healthFailStreak++
                    if ($script:Config.HealthAlertEnabled -and $script:healthFailStreak -ge 2) {
                        if (-not $script:healthOutageAlertSent -or $script:lastHealthAlertKey -ne $h.ShortStatus) {
                            $script:healthOutageAlertSent = $true
                            $script:lastHealthAlertKey    = $h.ShortStatus
                            Show-CapNotification "NetSpeedTaskbar - $($h.ShortStatus)" "$($h.DetailStatus)`nGateway: $($h.Gateway.Text) | Internet: $($h.Internet.Text) | DNS: $($h.Dns.Text)" 'Error'
                        }
                    }
                } else {
                    if ($script:Config.HealthAlertEnabled -and $script:healthOutageAlertSent -and $h.OverallState -eq 'Healthy') {
                        Show-CapNotification "NetSpeedTaskbar - Connection Restored" "Gateway ($($h.Gateway.Text)), Internet ($($h.Internet.Text)), and DNS ($($h.Dns.Text)) are healthy." 'Info'
                    }
                    $script:healthFailStreak      = 0
                    $script:healthOutageAlertSent = $false
                    $script:lastHealthAlertKey    = ''
                }

                if ($script:updateHealthMenuUIAction) {
                    & $script:updateHealthMenuUIAction
                }
            }
        } catch { }
        finally {
            if ($script:healthPs) {
                $script:healthPs.Dispose()
                $script:healthPs    = $null
                $script:healthAsync = $null
            }
        }
    }
}

# ------------------------------------------------------------------------------
# 8c. Connection Quality Score (0-100: Latency, Jitter, Packet Loss, DNS, Link Speed)
# ------------------------------------------------------------------------------
$script:qualityPingHistory = New-Object 'System.Collections.Generic.List[int]' # >=0 = RTT ms, -1 = lost/failed
$script:currentLinkMbps    = 0.0
$script:currentQuality     = $null

function Record-QualityPingSample([int]$rttMs) {
    $script:qualityPingHistory.Add($rttMs)
    while ($script:qualityPingHistory.Count -gt 20) {
        $script:qualityPingHistory.RemoveAt(0)
    }
}

function Compute-ConnectionQualityScore {
    param([bool]$hasActiveAdapter = $true)

    if (-not $hasActiveAdapter) {
        return [PSCustomObject]@{
            Score      = 0
            Label      = 'Offline'
            Tier       = 'Offline'
            LatencyMs  = -1
            JitterMs   = -1
            LossPct    = 100.0
            DnsMs      = -1
            LinkMbps   = 0.0
        }
    }

    $h = $script:healthData

    # Hard outage checks from 3-layer Health Monitor
    if ($script:Config.HealthMonitorEnabled -and $h) {
        if ($h.ShortStatus -in 'No Adapter', 'No Gateway', 'Gateway Down') {
            return [PSCustomObject]@{
                Score     = 0
                Label     = 'Offline'
                Tier      = 'Offline'
                LatencyMs = -1
                JitterMs  = -1
                LossPct   = 100.0
                DnsMs     = -1
                LinkMbps  = $script:currentLinkMbps
            }
        }
    }

    # 1. Packet Loss & Jitter from rolling ping history (last 20 samples)
    $totalSamples = $script:qualityPingHistory.Count
    $lostCount    = 0
    $goodRtts     = New-Object 'System.Collections.Generic.List[int]'
    foreach ($v in $script:qualityPingHistory) {
        if ($v -lt 0) { $lostCount++ } else { $goodRtts.Add($v) }
    }
    $lossPct = if ($script:Config.PacketLossMonitoringEnabled -and $totalSamples -gt 0) { ($lostCount / [double]$totalSamples) * 100.0 } else { 0.0 }

    $jitterMs = -1.0
    if ($goodRtts.Count -ge 2) {
        $diffSum = 0.0
        for ($i = 1; $i -lt $goodRtts.Count; $i++) {
            $diffSum += [Math]::Abs($goodRtts[$i] - $goodRtts[$i - 1])
        }
        $jitterMs = $diffSum / ($goodRtts.Count - 1)
    } elseif ($goodRtts.Count -eq 1) {
        $jitterMs = 0.0
    }

    # 2. Latency (30 pts) - prefer Internet RTT from Health Monitor, fallback to current ping
    $latencyMs = -1
    if ($script:Config.HealthMonitorEnabled -and $h -and $h.Internet.Ok -and $h.Internet.Ms -ge 0) {
        $latencyMs = [int]$h.Internet.Ms
    } elseif ($null -ne $script:currentPing -and $script:currentPing -ge 0) {
        $latencyMs = [int]$script:currentPing
    } elseif ($goodRtts.Count -gt 0) {
        $latencyMs = $goodRtts[$goodRtts.Count - 1]
    }

    $latPts = 0.0
    if ($latencyMs -lt 0) {
        $latPts = 0.0
    } elseif ($latencyMs -le 25) {
        $latPts = 30.0
    } elseif ($latencyMs -le 200) {
        $latPts = 30.0 - (($latencyMs - 25.0) / 175.0) * 25.0
    } elseif ($latencyMs -le 400) {
        $latPts = 5.0 - (($latencyMs - 200.0) / 200.0) * 5.0
    } else {
        $latPts = 0.0
    }

    # 3. Jitter (20 pts)
    $jitPts = 18.0
    if ($jitterMs -ge 0) {
        if ($jitterMs -le 5.0) {
            $jitPts = 20.0
        } elseif ($jitterMs -le 50.0) {
            $jitPts = 20.0 - (($jitterMs - 5.0) / 45.0) * 20.0
        } else {
            $jitPts = 0.0
        }
    }

    # 4. Packet Loss (25 pts)
    $lossPts = 25.0
    if ($lossPct -le 0.0) {
        $lossPts = 25.0
    } elseif ($lossPct -le 10.0) {
        $lossPts = 25.0 - ($lossPct / 10.0) * 20.0
    } elseif ($lossPct -le 25.0) {
        $lossPts = 5.0 - (($lossPct - 10.0) / 15.0) * 5.0
    } else {
        $lossPts = 0.0
    }

    # 5. DNS Time (15 pts)
    $dnsMs  = -1
    $dnsPts = 12.0 # Neutral default if health monitor disabled or still checking
    if ($script:Config.HealthMonitorEnabled -and $h) {
        if ($h.Dns.Ok -and $h.Dns.Ms -ge 0) {
            $dnsMs = [int]$h.Dns.Ms
            if ($dnsMs -le 40) {
                $dnsPts = 15.0
            } elseif ($dnsMs -le 250) {
                $dnsPts = 15.0 - (($dnsMs - 40.0) / 210.0) * 12.0
            } elseif ($dnsMs -le 600) {
                $dnsPts = 3.0 - (($dnsMs - 250.0) / 350.0) * 3.0
            } else {
                $dnsPts = 0.0
            }
        } else {
            $dnsMs  = -1
            $dnsPts = 0.0
        }
    }

    # 6. Link Speed (10 pts)
    $linkMbps = [double]$script:currentLinkMbps
    $linkPts  = 7.0 # Neutral default if unknown
    if ($linkMbps -gt 0) {
        if ($linkMbps -ge 300.0) {
            $linkPts = 10.0
        } elseif ($linkMbps -ge 100.0) {
            $linkPts = 8.0 + (($linkMbps - 100.0) / 200.0) * 2.0
        } elseif ($linkMbps -ge 50.0) {
            $linkPts = 5.0 + (($linkMbps - 50.0) / 50.0) * 3.0
        } elseif ($linkMbps -ge 10.0) {
            $linkPts = 2.0 + (($linkMbps - 10.0) / 40.0) * 3.0
        } else {
            $linkPts = ($linkMbps / 10.0) * 2.0
        }
    }

    $rawScore = [int][Math]::Round($latPts + $jitPts + $lossPts + $dnsPts + $linkPts)
    $score    = [Math]::Max(0, [Math]::Min(100, $rawScore))

    # Apply caps when specific critical layers are failing
    if ($script:Config.HealthMonitorEnabled -and $h) {
        if ($h.ShortStatus -eq 'No Internet') {
            $score = [Math]::Min($score, 15)
        } elseif ($h.ShortStatus -eq 'DNS Failed') {
            $score = [Math]::Min($score, 35)
        }
    }

    $tier  = 'Poor'
    $label = 'Poor'
    if ($score -ge 85) {
        $tier = 'Excellent'; $label = 'Excellent'
    } elseif ($score -ge 70) {
        $tier = 'Good'; $label = 'Good'
    } elseif ($score -ge 50) {
        $tier = 'Fair'; $label = 'Fair'
    } elseif ($score -gt 0) {
        $tier = 'Poor'; $label = 'Poor'
    } else {
        $tier = 'Offline'; $label = 'Offline'
    }

    return [PSCustomObject]@{
        Score     = $score
        Label     = $label
        Tier      = $tier
        LatencyMs = $latencyMs
        JitterMs  = if ($jitterMs -ge 0) { [int][Math]::Round($jitterMs) } else { -1 }
        LossPct   = [Math]::Round($lossPct, 1)
        DnsMs     = $dnsMs
        LinkMbps  = [Math]::Round($linkMbps, 0)
    }
}

# ------------------------------------------------------------------------------
# 8d. Smart Alerts Engine (User-Defined Thresholds with Debounce & Cooldown)
# ------------------------------------------------------------------------------
$script:smartAlertState = @{
    PingStreakSec       = 0.0
    LowSpeedStreakSec   = 0.0
    DisconnectStart     = $null
    DisconnectNotified  = $false
    LastFired           = @{}
}
$script:smartAlertLog = New-Object 'System.Collections.Generic.List[PSCustomObject]'
$script:smartAlertWindow = $null
$script:smartAlertLogRefreshAction = $null

function Invoke-SmartAlertFire([string]$ruleKey, [string]$title, [string]$message, [string]$icon = 'Warning') {
    $now = [DateTime]::Now
    $cooldown = [Math]::Max(10, [int]$script:Config.AlertCooldownSeconds)
    if ($script:smartAlertState.LastFired.ContainsKey($ruleKey)) {
        if ($now.Subtract($script:smartAlertState.LastFired[$ruleKey]).TotalSeconds -lt $cooldown) {
            return $false
        }
    }
    $script:smartAlertState.LastFired[$ruleKey] = $now
    $script:smartAlertLog.Insert(0, [PSCustomObject]@{
        Time    = $now.ToString('HH:mm:ss')
        Rule    = $title
        Message = $message
        Level   = $icon
    })
    while ($script:smartAlertLog.Count -gt 15) {
        $script:smartAlertLog.RemoveAt($script:smartAlertLog.Count - 1)
    }
    Show-CapNotification "NetSpeedTaskbar - $title" $message $icon
    Add-NetworkEvent $icon $title $message
    if ($script:smartAlertLogRefreshAction) {
        try { & $script:smartAlertLogRefreshAction } catch { }
    }
    return $true
}

# ------------------------------------------------------------------------------
# 8e. Rolling Telemetry History (180 samples) & Network Event Logger
# ------------------------------------------------------------------------------
$script:analyticsHistory   = New-Object 'System.Collections.Generic.List[PSCustomObject]'
$script:networkEventLog    = New-Object 'System.Collections.Generic.List[PSCustomObject]'
$script:lastLoggedAdapter  = ''
$script:lastLoggedHealth   = ''
$script:miniDashWindow     = $null
$script:miniDashUpdateAct  = $null
$script:analyticsWindow    = $null
$script:analyticsRefreshAct = $null

function Add-NetworkEvent([string]$level, [string]$category, [string]$message) {
    $evt = [PSCustomObject]@{
        Time     = [DateTime]::Now
        TimeStr  = [DateTime]::Now.ToString('HH:mm:ss')
        Level    = if ($level) { $level } else { 'Info' } # Info, Warning, Error
        Category = $category
        Message  = $message
    }
    $script:networkEventLog.Insert(0, $evt)
    while ($script:networkEventLog.Count -gt 120) {
        $script:networkEventLog.RemoveAt($script:networkEventLog.Count - 1)
    }
}

function Record-AnalyticsSample([double]$downBps, [double]$upBps, [int]$latencyMs, [double]$lossPct, [int]$qualityScore) {
    $script:analyticsHistory.Add([PSCustomObject]@{
        Time         = [DateTime]::Now
        DownBps      = $downBps
        UpBps        = $upBps
        LatencyMs    = $latencyMs
        LossPct      = $lossPct
        QualityScore = $qualityScore
    })
    while ($script:analyticsHistory.Count -gt 3600) {
        $script:analyticsHistory.RemoveAt(0)
    }
}

Add-NetworkEvent 'Info' 'Startup' 'NetSpeedTaskbar started and began monitoring.'

function Evaluate-SmartAlerts {
    param(
        [double]$elapsedSec,
        [double]$downBytesPerSec,
        [bool]$hasActiveAdapter,
        $qualityObj
    )
    if ($elapsedSec -le 0) { $elapsedSec = 1.0 }

    # Determine whether internet is currently disconnected
    $isDisconnected = (-not $hasActiveAdapter)
    $disconnectReason = 'No Active Network Adapter'
    if (-not $isDisconnected) {
        if ($script:Config.HealthMonitorEnabled -and $script:healthData) {
            if ($script:healthData.OverallState -eq 'Fail') {
                $isDisconnected   = $true
                $disconnectReason = $script:healthData.DetailStatus
            }
        } elseif ($null -ne $script:currentPing -and $script:currentPing -eq -1) {
            $isDisconnected   = $true
            $disconnectReason = 'Ping Target Unreachable'
        }
    }

    # Rule 4: Internet disconnects for N seconds
    if ($isDisconnected) {
        if ($null -eq $script:smartAlertState.DisconnectStart) {
            $script:smartAlertState.DisconnectStart    = [DateTime]::Now
            $script:smartAlertState.DisconnectNotified = $false
        }
        $downSecs = [DateTime]::Now.Subtract($script:smartAlertState.DisconnectStart).TotalSeconds
        if ($script:Config.AlertDisconnectEnabled -and -not $script:smartAlertState.DisconnectNotified) {
            $reqSecs = [Math]::Max(5, [int]$script:Config.AlertDisconnectSeconds)
            if ($downSecs -ge $reqSecs) {
                $script:smartAlertState.DisconnectNotified = $true
                $rounded = [int][Math]::Round($downSecs)
                [void](Invoke-SmartAlertFire 'Disconnect' 'Internet Disconnected' "Disconnected for ${rounded}s ($disconnectReason)." 'Error')
            }
        }
    } else {
        if ($script:Config.AlertDisconnectEnabled -and $script:smartAlertState.DisconnectNotified) {
            $totalDown = if ($script:smartAlertState.DisconnectStart) { [int][Math]::Round([DateTime]::Now.Subtract($script:smartAlertState.DisconnectStart).TotalSeconds) } else { 0 }
            $script:smartAlertState.LastFired.Remove('DisconnectRestore')
            [void](Invoke-SmartAlertFire 'DisconnectRestore' 'Internet Restored' "Connection is back online after ${totalDown}s outage." 'Info')
        }
        $script:smartAlertState.DisconnectStart    = $null
        $script:smartAlertState.DisconnectNotified = $false
    }

    # Rule 1: Ping exceeds threshold (ms) for >= 3 consecutive seconds
    if ($script:Config.AlertPingEnabled -and -not $isDisconnected -and $qualityObj -and $qualityObj.LatencyMs -ge 0) {
        $pingThresh = [Math]::Max(10, [int]$script:Config.AlertPingThresholdMs)
        if ($qualityObj.LatencyMs -gt $pingThresh) {
            $script:smartAlertState.PingStreakSec += $elapsedSec
            if ($script:smartAlertState.PingStreakSec -ge 3.0) {
                [void](Invoke-SmartAlertFire 'HighPing' 'High Ping Alert' "Latency is $($qualityObj.LatencyMs) ms (threshold: > $pingThresh ms)." 'Warning')
                $script:smartAlertState.PingStreakSec = 0.0
            }
        } else {
            $script:smartAlertState.PingStreakSec = 0.0
        }
    } else {
        $script:smartAlertState.PingStreakSec = 0.0
    }

    # Rule 2: Packet loss exceeds threshold (%) (requires >= 5 rolling samples)
    if ($script:Config.AlertLossEnabled -and -not $isDisconnected -and $qualityObj -and $script:qualityPingHistory.Count -ge 5) {
        $lossThresh = [Math]::Max(0.1, [double]$script:Config.AlertLossThresholdPct)
        if ($qualityObj.LossPct -gt $lossThresh) {
            [void](Invoke-SmartAlertFire 'PacketLoss' 'Packet Loss Alert' ("Packet loss reached {0:0.#}% (threshold: > {1:0.#}%)." -f $qualityObj.LossPct, $lossThresh) 'Warning')
        }
    }

    # Rule 3: Download speed drops below threshold (Mbps) for >= 5 consecutive seconds
    if ($script:Config.AlertLowSpeedEnabled -and -not $isDisconnected) {
        $speedThreshMbps = [Math]::Max(0.1, [double]$script:Config.AlertLowSpeedThresholdMbps)
        $downMbps        = ($downBytesPerSec * 8.0) / 1000000.0
        $isActivelyDownloading = (-not $script:Config.AlertLowSpeedActiveOnly) -or ($downBytesPerSec -ge 51200.0) # >= 50 KB/s

        if ($isActivelyDownloading -and $downMbps -lt $speedThreshMbps) {
            $script:smartAlertState.LowSpeedStreakSec += $elapsedSec
            if ($script:smartAlertState.LowSpeedStreakSec -ge 5.0) {
                [void](Invoke-SmartAlertFire 'LowSpeed' 'Low Download Speed' ("Download speed dropped to {0:0.##} Mbps (threshold: < {1:0.##} Mbps)." -f $downMbps, $speedThreshMbps) 'Warning')
                $script:smartAlertState.LowSpeedStreakSec = 0.0
            }
        } else {
            $script:smartAlertState.LowSpeedStreakSec = 0.0
        }
    } else {
        $script:smartAlertState.LowSpeedStreakSec = 0.0
    }
}

# ------------------------------------------------------------------------------
# 9. Windows 11 Dark Context Menu
$menu = New-Object System.Windows.Controls.ContextMenu
$menu.Resources = $win.Resources
$menu.Style     = $win.FindResource([System.Windows.Controls.ContextMenu])

# Auto-dismiss ContextMenu when clicking any leaf MenuItem (unless tagged NoDismiss)
$menu.AddHandler([System.Windows.Controls.MenuItem]::ClickEvent, [System.Windows.RoutedEventHandler]{
    param($s, $e)
    if ($e.OriginalSource -is [System.Windows.Controls.MenuItem]) {
        $mi = [System.Windows.Controls.MenuItem]$e.OriginalSource
        if (-not $mi.HasItems -and $mi.Tag -ne 'NoDismiss') {
            $menu.IsOpen = $false
        }
    }
})

# Lock Position
$menuLock = New-Object System.Windows.Controls.MenuItem
$menuLock.Header = 'Lock Position'
$menuLock.IsCheckable = $true
$menuLock.IsChecked   = [bool]$script:Config.Locked
$menuLock.Add_Click({
    $script:Config.Locked = $menuLock.IsChecked
    Save-Config
})
$menu.Items.Add($menuLock) | Out-Null

# Auto-Hide in Fullscreen / Games (uncheck to Force-Show)
$script:isAutoHidden = $false

function Update-FullscreenAutoHide {
    try {
        if ($script:hwnd -eq [IntPtr]::Zero) { return }
        if (-not $script:Config.ShowTaskbarWidget) {
            if ($win.Visibility -ne [System.Windows.Visibility]::Hidden) {
                $win.Visibility = [System.Windows.Visibility]::Hidden
            }
            return
        }
        if (-not $script:Config.AutoHideFullscreen) {
            if ($script:isAutoHidden) {
                $script:isAutoHidden = $false
                $win.Visibility = [System.Windows.Visibility]::Visible
                [Win32]::ForceTopmost($script:hwnd)
            }
            return
        }

        # Don't auto-hide while the user has the right-click menu open
        if ($menu -and $menu.IsOpen) { return }

        $fsActive = [Win32]::IsFullscreenOnWidgetMonitor($script:hwnd)
        if ($fsActive -and -not $script:isAutoHidden) {
            $script:isAutoHidden = $true
            $win.Visibility = [System.Windows.Visibility]::Hidden
        } elseif (-not $fsActive -and $script:isAutoHidden) {
            $script:isAutoHidden = $false
            $win.Visibility = [System.Windows.Visibility]::Visible
            [Win32]::ForceTopmost($script:hwnd)
        }
    } catch { }
}

$menuAutoHideFs = New-Object System.Windows.Controls.MenuItem
$menuAutoHideFs.Header      = 'Auto-Hide in Fullscreen / Games'
$menuAutoHideFs.IsCheckable = $true
$menuAutoHideFs.IsChecked   = [bool]$script:Config.AutoHideFullscreen
$menuAutoHideFs.ToolTip     = 'Uncheck to force-show the widget over fullscreen videos and games'
$menuAutoHideFs.Add_Click({
    $script:Config.AutoHideFullscreen = $menuAutoHideFs.IsChecked
    Save-Config
    Update-FullscreenAutoHide
})
$menu.Items.Add($menuAutoHideFs) | Out-Null

# ------------------------------------------------------------------------------
# Click-Through Mode (WS_EX_TRANSPARENT) & Persistent System Tray Icon
# ------------------------------------------------------------------------------
$script:trayIcon = $null

function Get-AppTrayIcon {
    try {
        $icoPath = Join-Path $script:ScriptDir 'NetSpeedIcon.ico'
        if (Test-Path $icoPath) {
            return New-Object System.Drawing.Icon($icoPath)
        }
        $exePath = Join-Path $script:ScriptDir 'NetSpeedTaskbar.exe'
        if (Test-Path $exePath) {
            return [System.Drawing.Icon]::ExtractAssociatedIcon($exePath)
        }
    } catch { }
    return [System.Drawing.SystemIcons]::Application
}

function Apply-ClickThroughStyle([bool]$enabled) {
    if ($script:hwnd -eq [IntPtr]::Zero) { return }
    try {
        $exStyle = [Win32]::GetWindowLong($script:hwnd, [Win32]::GWL_EXSTYLE).ToInt64()
        if ($enabled) {
            $exStyle = $exStyle -bor [Win32]::WS_EX_TRANSPARENT
        } else {
            $exStyle = $exStyle -band (-bnot [long][Win32]::WS_EX_TRANSPARENT)
        }
        [Win32]::SetWindowLong($script:hwnd, [Win32]::GWL_EXSTYLE, [IntPtr]$exStyle) | Out-Null
    } catch { }
}

function Ensure-TrayIconInitialized {
    if ($null -ne $script:trayIcon) { return }
    $ti = New-Object System.Windows.Forms.NotifyIcon
    $ti.Icon = Get-AppTrayIcon
    $ti.Text = 'NetSpeedTaskbar'
    $ti.Add_MouseUp({
        param($s, $e)
        if ($e.Button -eq [System.Windows.Forms.MouseButtons]::Right) {
            try {
                $win.Dispatcher.BeginInvoke([Action]{
                    try {
                        if ($script:hwnd -ne [IntPtr]::Zero) {
                            [Win32]::SetForegroundWindow($script:hwnd) | Out-Null
                        }
                        $menu.PlacementTarget = $null
                        $menu.Placement       = [System.Windows.Controls.Primitives.PlacementMode]::MousePoint
                        $menu.IsOpen          = $true
                    } catch { }
                }) | Out-Null
            } catch { }
        } elseif ($e.Button -eq [System.Windows.Forms.MouseButtons]::Left) {
            try {
                $win.Dispatcher.BeginInvoke([Action]{
                    Set-TaskbarWidgetVisible (-not [bool]$script:Config.ShowTaskbarWidget) $true
                }) | Out-Null
            } catch { }
        }
    })
    $script:trayIcon = $ti
}

function Set-TrayIconVisible([bool]$visible, [bool]$save = $true) {
    if (-not $visible) {
        # Safety guard: disabling tray icon while Click-Through or Widget Hidden would leave no way to open the menu
        if ($script:Config.ClickThrough) {
            $script:Config.ClickThrough = $false
            Apply-ClickThroughStyle $false
            if ($menuClickThrough) { $menuClickThrough.IsChecked = $false }
        }
        if (-not $script:Config.ShowTaskbarWidget) {
            $script:Config.ShowTaskbarWidget = $true
            if ($menuShowWidget) { $menuShowWidget.IsChecked = $true }
            if (-not $script:isAutoHidden) {
                $win.Visibility = [System.Windows.Visibility]::Visible
                if ($script:hwnd -ne [IntPtr]::Zero) { [Win32]::ForceTopmost($script:hwnd) }
            }
        }
    }

    $script:Config.ShowTrayIcon = $visible
    if ($visible) {
        Ensure-TrayIconInitialized
        $script:trayIcon.Visible = $true
    } elseif ($null -ne $script:trayIcon) {
        $script:trayIcon.Visible = $false
    }
    if ($menuTrayIcon) { $menuTrayIcon.IsChecked = $visible }
    if ($save) { Save-Config }
}

function Set-ClickThroughMode([bool]$enabled, [bool]$save = $true) {
    $script:Config.ClickThrough = $enabled
    Apply-ClickThroughStyle $enabled
    if ($enabled -and -not $script:Config.ShowTrayIcon) {
        # Auto-enable tray icon so the user can always right-click to access the menu
        Set-TrayIconVisible $true $false
    }
    if ($menuClickThrough) { $menuClickThrough.IsChecked = $enabled }
    if ($save) { Save-Config }
}

function Set-TaskbarWidgetVisible([bool]$visible, [bool]$save = $true) {
    if (-not $visible -and -not $script:Config.ShowTrayIcon) {
        # Auto-enable tray icon if user hides the floating widget
        Set-TrayIconVisible $true $false
    }
    $script:Config.ShowTaskbarWidget = $visible
    if ($visible) {
        if (-not $script:isAutoHidden) {
            $win.Visibility = [System.Windows.Visibility]::Visible
            if ($script:hwnd -ne [IntPtr]::Zero) { [Win32]::ForceTopmost($script:hwnd) }
        }
    } else {
        $win.Visibility = [System.Windows.Visibility]::Hidden
    }
    if ($menuShowWidget) { $menuShowWidget.IsChecked = $visible }
    if ($save) { Save-Config }
}

$menuClickThrough = New-Object System.Windows.Controls.MenuItem
$menuClickThrough.Header      = 'Click-Through Mode'
$menuClickThrough.IsCheckable = $true
$menuClickThrough.IsChecked   = [bool]$script:Config.ClickThrough
$menuClickThrough.ToolTip     = 'Clicks pass through the widget (auto-enables System Tray Icon for menu access)'
$menuClickThrough.Add_Click({
    Set-ClickThroughMode $menuClickThrough.IsChecked $true
})
$menu.Items.Add($menuClickThrough) | Out-Null

$menuTrayIcon = New-Object System.Windows.Controls.MenuItem
$menuTrayIcon.Header      = 'Show System Tray Icon'
$menuTrayIcon.IsCheckable = $true
$menuTrayIcon.IsChecked   = [bool]$script:Config.ShowTrayIcon
$menuTrayIcon.ToolTip     = 'Show icon in the system tray (right-click opens this menu; left-click toggles widget)'
$menuTrayIcon.Add_Click({
    Set-TrayIconVisible $menuTrayIcon.IsChecked $true
})
$menu.Items.Add($menuTrayIcon) | Out-Null

$menuShowWidget = New-Object System.Windows.Controls.MenuItem
$menuShowWidget.Header      = 'Show Taskbar Widget'
$menuShowWidget.IsCheckable = $true
$menuShowWidget.IsChecked   = [bool]$script:Config.ShowTaskbarWidget
$menuShowWidget.ToolTip     = 'Uncheck to run in System Tray Icon-only mode'
$menuShowWidget.Add_Click({
    Set-TaskbarWidgetVisible $menuShowWidget.IsChecked $true
})
$menu.Items.Add($menuShowWidget) | Out-Null

# Snap to Taskbar Submenu (Dynamic Multi-Monitor aware)
$menuSnap = New-Object System.Windows.Controls.MenuItem
$menuSnap.Header = 'Snap to Taskbar'

function Populate-SnapMenu {
    $menuSnap.Items.Clear()

    $snapPrimaryItem = New-Object System.Windows.Controls.MenuItem
    $snapPrimaryItem.Header = 'Snap to Primary Monitor'
    $snapPrimaryItem.Add_Click({ Snap-ToPrimaryTaskbar })
    $menuSnap.Items.Add($snapPrimaryItem) | Out-Null

    $snapCurrentItem = New-Object System.Windows.Controls.MenuItem
    $snapCurrentItem.Header = 'Snap to Current Screen'
    $snapCurrentItem.Add_Click({ Snap-ToTaskbar (Get-CurrentScreen) })
    $menuSnap.Items.Add($snapCurrentItem) | Out-Null

    try {
        $screens = [System.Windows.Forms.Screen]::AllScreens
        if ($screens.Count -gt 1) {
            $menuSnap.Items.Add((New-Object System.Windows.Controls.Separator)) | Out-Null
            for ($si = 0; $si -lt $screens.Count; $si++) {
                $scr = $screens[$si]
                $itemScr = New-Object System.Windows.Controls.MenuItem
                $primLabel = if ($scr.Primary) { ' (Primary)' } else { '' }
                $itemScr.Header = "Monitor $($si + 1)$primLabel - $($scr.Bounds.Width)x$($scr.Bounds.Height)"
                $itemScr.Tag = $scr.DeviceName
                $itemScr.Add_Click({
                    param($s, $e)
                    $target = Find-ScreenByDeviceName ([string]$s.Tag)
                    if ($target) { Snap-ToTaskbar $target }
                })
                $menuSnap.Items.Add($itemScr) | Out-Null
            }
        }
    } catch { }
}
Populate-SnapMenu
$menuSnap.Add_SubmenuOpened({ Populate-SnapMenu })
$menu.Items.Add($menuSnap) | Out-Null

# Pin to Specific Monitor Submenu (Per-Monitor Position + Disconnect Fallback)
$menuPinMonitor = New-Object System.Windows.Controls.MenuItem
$menuPinMonitor.Header = 'Pin to Monitor'

function Populate-PinMonitorMenu {
    $menuPinMonitor.Items.Clear()
    $curPin = [string]$script:Config.PinnedMonitor

    $itemAutoPin = New-Object System.Windows.Controls.MenuItem
    $itemAutoPin.Header    = 'Auto (Unpinned - Remember Last Monitor)'
    $itemAutoPin.IsChecked = [string]::IsNullOrWhiteSpace($curPin)
    $itemAutoPin.Add_Click({
        $script:Config.PinnedMonitor = ''
        Save-Config
    })
    $menuPinMonitor.Items.Add($itemAutoPin) | Out-Null
    $menuPinMonitor.Items.Add((New-Object System.Windows.Controls.Separator)) | Out-Null

    $pinnedFound = $false
    try {
        $screens = [System.Windows.Forms.Screen]::AllScreens
        for ($si = 0; $si -lt $screens.Count; $si++) {
            $scr = $screens[$si]
            $dev = $scr.DeviceName
            $isPinned = ($curPin -eq $dev)
            if ($isPinned) { $pinnedFound = $true }
            $primLabel = if ($scr.Primary) { ' (Primary)' } else { '' }
            $itemPin = New-Object System.Windows.Controls.MenuItem
            $itemPin.Header    = "Monitor $($si + 1)$primLabel - $($scr.Bounds.Width)x$($scr.Bounds.Height)"
            $itemPin.Tag       = $dev
            $itemPin.IsChecked = $isPinned
            $itemPin.Add_Click({
                param($s, $e)
                $devName = [string]$s.Tag
                $script:Config.PinnedMonitor = $devName
                $target = Find-ScreenByDeviceName $devName
                if ($target) {
                    Restore-PositionOnScreen -targetScreen $target -persist $true
                    Save-PerMonitorPosition -screen $target -saveNow $true
                } else {
                    Save-Config
                }
            })
            $menuPinMonitor.Items.Add($itemPin) | Out-Null
        }
    } catch { }

    if (-not [string]::IsNullOrWhiteSpace($curPin) -and -not $pinnedFound) {
        $menuPinMonitor.Items.Add((New-Object System.Windows.Controls.Separator)) | Out-Null
        $itemDisc = New-Object System.Windows.Controls.MenuItem
        $itemDisc.Header    = "Pinned: $curPin (Disconnected - Fallback Active)"
        $itemDisc.IsChecked = $true
        $itemDisc.IsEnabled = $false
        $menuPinMonitor.Items.Add($itemDisc) | Out-Null
    }
}
Populate-PinMonitorMenu
$menuPinMonitor.Add_SubmenuOpened({ Populate-PinMonitorMenu })
$menu.Items.Add($menuPinMonitor) | Out-Null

# Click Shortcuts Submenu
$menuActions = New-Object System.Windows.Controls.MenuItem
$menuActions.Header = 'Click Shortcuts'

$actionOptions = @(
    @{ Id = 'Dashboard';       Name = 'Open NetSpeedTaskbar Dashboard' },
    @{ Id = 'TaskMgr';         Name = 'Task Manager (Performance)' },
    @{ Id = 'Analytics';       Name = 'Traffic Analytics (Dashboard)' },
    @{ Id = 'MiniDash';        Name = 'Toggle Floating Mini Dashboard' },
    @{ Id = 'AppUsage';        Name = 'Per-App Data Usage History' },
    @{ Id = 'NetworkSettings'; Name = 'Windows Network Settings' },
    @{ Id = 'Connections';     Name = 'Network Connections (ncpa.cpl)' },
    @{ Id = 'Snap';            Name = 'Snap to Taskbar' }
)

# Double-Click Submenu
$menuDoubleClick = New-Object System.Windows.Controls.MenuItem
$menuDoubleClick.Header = 'Double-Click Action'
foreach ($opt in $actionOptions) {
    $itemOpt = New-Object System.Windows.Controls.MenuItem
    $itemOpt.Header = $opt.Name
    $itemOpt.Tag    = $opt.Id
    $itemOpt.IsChecked = ($script:Config.DoubleClickAction -eq $opt.Id)
    $itemOpt.Add_Click({
        param($s, $e)
        $script:Config.DoubleClickAction = $s.Tag
        Save-Config
        foreach ($sub in $menuDoubleClick.Items) { $sub.IsChecked = ($sub.Tag -eq $s.Tag) }
    })
    $menuDoubleClick.Items.Add($itemOpt) | Out-Null
}
$menuActions.Items.Add($menuDoubleClick) | Out-Null

# Middle-Click Submenu
$menuMiddleClick = New-Object System.Windows.Controls.MenuItem
$menuMiddleClick.Header = 'Middle-Click Action'
foreach ($opt in $actionOptions) {
    $itemOpt = New-Object System.Windows.Controls.MenuItem
    $itemOpt.Header = $opt.Name
    $itemOpt.Tag    = $opt.Id
    $itemOpt.IsChecked = ($script:Config.MiddleClickAction -eq $opt.Id)
    $itemOpt.Add_Click({
        param($s, $e)
        $script:Config.MiddleClickAction = $s.Tag
        Save-Config
        foreach ($sub in $menuMiddleClick.Items) { $sub.IsChecked = ($sub.Tag -eq $s.Tag) }
    })
    $menuMiddleClick.Items.Add($itemOpt) | Out-Null
}
$menuActions.Items.Add($menuMiddleClick) | Out-Null

$menu.Items.Add((New-Object System.Windows.Controls.Separator)) | Out-Null

function Get-AdapterCategory($iface) {
    if ($null -eq $iface) { return 'Physical' }
    $desc = [string]$iface.Description
    $name = [string]$iface.Name
    $type = [string]$iface.NetworkInterfaceType
    $text = "$name $desc"

    if ($type -eq 'Ppp' -or $type -eq 'Tunnel' -or
        $text -match '(?i)\b(WireGuard|OpenVPN|Wintun|NordLynx|Mullvad|ProtonVPN|ExpressVPN|Surfshark|AnyConnect|Fortinet|PANGP|GlobalProtect|Pulse Secure|Check Point|Cloudflare|WARP|Tailscale|ZeroTier|Cisco|IKEv2|L2TP|PPTP|SSTP|VPN)\b') {
        return 'VPN'
    }
    if ($type -eq 'Loopback' -or
        $text -match '(?i)(Hyper-V|vEthernet|\bWSL\b|VMware|VirtualBox|TAP-Windows|Npcap|\bWFP\b|Virtual|Pseudo|Loopback|Bluetooth|Teredo|6to4|ISATAP|KM-TEST)') {
        return 'Virtual'
    }
    return 'Physical'
}

# Network Adapter Submenu
$menuAdapter = New-Object System.Windows.Controls.MenuItem
$menuAdapter.Header = 'Network Adapter'

function Update-AdapterMenu {
    $menuAdapter.Items.Clear()

    # Option: Auto
    $itemAuto = New-Object System.Windows.Controls.MenuItem
    $itemAuto.Header = 'Auto (Active Gateway)'
    $itemAuto.Tag    = 'Auto'
    $itemAuto.IsChecked = ($script:Config.Adapter -eq 'Auto')
    $itemAuto.Add_Click({
        param($s, $e)
        $script:Config.Adapter = 'Auto'
        $script:prevTotals = Get-NetworkTotals
        $script:prevIfaceKey = [string]$script:prevTotals[2]
        $script:stopwatch.Restart()
        Save-Config
        Update-AdapterMenu
    })
    $menuAdapter.Items.Add($itemAuto) | Out-Null

    # Option: All
    $itemAll = New-Object System.Windows.Controls.MenuItem
    $itemAll.Header = 'All Physical Adapters'
    $itemAll.Tag    = 'All'
    $itemAll.IsChecked = ($script:Config.Adapter -eq 'All')
    $itemAll.Add_Click({
        param($s, $e)
        $script:Config.Adapter = 'All'
        $script:prevTotals = Get-NetworkTotals
        $script:prevIfaceKey = [string]$script:prevTotals[2]
        $script:stopwatch.Restart()
        Save-Config
        Update-AdapterMenu
    })
    $menuAdapter.Items.Add($itemAll) | Out-Null

    $menuAdapter.Items.Add((New-Object System.Windows.Controls.Separator)) | Out-Null

    # Dynamically enumerate non-loopback adapters (including VPN tunnels, tagged by category)
    try {
        $ifaces = [Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces() |
            Where-Object { $_.NetworkInterfaceType -ne 'Loopback' } |
            Sort-Object -Property OperationalStatus, Name -Descending

        foreach ($iface in $ifaces) {
            $cat = Get-AdapterCategory $iface
            $catTag = if ($cat -eq 'VPN') { ' [VPN]' } elseif ($cat -eq 'Virtual') { ' [Virtual]' } else { '' }
            $statusStr = if ($iface.OperationalStatus -eq 'Up') { '' } else { ' (Offline)' }
            $item = New-Object System.Windows.Controls.MenuItem
            $item.Header = "$($iface.Name)$catTag$statusStr"
            $item.Tag    = $iface.Name
            $item.IsChecked = ($script:Config.Adapter -eq $iface.Name)
            $item.Add_Click({
                param($s, $e)
                $script:Config.Adapter = $s.Tag
                $script:prevTotals = Get-NetworkTotals
                $script:prevIfaceKey = [string]$script:prevTotals[2]
                $script:stopwatch.Restart()
                Save-Config
                Update-AdapterMenu
            })
            $menuAdapter.Items.Add($item) | Out-Null
        }
    } catch { }
}
Update-AdapterMenu
$menu.Items.Add($menuAdapter) | Out-Null

# Speed Unit Submenu (Bits vs Bytes)
$menuUnit = New-Object System.Windows.Controls.MenuItem
$menuUnit.Header = 'Speed Unit'

$unitBytesItem = New-Object System.Windows.Controls.MenuItem
$unitBytesItem.Header = 'Bytes/s (KB/s, MB/s)'
$unitBytesItem.IsChecked = ($script:Config.SpeedUnit -ne 'Bits')

$unitBitsItem = New-Object System.Windows.Controls.MenuItem
$unitBitsItem.Header = 'Bits/s (Kbps, Mbps)'
$unitBitsItem.IsChecked = ($script:Config.SpeedUnit -eq 'Bits')

$unitBytesItem.Add_Click({
    $script:Config.SpeedUnit = 'Bytes'
    $unitBytesItem.IsChecked = $true
    $unitBitsItem.IsChecked  = $false
    Save-Config
})
$unitBitsItem.Add_Click({
    $script:Config.SpeedUnit = 'Bits'
    $unitBytesItem.IsChecked = $false
    $unitBitsItem.IsChecked  = $true
    Save-Config
})
$menuUnit.Items.Add($unitBytesItem) | Out-Null
$menuUnit.Items.Add($unitBitsItem) | Out-Null
$menu.Items.Add($menuUnit) | Out-Null

# Ping / Latency Target Submenu
$menuPing = New-Object System.Windows.Controls.MenuItem
$menuPing.Header = 'Ping / Latency Target'

$pingTargets = @(
    @{ Id = 'Gateway'; Name = 'Local Router / Gateway (0 MB Internet - Free)' },
    @{ Id = '8.8.8.8'; Name = 'Google DNS (8.8.8.8)' },
    @{ Id = '1.1.1.1'; Name = 'Cloudflare DNS (1.1.1.1)' },
    @{ Id = 'Off';     Name = 'Disabled (Save Battery & Data)' }
)

function Update-PingMenuChecks {
    $cur = if ($script:Config.PingTarget) { $script:Config.PingTarget } else { 'Gateway' }
    foreach ($item in $menuPing.Items) {
        if ($item -is [System.Windows.Controls.MenuItem]) {
            if ($item.Tag -eq 'Custom') {
                $item.IsChecked = ($cur -notin 'Gateway', '8.8.8.8', '1.1.1.1', 'Off')
            } else {
                $item.IsChecked = ($item.Tag -eq $cur)
            }
        }
    }
}

foreach ($pt in $pingTargets) {
    $itemPt = New-Object System.Windows.Controls.MenuItem
    $itemPt.Header = $pt.Name
    $itemPt.Tag    = $pt.Id
    $itemPt.IsChecked = (($script:Config.PingTarget -eq $pt.Id) -or (-not $script:Config.PingTarget -and $pt.Id -eq 'Gateway'))
    $itemPt.Add_Click({
        param($s, $e)
        $script:Config.PingTarget = $s.Tag
        $script:currentPing = $null
        Save-Config
        Update-PingMenuChecks
    })
    $menuPing.Items.Add($itemPt) | Out-Null
}

$itemPingCustom = New-Object System.Windows.Controls.MenuItem
$itemPingCustom.Header = 'Custom IP / Host...'
$itemPingCustom.Tag    = 'Custom'
$itemPingCustom.Add_Click({
    try {
        $curVal = if ($script:Config.PingTarget -notin 'Gateway', '8.8.8.8', '1.1.1.1', 'Off') { $script:Config.PingTarget } else { '8.8.4.4' }
        $inputVal = [Microsoft.VisualBasic.Interaction]::InputBox(
            "Enter target IP address or hostname to ping:`n(e.g. 192.168.1.1, 8.8.8.8, 1.1.1.1, or router IP)",
            "NetSpeedTaskbar - Set Ping Target",
            $curVal.ToString()
        )
        if (-not [string]::IsNullOrWhiteSpace($inputVal)) {
            $script:Config.PingTarget = $inputVal.Trim()
            $script:currentPing = $null
            Save-Config
            Update-PingMenuChecks
        }
    } catch { }
})
$menuPing.Items.Add((New-Object System.Windows.Controls.Separator)) | Out-Null
$menuPing.Items.Add($itemPingCustom) | Out-Null

$menuPing.Add_SubmenuOpened({
    Update-PingMenuChecks
})

$menu.Items.Add($menuPing) | Out-Null

# Internet Health Monitor Submenu (3-Layer Check: Gateway, Internet, DNS)
$menuHealth = New-Object System.Windows.Controls.MenuItem
$menuHealth.Header = 'Internet Health Monitor'

$itemHealthQuality = New-Object System.Windows.Controls.MenuItem
$itemHealthQuality.Header    = 'Quality:  Checking...'
$itemHealthQuality.IsEnabled = $false

$itemHealthOverall = New-Object System.Windows.Controls.MenuItem
$itemHealthOverall.Header    = 'Status: Checking...'
$itemHealthOverall.IsEnabled = $false

$itemHealthGw = New-Object System.Windows.Controls.MenuItem
$itemHealthGw.Header    = 'Gateway:  Checking...'
$itemHealthGw.IsEnabled = $false

$itemHealthNet = New-Object System.Windows.Controls.MenuItem
$itemHealthNet.Header    = 'Internet: Checking...'
$itemHealthNet.IsEnabled = $false

$itemHealthDns = New-Object System.Windows.Controls.MenuItem
$itemHealthDns.Header    = 'DNS:      Checking...'
$itemHealthDns.IsEnabled = $false

$itemHealthEnable = New-Object System.Windows.Controls.MenuItem
$itemHealthEnable.Header      = 'Enable Health Monitor'
$itemHealthEnable.IsCheckable = $true
$itemHealthEnable.IsChecked   = [bool]$script:Config.HealthMonitorEnabled
$itemHealthEnable.Add_Click({
    $script:Config.HealthMonitorEnabled = $itemHealthEnable.IsChecked
    Save-Config
    if ($script:Config.HealthMonitorEnabled) {
        $script:healthData = $null
        Start-HealthMonitorSample $true
    } else {
        $script:healthData = $null
        $script:healthFailStreak = 0
        $script:healthOutageAlertSent = $false
    }
    if ($script:updateHealthMenuUIAction) { & $script:updateHealthMenuUIAction }
})

$itemHealthAlert = New-Object System.Windows.Controls.MenuItem
$itemHealthAlert.Header      = 'Alert on Outage / Recovery'
$itemHealthAlert.IsCheckable = $true
$itemHealthAlert.IsChecked   = [bool]$script:Config.HealthAlertEnabled
$itemHealthAlert.Add_Click({
    $script:Config.HealthAlertEnabled = $itemHealthAlert.IsChecked
    Save-Config
})

$itemHealthCheckNow = New-Object System.Windows.Controls.MenuItem
$itemHealthCheckNow.Header = 'Check Now'
$itemHealthCheckNow.Tag    = 'NoDismiss'
$itemHealthCheckNow.Add_Click({
    if (-not $script:Config.HealthMonitorEnabled) {
        $script:Config.HealthMonitorEnabled = $true
        $itemHealthEnable.IsChecked = $true
        Save-Config
    }
    $itemHealthOverall.Header = 'Status: Checking all 3 layers...'
    Start-HealthMonitorSample $true
})

# Internet Probe IP Submenu
$menuHealthNetTarget = New-Object System.Windows.Controls.MenuItem
$menuHealthNetTarget.Header = 'Internet Probe Target'

$healthNetTargets = @(
    @{ Id = 'Auto';    Name = 'Auto (1.1.1.1 + 8.8.8.8 Failover)' },
    @{ Id = '1.1.1.1'; Name = 'Cloudflare (1.1.1.1)' },
    @{ Id = '8.8.8.8'; Name = 'Google (8.8.8.8)' }
)

function Update-HealthSubmenuChecks {
    $curNet = if ($script:Config.HealthInternetTarget) { $script:Config.HealthInternetTarget } else { 'Auto' }
    foreach ($it in $menuHealthNetTarget.Items) {
        if ($it -is [System.Windows.Controls.MenuItem]) {
            if ($it.Tag -eq 'Custom') {
                $it.IsChecked = ($curNet -notin 'Auto', '1.1.1.1', '8.8.8.8')
            } else {
                $it.IsChecked = ($it.Tag -eq $curNet)
            }
        }
    }
    $curDns = if ($script:Config.HealthDnsHost) { $script:Config.HealthDnsHost } else { 'dns.msftncsi.com' }
    foreach ($it in $menuHealthDnsHost.Items) {
        if ($it -is [System.Windows.Controls.MenuItem]) {
            if ($it.Tag -eq 'Custom') {
                $it.IsChecked = ($curDns -notin 'dns.msftncsi.com', 'cloudflare.com', 'google.com')
            } else {
                $it.IsChecked = ($it.Tag -eq $curDns)
            }
        }
    }
}

foreach ($nt in $healthNetTargets) {
    $itNt = New-Object System.Windows.Controls.MenuItem
    $itNt.Header = $nt.Name
    $itNt.Tag    = $nt.Id
    $itNt.Add_Click({
        param($s, $e)
        $script:Config.HealthInternetTarget = $s.Tag
        Save-Config
        Update-HealthSubmenuChecks
        Start-HealthMonitorSample $true
    })
    $menuHealthNetTarget.Items.Add($itNt) | Out-Null
}
$itemHealthNetCustom = New-Object System.Windows.Controls.MenuItem
$itemHealthNetCustom.Header = 'Custom IP...'
$itemHealthNetCustom.Tag    = 'Custom'
$itemHealthNetCustom.Add_Click({
    try {
        $curVal = if ($script:Config.HealthInternetTarget -notin 'Auto', '1.1.1.1', '8.8.8.8') { $script:Config.HealthInternetTarget } else { '9.9.9.9' }
        $inputVal = [Microsoft.VisualBasic.Interaction]::InputBox(
            "Enter raw IP address to probe Internet connectivity (bypasses DNS):`n(e.g. 1.1.1.1, 8.8.8.8, 9.9.9.9)",
            "NetSpeedTaskbar - Internet Probe IP",
            $curVal.ToString()
        )
        if (-not [string]::IsNullOrWhiteSpace($inputVal)) {
            $script:Config.HealthInternetTarget = $inputVal.Trim()
            Save-Config
            Update-HealthSubmenuChecks
            Start-HealthMonitorSample $true
        }
    } catch { }
})
$menuHealthNetTarget.Items.Add((New-Object System.Windows.Controls.Separator)) | Out-Null
$menuHealthNetTarget.Items.Add($itemHealthNetCustom) | Out-Null

# DNS Test Host Submenu
$menuHealthDnsHost = New-Object System.Windows.Controls.MenuItem
$menuHealthDnsHost.Header = 'DNS Test Hostname'

$healthDnsHosts = @(
    @{ Id = 'dns.msftncsi.com'; Name = 'dns.msftncsi.com (Windows NCSI)' },
    @{ Id = 'cloudflare.com';   Name = 'cloudflare.com' },
    @{ Id = 'google.com';       Name = 'google.com' }
)
foreach ($dh in $healthDnsHosts) {
    $itDh = New-Object System.Windows.Controls.MenuItem
    $itDh.Header = $dh.Name
    $itDh.Tag    = $dh.Id
    $itDh.Add_Click({
        param($s, $e)
        $script:Config.HealthDnsHost = $s.Tag
        Save-Config
        Update-HealthSubmenuChecks
        Start-HealthMonitorSample $true
    })
    $menuHealthDnsHost.Items.Add($itDh) | Out-Null
}
$itemHealthDnsCustom = New-Object System.Windows.Controls.MenuItem
$itemHealthDnsCustom.Header = 'Custom Hostname...'
$itemHealthDnsCustom.Tag    = 'Custom'
$itemHealthDnsCustom.Add_Click({
    try {
        $curVal = if ($script:Config.HealthDnsHost -notin 'dns.msftncsi.com', 'cloudflare.com', 'google.com') { $script:Config.HealthDnsHost } else { 'microsoft.com' }
        $inputVal = [Microsoft.VisualBasic.Interaction]::InputBox(
            "Enter domain hostname to test live DNS resolution:`n(e.g. dns.msftncsi.com, cloudflare.com, google.com)",
            "NetSpeedTaskbar - DNS Test Hostname",
            $curVal.ToString()
        )
        if (-not [string]::IsNullOrWhiteSpace($inputVal)) {
            $script:Config.HealthDnsHost = $inputVal.Trim()
            Save-Config
            Update-HealthSubmenuChecks
            Start-HealthMonitorSample $true
        }
    } catch { }
})
$menuHealthDnsHost.Items.Add((New-Object System.Windows.Controls.Separator)) | Out-Null
$menuHealthDnsHost.Items.Add($itemHealthDnsCustom) | Out-Null

function Update-HealthMenuUI {
    $itemHealthEnable.IsChecked = [bool]$script:Config.HealthMonitorEnabled
    $itemHealthAlert.IsChecked  = [bool]$script:Config.HealthAlertEnabled
    if ($script:currentQuality) {
        $q = $script:currentQuality
        $jitStr = if ($q.JitterMs -ge 0) { "$($q.JitterMs) ms" } else { '--' }
        $itemHealthQuality.Header = ("Quality:  {0}/100 ({1}) | Jitter: {2} | Loss: {3:0.#}%" -f $q.Score, $q.Label, $jitStr, $q.LossPct)
    } else {
        $itemHealthQuality.Header = 'Quality:  Checking...'
    }
    if (-not $script:Config.HealthMonitorEnabled) {
        $itemHealthOverall.Header = 'Status: Disabled'
        $itemHealthGw.Header      = 'Gateway:  --'
        $itemHealthNet.Header     = 'Internet: --'
        $itemHealthDns.Header     = 'DNS:      --'
    } elseif ($script:healthData) {
        $h = $script:healthData
        $itemHealthOverall.Header = "Status: $($h.DetailStatus)"
        $itemHealthGw.Header      = "Gateway:  $($h.Gateway.Text) [$($h.Gateway.Target)]"
        $itemHealthNet.Header     = "Internet: $($h.Internet.Text) [$($h.Internet.Target)]"
        $itemHealthDns.Header     = "DNS:      $($h.Dns.Text) [$($h.Dns.Target)]"
    } else {
        $itemHealthOverall.Header = 'Status: Checking...'
        $itemHealthGw.Header      = 'Gateway:  Checking...'
        $itemHealthNet.Header     = 'Internet: Checking...'
        $itemHealthDns.Header     = 'DNS:      Checking...'
    }
    Update-HealthSubmenuChecks
}

$script:updateHealthMenuUIAction = { Update-HealthMenuUI }

$menuHealth.Add_SubmenuOpened({
    Start-HealthMonitorSample $false
    Update-HealthMenuUI
})

$menuHealth.Items.Add($itemHealthQuality) | Out-Null
$menuHealth.Items.Add($itemHealthOverall) | Out-Null
$menuHealth.Items.Add($itemHealthGw) | Out-Null
$menuHealth.Items.Add($itemHealthNet) | Out-Null
$menuHealth.Items.Add($itemHealthDns) | Out-Null
$menuHealth.Items.Add((New-Object System.Windows.Controls.Separator)) | Out-Null
$menuHealth.Items.Add($itemHealthEnable) | Out-Null
$menuHealth.Items.Add($itemHealthAlert) | Out-Null
$menuHealth.Items.Add($itemHealthCheckNow) | Out-Null
$menuHealth.Items.Add((New-Object System.Windows.Controls.Separator)) | Out-Null
$menuHealth.Items.Add($menuHealthNetTarget) | Out-Null
$menuHealth.Items.Add($menuHealthDnsHost) | Out-Null

$menu.Items.Add($menuHealth) | Out-Null

# ------------------------------------------------------------------------------
# Smart Alerts Configuration Window & Right-Click Submenu
# ------------------------------------------------------------------------------

# Smart Alerts Submenu
$menuSmartAlerts = New-Object System.Windows.Controls.MenuItem
$menuSmartAlerts.Header = 'Smart Alerts'

$itemConfigAlerts = New-Object System.Windows.Controls.MenuItem
$itemConfigAlerts.Header = 'Configure Smart Alerts...'
$itemConfigAlerts.Add_Click({ Show-SmartAlertsWindow })

$itemAlertPingToggle = New-Object System.Windows.Controls.MenuItem
$itemAlertPingToggle.IsCheckable = $true
$itemAlertPingToggle.Add_Click({
    $script:Config.AlertPingEnabled = $itemAlertPingToggle.IsChecked
    Save-Config
})

$itemAlertLossToggle = New-Object System.Windows.Controls.MenuItem
$itemAlertLossToggle.IsCheckable = $true
$itemAlertLossToggle.Add_Click({
    $script:Config.AlertLossEnabled = $itemAlertLossToggle.IsChecked
    Save-Config
})

$itemAlertSpeedToggle = New-Object System.Windows.Controls.MenuItem
$itemAlertSpeedToggle.IsCheckable = $true
$itemAlertSpeedToggle.Add_Click({
    $script:Config.AlertLowSpeedEnabled = $itemAlertSpeedToggle.IsChecked
    Save-Config
})

$itemAlertDiscToggle = New-Object System.Windows.Controls.MenuItem
$itemAlertDiscToggle.IsCheckable = $true
$itemAlertDiscToggle.Add_Click({
    $script:Config.AlertDisconnectEnabled = $itemAlertDiscToggle.IsChecked
    Save-Config
})

$itemAlertTest = New-Object System.Windows.Controls.MenuItem
$itemAlertTest.Header = 'Send Test Notification'
$itemAlertTest.Add_Click({
    $script:smartAlertState.LastFired.Remove('TestAlert')
    [void](Invoke-SmartAlertFire 'TestAlert' 'Smart Alert Test' 'Notifications are working! Enable rules in Smart Alerts.' 'Info')
})

function Update-SmartAlertsMenuUI {
    $itemAlertPingToggle.Header    = "High Ping (> $($script:Config.AlertPingThresholdMs) ms)"
    $itemAlertPingToggle.IsChecked = [bool]$script:Config.AlertPingEnabled

    $itemAlertLossToggle.Header    = ("Packet Loss (> {0:0.#}%)" -f $script:Config.AlertLossThresholdPct)
    $itemAlertLossToggle.IsChecked = [bool]$script:Config.AlertLossEnabled

    $itemAlertSpeedToggle.Header    = ("Low Download Speed (< {0:0.##} Mbps)" -f $script:Config.AlertLowSpeedThresholdMbps)
    $itemAlertSpeedToggle.IsChecked = [bool]$script:Config.AlertLowSpeedEnabled

    $itemAlertDiscToggle.Header    = "Internet Disconnected (>= $($script:Config.AlertDisconnectSeconds)s)"
    $itemAlertDiscToggle.IsChecked = [bool]$script:Config.AlertDisconnectEnabled
}
$script:updateSmartAlertsMenuAction = { Update-SmartAlertsMenuUI }
Update-SmartAlertsMenuUI

$menuSmartAlerts.Add_SubmenuOpened({ Update-SmartAlertsMenuUI })

$menuSmartAlerts.Items.Add($itemConfigAlerts) | Out-Null
$menuSmartAlerts.Items.Add((New-Object System.Windows.Controls.Separator)) | Out-Null
$menuSmartAlerts.Items.Add($itemAlertPingToggle) | Out-Null
$menuSmartAlerts.Items.Add($itemAlertLossToggle) | Out-Null
$menuSmartAlerts.Items.Add($itemAlertSpeedToggle) | Out-Null
$menuSmartAlerts.Items.Add($itemAlertDiscToggle) | Out-Null
$menuSmartAlerts.Items.Add((New-Object System.Windows.Controls.Separator)) | Out-Null
$menuSmartAlerts.Items.Add($itemAlertTest) | Out-Null

$menu.Items.Add($menuSmartAlerts) | Out-Null

# ------------------------------------------------------------------------------
# 9c. Floating Mini Dashboard (Compact Always-On Window for Hidden Taskbars)
# ------------------------------------------------------------------------------
function Show-MiniDashboardWindow {
    if ($script:miniDashWindow -and $script:miniDashWindow.IsLoaded) {
        try {
            $script:miniDashWindow.Visibility = [System.Windows.Visibility]::Visible
            return
        } catch {
            $script:miniDashWindow = $null
        }
    }

    $miniXaml = @"
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="NetSpeed Mini Dashboard"
        Width="254" Height="162"
        WindowStyle="None"
        AllowsTransparency="True"
        Background="Transparent"
        Topmost="True"
        ShowInTaskbar="False"
        ShowActivated="False"
        ResizeMode="NoResize"
        FontFamily="Segoe UI Variable Text, Segoe UI">
    <Border Name="MiniRoot" Background="#EC191919" BorderBrush="#33FFFFFF" BorderThickness="1" CornerRadius="10" Padding="11,9" Margin="4">
        <Border.Effect>
            <DropShadowEffect BlurRadius="12" ShadowDepth="3" Direction="270" Color="#000000" Opacity="0.65"/>
        </Border.Effect>
        <Grid>
            <Grid.RowDefinitions>
                <RowDefinition Height="Auto"/>
                <RowDefinition Height="Auto"/>
                <RowDefinition Height="Auto"/>
                <RowDefinition Height="*"/>
            </Grid.RowDefinitions>

            <!-- Header: Status + Quality Badge + Analytics / Close -->
            <Grid Grid.Row="0" Margin="0,0,0,7">
                <Grid.ColumnDefinitions>
                    <ColumnDefinition Width="*"/>
                    <ColumnDefinition Width="Auto"/>
                    <ColumnDefinition Width="Auto"/>
                    <ColumnDefinition Width="Auto"/>
                </Grid.ColumnDefinitions>
                <StackPanel Grid.Column="0" Orientation="Horizontal" VerticalAlignment="Center">
                    <Ellipse Name="MiniStatusDot" Width="7" Height="7" Fill="#38E1B0" Margin="0,1,5,0" VerticalAlignment="Center"/>
                    <TextBlock Name="MiniStatusText" Text="Checking..." FontSize="10.5" FontWeight="SemiBold" Foreground="#FFFFFF" TextTrimming="CharacterEllipsis" MaxWidth="92"/>
                </StackPanel>
                <Border Name="MiniQualBadge" Grid.Column="1" Background="#2638E1B0" BorderBrush="#8038E1B0" BorderThickness="1" CornerRadius="8" Padding="5,1" Margin="4,0,5,0" VerticalAlignment="Center">
                    <TextBlock Name="MiniQualText" Text="--" FontSize="9" FontWeight="SemiBold" Foreground="#38E1B0" Typography.NumeralAlignment="Tabular"/>
                </Border>
                <Button Name="BtnMiniAnalytics" Grid.Column="2" Content="Stats" ToolTip="Open Advanced Analytics" Background="#26FFFFFF" Foreground="#D0E0F0" BorderThickness="0" Padding="5,1" FontSize="9" Cursor="Hand" Margin="0,0,4,0"/>
                <Button Name="BtnMiniClose"     Grid.Column="3" Content="X"     ToolTip="Hide Mini Dashboard"     Background="Transparent" Foreground="#8FA3B8" BorderThickness="0" Padding="3,0" FontSize="10" FontWeight="Bold" Cursor="Hand"/>
            </Grid>

            <!-- Live Download / Upload Speeds -->
            <Grid Grid.Row="1" Margin="0,0,0,7">
                <Grid.ColumnDefinitions>
                    <ColumnDefinition Width="*"/>
                    <ColumnDefinition Width="1"/>
                    <ColumnDefinition Width="*"/>
                </Grid.ColumnDefinitions>
                <StackPanel Grid.Column="0" Margin="0,0,6,0">
                    <TextBlock Text="DOWNLOAD" FontSize="8.5" Foreground="#8FA3B8" FontWeight="SemiBold"/>
                    <TextBlock Typography.NumeralAlignment="Tabular" Margin="0,1,0,0">
                        <Run Name="MiniDownVal"  Text="0.0"   FontSize="15" FontWeight="SemiBold" Foreground="#38E1B0"/>
                        <Run Name="MiniDownUnit" Text=" KB/s" FontSize="9.5" Foreground="#B2C4D4"/>
                    </TextBlock>
                </StackPanel>
                <Rectangle Grid.Column="1" Fill="#24FFFFFF" Margin="0,2"/>
                <StackPanel Grid.Column="2" Margin="8,0,0,0">
                    <TextBlock Text="UPLOAD" FontSize="8.5" Foreground="#8FA3B8" FontWeight="SemiBold"/>
                    <TextBlock Typography.NumeralAlignment="Tabular" Margin="0,1,0,0">
                        <Run Name="MiniUpVal"  Text="0.0"   FontSize="15" FontWeight="SemiBold" Foreground="#FFA447"/>
                        <Run Name="MiniUpUnit" Text=" KB/s" FontSize="9.5" Foreground="#B2C4D4"/>
                    </TextBlock>
                </StackPanel>
            </Grid>

            <!-- Ping / Packet Loss / Jitter Strip -->
            <Grid Grid.Row="2" Margin="0,0,0,6">
                <Grid.ColumnDefinitions>
                    <ColumnDefinition Width="*"/>
                    <ColumnDefinition Width="*"/>
                    <ColumnDefinition Width="*"/>
                </Grid.ColumnDefinitions>
                <Border Grid.Column="0" Background="#14FFFFFF" CornerRadius="5" Padding="5,3" Margin="0,0,4,0">
                    <StackPanel>
                        <TextBlock Text="PING" FontSize="8" Foreground="#8FA3B8"/>
                        <TextBlock Name="MiniPingText" Text="-- ms" FontSize="10.5" FontWeight="SemiBold" Foreground="#FFFFFF" Typography.NumeralAlignment="Tabular"/>
                    </StackPanel>
                </Border>
                <Border Grid.Column="1" Background="#14FFFFFF" CornerRadius="5" Padding="5,3" Margin="0,0,4,0">
                    <StackPanel>
                        <TextBlock Text="LOSS" FontSize="8" Foreground="#8FA3B8"/>
                        <TextBlock Name="MiniLossText" Text="0%" FontSize="10.5" FontWeight="SemiBold" Foreground="#FFFFFF" Typography.NumeralAlignment="Tabular"/>
                    </StackPanel>
                </Border>
                <Border Grid.Column="2" Background="#14FFFFFF" CornerRadius="5" Padding="5,3">
                    <StackPanel>
                        <TextBlock Text="JITTER" FontSize="8" Foreground="#8FA3B8"/>
                        <TextBlock Name="MiniJitterText" Text="-- ms" FontSize="10.5" FontWeight="SemiBold" Foreground="#FFFFFF" Typography.NumeralAlignment="Tabular"/>
                    </StackPanel>
                </Border>
            </Grid>

            <!-- Compact 30s Sparkline -->
            <Grid Grid.Row="3" Height="28">
                <Border Background="#10FFFFFF" CornerRadius="4" BorderBrush="#18FFFFFF" BorderThickness="1"/>
                <Canvas Name="MiniGraphCanvas" Width="222" Height="28" ClipToBounds="True">
                    <Polyline Name="MiniGraphDown" Stroke="#38E1B0" StrokeThickness="1.5"/>
                    <Polyline Name="MiniGraphUp"   Stroke="#FFA447" StrokeThickness="1.5"/>
                </Canvas>
            </Grid>
        </Grid>
    </Border>
</Window>
"@

    $mReader = [System.Xml.XmlReader]::Create([System.IO.StringReader]::new($miniXaml))
    $mWin = [System.Windows.Markup.XamlReader]::Load($mReader)
    $script:miniDashWindow = $mWin

    # Restore saved position or place neatly in bottom-right corner
    if ($null -ne $script:Config.MiniDashLeft -and $null -ne $script:Config.MiniDashTop) {
        $mWin.Left = [double]$script:Config.MiniDashLeft
        $mWin.Top  = [double]$script:Config.MiniDashTop
    } else {
        $work = [System.Windows.SystemParameters]::WorkArea
        $mWin.Left = [Math]::Max(20, $work.Right - 270)
        $mWin.Top  = [Math]::Max(20, $work.Bottom - 178)
    }

    $script:miniCtx = @{
        Win        = $mWin
        StatusDot  = $mWin.FindName('MiniStatusDot')
        StatusText = $mWin.FindName('MiniStatusText')
        QualBadge  = $mWin.FindName('MiniQualBadge')
        QualText   = $mWin.FindName('MiniQualText')
        DownVal    = $mWin.FindName('MiniDownVal')
        DownUnit   = $mWin.FindName('MiniDownUnit')
        UpVal      = $mWin.FindName('MiniUpVal')
        UpUnit     = $mWin.FindName('MiniUpUnit')
        PingText   = $mWin.FindName('MiniPingText')
        LossText   = $mWin.FindName('MiniLossText')
        JitterText = $mWin.FindName('MiniJitterText')
        GraphDown  = $mWin.FindName('MiniGraphDown')
        GraphUp    = $mWin.FindName('MiniGraphUp')
    }

    $mWin.FindName('MiniRoot').Add_MouseLeftButtonDown({
        try {
            if ($script:miniCtx -and $script:miniCtx.Win) {
                $script:miniCtx.Win.DragMove()
                $script:Config.MiniDashLeft = $script:miniCtx.Win.Left
                $script:Config.MiniDashTop  = $script:miniCtx.Win.Top
                Save-Config
            }
        } catch { }
    })

    $mWin.Add_SourceInitialized({
        try {
            if ($script:miniCtx -and $script:miniCtx.Win) {
                $mh = (New-Object System.Windows.Interop.WindowInteropHelper($script:miniCtx.Win)).Handle
                $ex = [Win32]::GetWindowLong($mh, [Win32]::GWL_EXSTYLE).ToInt64()
                [Win32]::SetWindowLong($mh, [Win32]::GWL_EXSTYLE, [IntPtr]($ex -bor [Win32]::WS_EX_TOOLWINDOW -bor [Win32]::WS_EX_NOACTIVATE)) | Out-Null
            }
        } catch { }
    })

    $mWin.FindName('BtnMiniAnalytics').Add_Click({ Show-AdvancedAnalyticsWindow })
    $mWin.FindName('BtnMiniClose').Add_Click({ Set-MiniDashboardVisible $false $true })
    $mWin.Add_Closed({
        $script:miniDashWindow    = $null
        $script:miniDashUpdateAct = $null
        $script:miniCtx           = $null
    })

    $script:miniDashUpdateAct = {
        param($fmtD, $fmtU, $qObj)
        $ctx = $script:miniCtx
        if (-not $ctx -or -not $ctx.Win -or -not $ctx.Win.IsLoaded) { return }
        $ctx.DownVal.Text  = $fmtD.Val
        $ctx.DownUnit.Text = $fmtD.Unit
        $ctx.UpVal.Text    = $fmtU.Val
        $ctx.UpUnit.Text   = $fmtU.Unit

        # Status header
        if ($script:Config.HealthMonitorEnabled -and $script:healthData) {
            $ctx.StatusText.Text = $script:healthData.ShortStatus
            if ($script:healthData.OverallState -eq 'Healthy') {
                $ctx.StatusDot.Fill = $brushConverter.ConvertFromString('#38E1B0')
            } elseif ($script:healthData.OverallState -eq 'Warn') {
                $ctx.StatusDot.Fill = $brushConverter.ConvertFromString('#FFA447')
            } else {
                $ctx.StatusDot.Fill = $brushConverter.ConvertFromString('#FF4D4D')
            }
        } elseif ($qObj -and $qObj.Score -gt 0) {
            $ctx.StatusText.Text = 'Connected'
            $ctx.StatusDot.Fill  = $brushConverter.ConvertFromString('#38E1B0')
        } else {
            $ctx.StatusText.Text = 'Disconnected'
            $ctx.StatusDot.Fill  = $brushConverter.ConvertFromString('#FF4D4D')
        }

        if ($qObj) {
            $ctx.QualText.Text   = "$($qObj.Score)"
            $ctx.PingText.Text   = if ($qObj.LatencyMs -ge 0) { "$($qObj.LatencyMs) ms" } else { '-- ms' }
            $ctx.LossText.Text   = ('{0:0.#}%' -f $qObj.LossPct)
            $ctx.JitterText.Text = if ($qObj.JitterMs -ge 0) { "$($qObj.JitterMs) ms" } else { '-- ms' }

            $ctx.LossText.Foreground = if ($qObj.LossPct -ge 5.0) { $brushConverter.ConvertFromString('#FF6B7A') } elseif ($qObj.LossPct -gt 0) { $brushConverter.ConvertFromString('#FFA447') } else { $brushConverter.ConvertFromString('#38E1B0') }
            switch ($qObj.Tier) {
                'Excellent' {
                    $ctx.QualBadge.Background  = $brushConverter.ConvertFromString('#2638E1B0')
                    $ctx.QualBadge.BorderBrush = $brushConverter.ConvertFromString('#8038E1B0')
                    $ctx.QualText.Foreground   = $brushConverter.ConvertFromString('#38E1B0')
                }
                'Good' {
                    $ctx.QualBadge.Background  = $brushConverter.ConvertFromString('#2660CDFF')
                    $ctx.QualBadge.BorderBrush = $brushConverter.ConvertFromString('#8060CDFF')
                    $ctx.QualText.Foreground   = $brushConverter.ConvertFromString('#60CDFF')
                }
                'Fair' {
                    $ctx.QualBadge.Background  = $brushConverter.ConvertFromString('#26FFA447')
                    $ctx.QualBadge.BorderBrush = $brushConverter.ConvertFromString('#80FFA447')
                    $ctx.QualText.Foreground   = $brushConverter.ConvertFromString('#FFA447')
                }
                default {
                    $ctx.QualBadge.Background  = $brushConverter.ConvertFromString('#26FF4D4D')
                    $ctx.QualBadge.BorderBrush = $brushConverter.ConvertFromString('#80FF4D4D')
                    $ctx.QualText.Foreground   = $brushConverter.ConvertFromString('#FF6B7A')
                }
            }
        }

        # Update mini sparkline from $script:historyDown / $script:historyUp
        $n = $script:historyDown.Count
        if ($n -ge 2) {
            $maxV = 10240.0
            foreach ($v in $script:historyDown) { if ($v -gt $maxV) { $maxV = $v } }
            foreach ($v in $script:historyUp)   { if ($v -gt $maxV) { $maxV = $v } }
            $pD = New-Object System.Windows.Media.PointCollection
            $pU = New-Object System.Windows.Media.PointCollection
            for ($i = 0; $i -lt $n; $i++) {
                $x = ($i / [Math]::Max(1, $n - 1)) * 222.0
                $yD = 28.0 - (($script:historyDown[$i] / $maxV) * 24.0) - 2.0
                $yU = 28.0 - (($script:historyUp[$i]   / $maxV) * 24.0) - 2.0
                $pD.Add((New-Object System.Windows.Point($x, [Math]::Max(2.0, $yD))))
                $pU.Add((New-Object System.Windows.Point($x, [Math]::Max(2.0, $yU))))
            }
            $ctx.GraphDown.Points = $pD
            $ctx.GraphUp.Points   = $pU
        }
    }

    $mWin.Show()
}

function Set-MiniDashboardVisible([bool]$visible, [bool]$save = $true) {
    $script:Config.ShowMiniDashboard = $visible
    if ($visible) {
        Show-MiniDashboardWindow
    } elseif ($script:miniDashWindow -and $script:miniDashWindow.IsLoaded) {
        try { $script:miniDashWindow.Close() } catch { }
    }
    if ($menuMiniDash) { $menuMiniDash.IsChecked = $visible }
    if ($save) { Save-Config }
}

# ------------------------------------------------------------------------------

# Right-Click Menu Entries for Floating Mini Dashboard & Advanced Analytics
$menuMiniDash = New-Object System.Windows.Controls.MenuItem
$menuMiniDash.Header      = 'Floating Mini Dashboard'
$menuMiniDash.IsCheckable = $true
$menuMiniDash.IsChecked   = [bool]$script:Config.ShowMiniDashboard
$menuMiniDash.Add_Click({ Set-MiniDashboardVisible $menuMiniDash.IsChecked $true })
$menu.Items.Add($menuMiniDash) | Out-Null

$menuAnalytics = New-Object System.Windows.Controls.MenuItem
$menuAnalytics.Header = 'Advanced Analytics...'
$menuAnalytics.Add_Click({ Show-AdvancedAnalyticsWindow 'Bandwidth' })
$menu.Items.Add($menuAnalytics) | Out-Null

# ------------------------------------------------------------------------------
# 9e. On-Demand Async Network Diagnostics Suite, Flush DNS, Public IP & About
# ------------------------------------------------------------------------------
$script:diagWindow     = $null
$script:diagPs         = $null
$script:diagAsync      = $null
$script:diagPollTimer  = $null
$script:diagCancelFlag = $false
$script:publicIpPs     = $null
$script:publicIpAsync  = $null
$script:cachedPublicIp = $null

function Stop-RunningDiagnostics {
    $script:diagCancelFlag = $true
    if ($script:diagPollTimer) {
        try { $script:diagPollTimer.Stop() } catch { }
        $script:diagPollTimer = $null
    }
    if ($script:diagPs) {
        try { $script:diagPs.Stop() } catch { }
        try { $script:diagPs.Dispose() } catch { }
        $script:diagPs    = $null
        $script:diagAsync = $null
    }
}

function Invoke-FlushDnsCache {
    try {
        if ($script:flushDnsCtx -and $script:flushDnsCtx.Ps) { return }
        $ps = [powershell]::Create()
        [void]$ps.AddScript({
            $p = New-Object System.Diagnostics.Process
            $p.StartInfo.FileName               = 'ipconfig.exe'
            $p.StartInfo.Arguments              = '/flushdns'
            $p.StartInfo.UseShellExecute        = $false
            $p.StartInfo.CreateNoWindow         = $true
            $p.StartInfo.RedirectStandardOutput = $true
            $p.StartInfo.RedirectStandardError  = $true
            [void]$p.Start()
            $out = $p.StandardOutput.ReadToEnd()
            $p.WaitForExit(5000) | Out-Null
            return @{ Code = $p.ExitCode; Output = $out.Trim() }
        })
        $t = New-Object System.Windows.Threading.DispatcherTimer
        $t.Interval = [TimeSpan]::FromMilliseconds(150)
        $script:flushDnsCtx = @{ Ps = $ps; Ar = $ps.BeginInvoke(); Timer = $t }
        $t.Add_Tick({
            $ctx = $script:flushDnsCtx
            if (-not $ctx) { return }
            if ($ctx.Ar -and $ctx.Ar.IsCompleted) {
                $ctx.Timer.Stop()
                try {
                    $r = ($ctx.Ps.EndInvoke($ctx.Ar))[0]
                    if ($r -and $r.Code -eq 0) {
                        Show-CapNotification 'NetSpeedTaskbar - DNS Flushed' 'Windows DNS Resolver Cache was successfully flushed.' 'Info'
                        Add-NetworkEvent 'Info' 'Tools' 'Flushed Windows DNS Resolver Cache.'
                    } else {
                        Show-CapNotification 'NetSpeedTaskbar - Flush DNS' 'Could not flush DNS cache.' 'Warning'
                    }
                } catch { }
                finally {
                    try { $ctx.Ps.Dispose() } catch { }
                    $script:flushDnsCtx = $null
                }
            }
        })
        $t.Start()
    } catch { }
}

function Start-PublicIpLookup([System.Windows.Controls.MenuItem]$targetMenuItem) {
    if ($script:publicIpPs) { return }
    if ($targetMenuItem) { $targetMenuItem.Header = 'Public IP: Fetching...' }
    try {
        $ps = [powershell]::Create()
        [void]$ps.AddScript({
            [System.Net.ServicePointManager]::SecurityProtocol = [System.Net.SecurityProtocolType]::Tls12
            $urls = @('https://api.ipify.org', 'https://icanhazip.com')
            foreach ($u in $urls) {
                try {
                    $wc = New-Object System.Net.WebClient
                    $wc.Headers.Add('User-Agent', 'NetSpeedTaskbar/2.0')
                    $ip = $wc.DownloadString($u).Trim()
                    $wc.Dispose()
                    if ($ip -match '^[0-9a-fA-F:\.]+$') { return $ip }
                } catch { }
            }
            return ''
        })
        $script:publicIpPs    = $ps
        $script:publicIpAsync = $ps.BeginInvoke()

        $pt = New-Object System.Windows.Threading.DispatcherTimer
        $pt.Interval = [TimeSpan]::FromMilliseconds(150)
        $script:pubIpCtx = @{ Timer = $pt; TargetItem = $targetMenuItem }
        $pt.Add_Tick({
            $ctx = $script:pubIpCtx
            if ($script:publicIpAsync -and $script:publicIpAsync.IsCompleted) {
                if ($ctx -and $ctx.Timer) { $ctx.Timer.Stop() }
                try {
                    $res = ($script:publicIpPs.EndInvoke($script:publicIpAsync))[0]
                    if (-not [string]::IsNullOrWhiteSpace($res)) {
                        $script:cachedPublicIp = $res
                        if ($ctx -and $ctx.TargetItem) { $ctx.TargetItem.Header = "Public IP: $res (Click to Copy)" }
                    } else {
                        if ($ctx -and $ctx.TargetItem) { $ctx.TargetItem.Header = 'Public IP: Lookup Failed (Retry)' }
                    }
                } catch {
                    if ($ctx -and $ctx.TargetItem) { $ctx.TargetItem.Header = 'Public IP: Lookup Failed (Retry)' }
                } finally {
                    if ($script:publicIpPs) { $script:publicIpPs.Dispose() }
                    $script:publicIpPs    = $null
                    $script:publicIpAsync = $null
                    $script:pubIpCtx      = $null
                }
            }
        })
        $pt.Start()
    } catch {
        if ($targetMenuItem) { $targetMenuItem.Header = 'Public IP: Lookup Failed' }
    }
}


# Top Consumers Submenu (Which app is using bandwidth)
$menuTopConsumers = New-Object System.Windows.Controls.MenuItem
$menuTopConsumers.Header = 'Top Consumers (last 10s)'

$itemTop1 = New-Object System.Windows.Controls.MenuItem
$itemTop1.Header = '1. Scanning active apps...'
$itemTop1.IsEnabled = $false

$itemTop2 = New-Object System.Windows.Controls.MenuItem
$itemTop2.Header = '2. --'
$itemTop2.IsEnabled = $false

$itemTop3 = New-Object System.Windows.Controls.MenuItem
$itemTop3.Header = '3. --'
$itemTop3.IsEnabled = $false

function Update-TopConsumersMenuUI {
    if ($script:topConsumersData -and $script:topConsumersData.Count -gt 0) {
        # 1st Top Consumer
        $itemTop1.Header = "1. $($script:topConsumersData[0].Display)"
        $itemTop1.IsEnabled = $true
        $itemTop1.Tag = $script:topConsumersData[0].Name
        $itemTop1.ToolTip = "Open Resource Monitor for $($script:topConsumersData[0].Name)"

        # 2nd Top Consumer
        if ($script:topConsumersData.Count -gt 1) {
            $itemTop2.Header = "2. $($script:topConsumersData[1].Display)"
            $itemTop2.IsEnabled = $true
            $itemTop2.Tag = $script:topConsumersData[1].Name
            $itemTop2.ToolTip = "Open Resource Monitor for $($script:topConsumersData[1].Name)"
            $itemTop2.Visibility = [System.Windows.Visibility]::Visible
        } else {
            $itemTop2.Header = "2. (No other active consumers)"
            $itemTop2.IsEnabled = $false
            $itemTop2.Visibility = [System.Windows.Visibility]::Visible
        }

        # 3rd Top Consumer
        if ($script:topConsumersData.Count -gt 2) {
            $itemTop3.Header = "3. $($script:topConsumersData[2].Display)"
            $itemTop3.IsEnabled = $true
            $itemTop3.Tag = $script:topConsumersData[2].Name
            $itemTop3.ToolTip = "Open Resource Monitor for $($script:topConsumersData[2].Name)"
            $itemTop3.Visibility = [System.Windows.Visibility]::Visible
        } else {
            $itemTop3.Visibility = [System.Windows.Visibility]::Collapsed
        }
    } else {
        $itemTop1.Header = if ($script:topConsumerPs) { 'Scanning active apps...' } else { 'Idle (No active data transfer)' }
        $itemTop1.IsEnabled = $false
        $itemTop2.Visibility = [System.Windows.Visibility]::Collapsed
        $itemTop3.Visibility = [System.Windows.Visibility]::Collapsed
    }
}

$script:updateTopConsumersUIAction = { Update-TopConsumersMenuUI }

# Click on any consumer item launches Resource Monitor
$consumerClickHandler = [System.Windows.RoutedEventHandler]{
    param($s, $e)
    try { Start-Process resmon.exe } catch { }
}
$itemTop1.Add_Click($consumerClickHandler)
$itemTop2.Add_Click($consumerClickHandler)
$itemTop3.Add_Click($consumerClickHandler)

# Refresh Now item
$itemTopRefresh = New-Object System.Windows.Controls.MenuItem
$itemTopRefresh.Header = 'Refresh Now'
$itemTopRefresh.Tag    = 'NoDismiss'
$itemTopRefresh.Add_Click({
    Start-TopConsumerSample $true
    $itemTop1.Header = 'Scanning active apps...'
    $itemTop1.IsEnabled = $false
})

# Open Resource Monitor
$itemOpenResmon = New-Object System.Windows.Controls.MenuItem
$itemOpenResmon.Header = 'Open Resource Monitor (Network)...'
$itemOpenResmon.Add_Click({
    try { Start-Process resmon.exe } catch { }
})

$menuTopConsumers.Add_SubmenuOpened({
    Start-TopConsumerSample $false
    Update-TopConsumersMenuUI
})

$menuTopConsumers.Items.Add($itemTop1) | Out-Null
$menuTopConsumers.Items.Add($itemTop2) | Out-Null
$menuTopConsumers.Items.Add($itemTop3) | Out-Null
$menuTopConsumers.Items.Add((New-Object System.Windows.Controls.Separator)) | Out-Null
$menuTopConsumers.Items.Add($itemTopRefresh) | Out-Null
$menuTopConsumers.Items.Add($itemOpenResmon) | Out-Null

$menu.Items.Add($menuTopConsumers) | Out-Null

# ------------------------------------------------------------------------------
# 9b. Per-App Usage History Viewer Window & Right-Click Submenu
# ------------------------------------------------------------------------------

# Per-App Usage History Right-Click Submenu
$menuAppHistory = New-Object System.Windows.Controls.MenuItem
$menuAppHistory.Header = 'Per-App Usage History'

$itemOpenAppHist = New-Object System.Windows.Controls.MenuItem
$itemOpenAppHist.Header = 'Open Usage History Viewer...'
$itemOpenAppHist.Add_Click({ Show-AppUsageHistoryWindow 'Monthly' })

$menuAppMonthTop = New-Object System.Windows.Controls.MenuItem
$menuAppMonthTop.Header = 'Top Apps This Month'

$menuAppTodayTop = New-Object System.Windows.Controls.MenuItem
$menuAppTodayTop.Header = 'Top Apps Today'

$itemExportAppMonth = New-Object System.Windows.Controls.MenuItem
$itemExportAppMonth.Header = 'Export Monthly Usage (CSV)...'
$itemExportAppMonth.Add_Click({ Export-AppUsageCsv 'Monthly' })

$itemExportAppToday = New-Object System.Windows.Controls.MenuItem
$itemExportAppToday.Header = 'Export Today''s Usage (CSV)...'
$itemExportAppToday.Add_Click({ Export-AppUsageCsv 'Daily' })

$itemResetAppToday = New-Object System.Windows.Controls.MenuItem
$itemResetAppToday.Header = 'Reset Today''s App Usage'
$itemResetAppToday.Add_Click({
    $script:AppUsage.Daily = @{}
    Save-AppUsage
    if ($script:appHistoryRefreshAction) { & $script:appHistoryRefreshAction }
})

$itemResetAppMonth = New-Object System.Windows.Controls.MenuItem
$itemResetAppMonth.Header = 'Reset This Month''s App Usage'
$itemResetAppMonth.Add_Click({
    $script:AppUsage.Monthly = @{}
    Save-AppUsage
    if ($script:appHistoryRefreshAction) { & $script:appHistoryRefreshAction }
})

function Populate-AppTopSubmenu([System.Windows.Controls.MenuItem]$parentItem, [hashtable]$map, [string]$periodTab) {
    $parentItem.Items.Clear()
    $arrowDown = [char]0x2193
    $arrowUp   = [char]0x2191
    $top5 = @(Get-AppUsageSortedList $map 'Total' | Select-Object -First 5)
    if ($top5.Count -eq 0) {
        $empty = New-Object System.Windows.Controls.MenuItem
        $empty.Header = '(No usage recorded yet)'
        $empty.IsEnabled = $false
        $parentItem.Items.Add($empty) | Out-Null
        return
    }
    $idx = 0
    foreach ($r in $top5) {
        $idx++
        $mi = New-Object System.Windows.Controls.MenuItem
        $mi.Header = ('{0}. {1} - {2} ({3}{4} / {5}{6})' -f $idx, $r.Name, (Format-DataSize $r.Total), $arrowDown, (Format-DataSize $r.Rx), $arrowUp, (Format-DataSize $r.Tx))
        $mi.Tag    = $periodTab
        $mi.Add_Click({
            param($s, $e)
            Show-AppUsageHistoryWindow ([string]$s.Tag)
        })
        $parentItem.Items.Add($mi) | Out-Null
    }
}

$menuAppHistory.Add_SubmenuOpened({
    Ensure-AppUsageRollover
    Populate-AppTopSubmenu $menuAppMonthTop $script:AppUsage.Monthly 'Monthly'
    Populate-AppTopSubmenu $menuAppTodayTop $script:AppUsage.Daily   'Daily'
})

$menuAppHistory.Items.Add($itemOpenAppHist) | Out-Null
$menuAppHistory.Items.Add((New-Object System.Windows.Controls.Separator)) | Out-Null
$menuAppHistory.Items.Add($menuAppMonthTop) | Out-Null
$menuAppHistory.Items.Add($menuAppTodayTop) | Out-Null
$menuAppHistory.Items.Add((New-Object System.Windows.Controls.Separator)) | Out-Null
$menuAppHistory.Items.Add($itemExportAppMonth) | Out-Null
$menuAppHistory.Items.Add($itemExportAppToday) | Out-Null
$menuAppHistory.Items.Add((New-Object System.Windows.Controls.Separator)) | Out-Null
$menuAppHistory.Items.Add($itemResetAppToday) | Out-Null
$menuAppHistory.Items.Add($itemResetAppMonth) | Out-Null

$menu.Items.Add($menuAppHistory) | Out-Null

# ------------------------------------------------------------------------------
# Data Cap Alarm & Monthly Cap Dialog
# ------------------------------------------------------------------------------
function Prompt-SetDataCap {
    try {
        $defaultPrompt = if ($script:Config.DataCapValue -gt 0) {
            "{0} {1}" -f $script:Config.DataCapValue, $script:Config.DataCapUnit
        } elseif ($script:Config.DataCapGB -gt 0) {
            "{0} GB" -f $script:Config.DataCapGB
        } else {
            "200 GB"
        }
        $inputVal = [Microsoft.VisualBasic.Interaction]::InputBox(
            "Enter Data Cap limit with unit (MB or GB):`n`nExamples:`n  - 500 MB  (or 500MB)`n  - 200 GB  (or 200GB)`n  - 1.5 GB`n  - 0 (to disable alarm)",
            "NetSpeedTaskbar - Set Data Cap (MB or GB)",
            $defaultPrompt
        )
        if (-not [string]::IsNullOrWhiteSpace($inputVal)) {
            $trimmed = $inputVal.Trim()
            if ($trimmed -match '^(?i)^\s*([0-9]+(?:\.[0-9]+)?)\s*(mb|gb)?\s*$') {
                $num = [double]$Matches[1]
                $unit = if ($Matches[2]) { $Matches[2].ToUpper() } else { 'GB' }
                if ($num -le 0) {
                    Set-DataCapSetting 0 'GB'
                } else {
                    Set-DataCapSetting $num $unit
                }
            } else {
                [System.Windows.MessageBox]::Show(
                    "Invalid input format.`nPlease enter a number followed by MB or GB (e.g. 500 MB, 200 GB, or 0 to disable).",
                    "NetSpeedTaskbar",
                    [System.Windows.MessageBoxButton]::OK,
                    [System.Windows.MessageBoxImage]::Warning
                ) | Out-Null
            }
        }
    } catch { }
}

function Prompt-SetMonthlyCap { Prompt-SetDataCap }

# Direct Right-Click Action: Set Data Cap (MB / GB)...
$menuSetCapDirect = New-Object System.Windows.Controls.MenuItem
$menuSetCapDirect.Header = 'Set Data Cap (MB / GB)...'
$menuSetCapDirect.Add_Click({ Prompt-SetDataCap })
$menu.Items.Add($menuSetCapDirect) | Out-Null

# Data Cap Alarm Submenu
$menuDataUsage = New-Object System.Windows.Controls.MenuItem
$menuDataUsage.Header = 'Data Cap Alarm'

# Quick trigger inside submenu
$itemSetCapSub = New-Object System.Windows.Controls.MenuItem
$itemSetCapSub.Header = 'Set Custom Cap (MB / GB)...'
$itemSetCapSub.Add_Click({ Prompt-SetDataCap })

# Gigabytes (GB) Presets Submenu
$menuCapPresetsGB = New-Object System.Windows.Controls.MenuItem
$menuCapPresetsGB.Header = 'Gigabytes (GB) Presets'

$gbOptions = @(
    @{ Val = 0;    Name = 'Disabled (Unlimited)' },
    @{ Val = 10;   Name = '10 GB' },
    @{ Val = 25;   Name = '25 GB' },
    @{ Val = 50;   Name = '50 GB' },
    @{ Val = 100;  Name = '100 GB' },
    @{ Val = 200;  Name = '200 GB (Recommended)' },
    @{ Val = 500;  Name = '500 GB' },
    @{ Val = 1000; Name = '1 TB (1000 GB)' }
)

foreach ($opt in $gbOptions) {
    $itemGb = New-Object System.Windows.Controls.MenuItem
    $itemGb.Header = $opt.Name
    $itemGb.Tag    = @{ Val = [double]$opt.Val; Unit = 'GB' }
    $itemGb.Add_Click({
        param($s, $e)
        Set-DataCapSetting $s.Tag.Val $s.Tag.Unit
    })
    $menuCapPresetsGB.Items.Add($itemGb) | Out-Null
}

# Megabytes (MB) Presets Submenu
$menuCapPresetsMB = New-Object System.Windows.Controls.MenuItem
$menuCapPresetsMB.Header = 'Megabytes (MB) Presets'

$mbOptions = @(
    @{ Val = 250;  Name = '250 MB' },
    @{ Val = 500;  Name = '500 MB' },
    @{ Val = 1000; Name = '1000 MB (~1 GB)' },
    @{ Val = 2000; Name = '2000 MB (~2 GB)' },
    @{ Val = 5000; Name = '5000 MB (~5 GB)' }
)

foreach ($opt in $mbOptions) {
    $itemMb = New-Object System.Windows.Controls.MenuItem
    $itemMb.Header = $opt.Name
    $itemMb.Tag    = @{ Val = [double]$opt.Val; Unit = 'MB' }
    $itemMb.Add_Click({
        param($s, $e)
        Set-DataCapSetting $s.Tag.Val $s.Tag.Unit
    })
    $menuCapPresetsMB.Items.Add($itemMb) | Out-Null
}

# Cap Period Submenu (Monthly vs Daily)
$menuCapPeriod = New-Object System.Windows.Controls.MenuItem
$menuCapPeriod.Header = 'Cap Period'

$itemPeriodMonthly = New-Object System.Windows.Controls.MenuItem
$itemPeriodMonthly.Header = 'Monthly Cap'
$itemPeriodMonthly.Tag    = 'Monthly'
$itemPeriodMonthly.Add_Click({
    $script:Config.DataCapPeriod = 'Monthly'
    $script:alertWarnTriggered     = $false
    $script:alertExceededTriggered = $false
    Save-Config
    Check-DataCapAlert
})

$itemPeriodDaily = New-Object System.Windows.Controls.MenuItem
$itemPeriodDaily.Header = 'Daily Cap'
$itemPeriodDaily.Tag    = 'Daily'
$itemPeriodDaily.Add_Click({
    $script:Config.DataCapPeriod = 'Daily'
    $script:alertWarnTriggered     = $false
    $script:alertExceededTriggered = $false
    Save-Config
    Check-DataCapAlert
})

$menuCapPeriod.Items.Add($itemPeriodMonthly) | Out-Null
$menuCapPeriod.Items.Add($itemPeriodDaily) | Out-Null

# Live usage display items
$itemUsageMonth = New-Object System.Windows.Controls.MenuItem
$itemUsageMonth.Header = 'This Month: 0 B'
$itemUsageMonth.IsEnabled = $false

$itemUsageToday = New-Object System.Windows.Controls.MenuItem
$itemUsageToday.Header = 'Today: 0 B'
$itemUsageToday.IsEnabled = $false

$itemUsageSession = New-Object System.Windows.Controls.MenuItem
$itemUsageSession.Header = 'Session: 0 B'
$itemUsageSession.IsEnabled = $false

# Reset options
$itemResetMonth = New-Object System.Windows.Controls.MenuItem
$itemResetMonth.Header = 'Reset This Month''s Usage'
$itemResetMonth.Add_Click({
    $script:Config.MonthlyRxBytes = 0L
    $script:Config.MonthlyTxBytes = 0L
    $script:alertWarnTriggered     = $false
    $script:alertExceededTriggered = $false
    Save-Config
})

$itemResetToday = New-Object System.Windows.Controls.MenuItem
$itemResetToday.Header = 'Reset Today''s Usage'
$itemResetToday.Add_Click({
    $script:Config.DailyRxBytes = 0L
    $script:Config.DailyTxBytes = 0L
    $script:alertWarnTriggered  = $false
    Save-Config
})

$itemResetSession = New-Object System.Windows.Controls.MenuItem
$itemResetSession.Header = 'Reset Session Counters'
$itemResetSession.Add_Click({
    $script:sessionRxBytes = 0L
    $script:sessionTxBytes = 0L
    $script:historyDown.Clear()
    $script:historyUp.Clear()
})

# Dynamic update when submenu opens
$menuDataUsage.Add_SubmenuOpened({
    $arrowDown = [char]0x2193
    $arrowUp   = [char]0x2191
    $tMonth = $script:Config.MonthlyRxBytes + $script:Config.MonthlyTxBytes
    $capBytes = Get-DataCapBytes
    $capDisplay = Get-DataCapDisplay
    $capStr = if ($capBytes -gt 0) {
        $pct = ($tMonth / $capBytes) * 100
        " / {0} ({1:N1}%)" -f $capDisplay, $pct
    } else {
        " (Cap: Disabled)"
    }

    $itemUsageMonth.Header   = ('This Month: {0}{1}  ({2} {3} / {4} {5})' -f (Format-DataSize $tMonth), $capStr, $arrowDown, (Format-DataSize $script:Config.MonthlyRxBytes), $arrowUp, (Format-DataSize $script:Config.MonthlyTxBytes))
    $tToday = $script:Config.DailyRxBytes + $script:Config.DailyTxBytes
    $itemUsageToday.Header   = ('Today:      {0}  ({1} {2} / {3} {4})' -f (Format-DataSize $tToday), $arrowDown, (Format-DataSize $script:Config.DailyRxBytes), $arrowUp, (Format-DataSize $script:Config.DailyTxBytes))
    $tSess  = $script:sessionRxBytes + $script:sessionTxBytes
    $itemUsageSession.Header = ('Session:    {0}  ({1} {2} / {3} {4})' -f (Format-DataSize $tSess), $arrowDown, (Format-DataSize $script:sessionRxBytes), $arrowUp, (Format-DataSize $script:sessionTxBytes))

    # Refresh checks for GB presets
    $curVal  = if ($script:Config.DataCapValue -gt 0) { [double]$script:Config.DataCapValue } else { [double]$script:Config.DataCapGB }
    $curUnit = if ($script:Config.DataCapUnit) { $script:Config.DataCapUnit } else { 'GB' }
    foreach ($sub in $menuCapPresetsGB.Items) {
        if ($sub -is [System.Windows.Controls.MenuItem] -and $sub.Tag) {
            $tagVal = [double]$sub.Tag.Val
            if ($tagVal -eq 0) {
                $sub.IsChecked = ($curVal -le 0)
            } else {
                $sub.IsChecked = ($curUnit -eq 'GB' -and $curVal -eq $tagVal)
            }
        }
    }
    # Refresh checks for MB presets
    foreach ($sub in $menuCapPresetsMB.Items) {
        if ($sub -is [System.Windows.Controls.MenuItem] -and $sub.Tag) {
            $tagVal = [double]$sub.Tag.Val
            $sub.IsChecked = ($curUnit -eq 'MB' -and $curVal -eq $tagVal)
        }
    }
    # Refresh checks for Period
    foreach ($sub in $menuCapPeriod.Items) {
        if ($sub -is [System.Windows.Controls.MenuItem] -and $sub.Tag) {
            $sub.IsChecked = ($sub.Tag -eq $script:Config.DataCapPeriod)
        }
    }
})

$menuDataUsage.Items.Add($itemSetCapSub) | Out-Null
$menuDataUsage.Items.Add((New-Object System.Windows.Controls.Separator)) | Out-Null
$menuDataUsage.Items.Add($menuCapPresetsGB) | Out-Null
$menuDataUsage.Items.Add($menuCapPresetsMB) | Out-Null
$menuDataUsage.Items.Add($menuCapPeriod) | Out-Null
$menuDataUsage.Items.Add((New-Object System.Windows.Controls.Separator)) | Out-Null
$menuDataUsage.Items.Add($itemUsageMonth) | Out-Null
$menuDataUsage.Items.Add($itemUsageToday) | Out-Null
$menuDataUsage.Items.Add($itemUsageSession) | Out-Null
$menuDataUsage.Items.Add((New-Object System.Windows.Controls.Separator)) | Out-Null
$menuDataUsage.Items.Add($itemResetMonth) | Out-Null
$menuDataUsage.Items.Add($itemResetToday) | Out-Null
$menuDataUsage.Items.Add($itemResetSession) | Out-Null

$menu.Items.Add($menuDataUsage) | Out-Null

# Color Scheme Submenu
$menuThemes = New-Object System.Windows.Controls.MenuItem
$menuThemes.Header = 'Color Scheme'

$themeItems = @(
    @{ Id = 'Auto';        Name = 'Auto (Matches Windows Taskbar)' },
    @{ Id = 'Fluent';      Name = 'Windows 11 Fluent (Dark - Mint & Amber)' },
    @{ Id = 'FluentLight'; Name = 'Windows 11 Light (Dark Text & Emerald)' },
    @{ Id = 'BluePurple';  Name = 'Ocean (Fluent Blue & Purple)' },
    @{ Id = 'White';       Name = 'Clean Monochrome (White & Silver)' },
    @{ Id = 'Cyber';       Name = 'Cyber Neon (Mint & Pink)' }
)
foreach ($ti in $themeItems) {
    $item = New-Object System.Windows.Controls.MenuItem
    $item.Header = $ti.Name
    $item.Tag    = $ti.Id
    $item.IsChecked = ($script:Config.Theme -eq $ti.Id)
    $item.Add_Click({
        param($s, $e)
        Set-ThemeColors $s.Tag
        Save-Config
        foreach ($sub in $menuThemes.Items) { $sub.IsChecked = ($sub.Tag -eq $s.Tag) }
    })
    $menuThemes.Items.Add($item) | Out-Null
}
$menu.Items.Add($menuThemes) | Out-Null

# Layout Submenu
$menuLayout = New-Object System.Windows.Controls.MenuItem
$menuLayout.Header = 'Layout'

$layoutStackedItem = New-Object System.Windows.Controls.MenuItem
$layoutStackedItem.Header = '2 Rows (Stacked)'
$layoutStackedItem.IsChecked = ($script:Config.Layout -ne 'Inline')

$layoutInlineItem = New-Object System.Windows.Controls.MenuItem
$layoutInlineItem.Header = '1 Row (Inline)'
$layoutInlineItem.IsChecked = ($script:Config.Layout -eq 'Inline')

$layoutStackedItem.Add_Click({
    Set-LayoutMode 'Stacked'
    $layoutStackedItem.IsChecked = $true
    $layoutInlineItem.IsChecked  = $false
    Save-Config
})
$layoutInlineItem.Add_Click({
    Set-LayoutMode 'Inline'
    $layoutStackedItem.IsChecked = $false
    $layoutInlineItem.IsChecked  = $true
    Save-Config
})
$menuLayout.Items.Add($layoutStackedItem) | Out-Null
$menuLayout.Items.Add($layoutInlineItem) | Out-Null
$menu.Items.Add($menuLayout) | Out-Null

# Text Size / Scaling Submenu
$menuSize = New-Object System.Windows.Controls.MenuItem
$menuSize.Header = 'Text Size (DPI Scaling)'

$sizeOptions = @(
    @{ Id = 'Small';    Name = 'Compact (Small)' },
    @{ Id = 'Standard'; Name = 'Standard (Default)' },
    @{ Id = 'Large';    Name = 'Large (1440p / 4K)' }
)
foreach ($so in $sizeOptions) {
    $itemSo = New-Object System.Windows.Controls.MenuItem
    $itemSo.Header = $so.Name
    $itemSo.Tag    = $so.Id
    $itemSo.IsChecked = ($script:Config.FontSizePreset -eq $so.Id)
    $itemSo.Add_Click({
        param($s, $e)
        Set-FontSizePreset $s.Tag
        Save-Config
        foreach ($sub in $menuSize.Items) { $sub.IsChecked = ($sub.Tag -eq $s.Tag) }
    })
    $menuSize.Items.Add($itemSo) | Out-Null
}
$menu.Items.Add($menuSize) | Out-Null

# Widget Opacity Submenu
$menuOpacity = New-Object System.Windows.Controls.MenuItem
$menuOpacity.Header = 'Widget Opacity'

$opacityOptions = @(
    @{ Val = 1.0;  Name = '100% (Solid)' },
    @{ Val = 0.85; Name = '85% (Subtle Glass)' },
    @{ Val = 0.70; Name = '70% (Translucent)' },
    @{ Val = 0.50; Name = '50% (Ghost / Minimal)' }
)
foreach ($op in $opacityOptions) {
    $itemOp = New-Object System.Windows.Controls.MenuItem
    $itemOp.Header = $op.Name
    $itemOp.Tag    = $op.Val
    $itemOp.IsChecked = ([Math]::Abs($script:Config.Opacity - $op.Val) -lt 0.05)
    $itemOp.Add_Click({
        param($s, $e)
        Set-WidgetOpacity ([double]$s.Tag)
        Save-Config
        foreach ($sub in $menuOpacity.Items) { $sub.IsChecked = ($sub.Tag -eq $s.Tag) }
    })
    $menuOpacity.Items.Add($itemOp) | Out-Null
}
$menu.Items.Add($menuOpacity) | Out-Null

# Refresh Rate Submenu
$menuRate = New-Object System.Windows.Controls.MenuItem
$menuRate.Header = 'Refresh Interval'
$rates = @(
    @{ Ms = 500;  Name = 'Fast (0.5s)' },
    @{ Ms = 1000; Name = 'Normal (1.0s)' },
    @{ Ms = 2000; Name = 'Battery Saver (2.0s)' }
)
foreach ($r in $rates) {
    $rItem = New-Object System.Windows.Controls.MenuItem
    $rItem.Header = $r.Name
    $rItem.Tag    = $r.Ms
    $rItem.IsChecked = ($script:Config.IntervalMs -eq $r.Ms)
    $rItem.Add_Click({
        param($s, $e)
        $script:Config.IntervalMs = [int]$s.Tag
        $timer.Interval = [TimeSpan]::FromMilliseconds($script:Config.IntervalMs)
        Save-Config
        foreach ($sub in $menuRate.Items) { $sub.IsChecked = ($sub.Tag -eq $s.Tag) }
    })
    $menuRate.Items.Add($rItem) | Out-Null
}
$menu.Items.Add($menuRate) | Out-Null

$menu.Items.Add((New-Object System.Windows.Controls.Separator)) | Out-Null

# Start with Windows (Registry Run Key)
$runKeyPath = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'
$runKeyName = 'NetSpeedTaskbar'

function Test-StartupEnabled {
    $val = (Get-ItemProperty -Path $runKeyPath -Name $runKeyName -ErrorAction SilentlyContinue).$runKeyName
    return [bool]$val
}

$menuStartup = New-Object System.Windows.Controls.MenuItem
$menuStartup.Header = 'Start with Windows'
$menuStartup.IsCheckable = $true
$menuStartup.IsChecked = Test-StartupEnabled
$menuStartup.Add_Click({
    if ($menuStartup.IsChecked) {
        $exe = Join-Path $script:ScriptDir 'NetSpeedTaskbar.exe'
        $vbs = Join-Path $script:ScriptDir 'Start-NetSpeedTaskbar.vbs'
        if (Test-Path $exe) {
            $cmd = "`"$exe`""
        } elseif (Test-Path $vbs) {
            $cmd = "wscript.exe `"$vbs`""
        } else {
            $cmd = "powershell.exe -WindowStyle Hidden -NoProfile -ExecutionPolicy Bypass -Sta -File `"$($script:ScriptPath)`""
        }
        Set-ItemProperty -Path $runKeyPath -Name $runKeyName -Value $cmd -Force
    } else {
        Remove-ItemProperty -Path $runKeyPath -Name $runKeyName -ErrorAction SilentlyContinue
    }
})
$menu.Items.Add($menuStartup) | Out-Null

# Reset to Factory Defaults
$menuReset = New-Object System.Windows.Controls.MenuItem
$menuReset.Header = 'Reset to Factory Defaults'
$menuReset.Add_Click({
    $res = [System.Windows.MessageBox]::Show("Reset all NetSpeedTaskbar settings and re-dock to primary monitor?", "NetSpeedTaskbar", [System.Windows.MessageBoxButton]::YesNo, [System.Windows.MessageBoxImage]::Question)
    if ($res -eq [System.Windows.MessageBoxResult]::Yes) {
        if (Test-Path $configFile) {
            Remove-Item $configFile -Force -ErrorAction SilentlyContinue
        }
        if (Test-Path $appUsageFile) {
            Remove-Item $appUsageFile -Force -ErrorAction SilentlyContinue
        }
        $script:AppUsage               = New-EmptyAppUsageStore
        $script:appUsageDirty          = $false
        $script:Config = $defaultConfig.Clone()
        $script:alertWarnTriggered     = $false
        $script:alertExceededTriggered = $false
        $script:healthData             = $null
        $script:healthFailStreak       = 0
        $script:healthOutageAlertSent  = $false
        $script:lastHealthAlertKey     = ''
        $script:sessionRxBytes = 0L
        $script:sessionTxBytes = 0L
        $script:historyDown.Clear()
        $script:historyUp.Clear()
        Set-ThemeColors 'Auto'
        Set-LayoutMode 'Stacked'
        Set-WidgetOpacity 1.0
        Set-FontSizePreset 'Standard'
        Set-ClickThroughMode $false $false
        Set-TaskbarWidgetVisible $true $false
        Set-TrayIconVisible $false $false
        Snap-ToPrimaryTaskbar
        Start-HealthMonitorSample $true
    }
})
$menu.Items.Add($menuReset) | Out-Null

$menu.Items.Add((New-Object System.Windows.Controls.Separator)) | Out-Null

# Exit
$menuExit = New-Object System.Windows.Controls.MenuItem
$menuExit.Header = 'Exit'
$menuExit.Add_Click({
    $timer.Stop()
    $win.Close()
})
$menu.Items.Add($menuExit) | Out-Null

# ------------------------------------------------------------------------------
# 9g. Unified Main Application Window (Single-Window Fluent UI - All 9 Pages)
# ------------------------------------------------------------------------------
$script:dashWindow     = $null
$script:dashCtx        = $null
$script:dashRefreshAct = $null
$script:tcpConnPs      = $null
$script:tcpConnAsync   = $null
$script:tcpConnData    = @()
$script:tcpConnTimer   = $null
$script:uDiagPs        = $null
$script:uDiagAsync     = $null
$script:uDiagTimer     = $null
$script:uDiagResults   = @()

function Stop-UnifiedDiagnostics {
    if ($script:uDiagTimer) { try { $script:uDiagTimer.Stop() } catch { }; $script:uDiagTimer = $null }
    if ($script:uDiagPs) {
        try { $script:uDiagPs.Stop() } catch { }
        try { $script:uDiagPs.Dispose() } catch { }
        $script:uDiagPs    = $null
        $script:uDiagAsync = $null
    }
}

function Start-TcpConnectionsSnapshot {
    if ($script:tcpConnPs) { return }
    try {
        $ps = [powershell]::Create()
        [void]$ps.AddScript({
            try {
                $procMap = @{}
                Get-Process -ErrorAction SilentlyContinue | ForEach-Object { $procMap[$_.Id] = $_.ProcessName }
                $conns = Get-NetTCPConnection -ErrorAction SilentlyContinue |
                    Where-Object { $_.State -ne 'Bound' } |
                    Sort-Object @{Expression={ if ($_.State -eq 'Established') { 0 } elseif ($_.State -eq 'Listen') { 1 } else { 2 } }}, OwningProcess |
                    Select-Object -First 150
                $rows = @()
                foreach ($c in $conns) {
                    $pidVal = [int]$c.OwningProcess
                    $pName  = if ($procMap.ContainsKey($pidVal)) { $procMap[$pidVal] } elseif ($pidVal -eq 0) { 'System Idle' } elseif ($pidVal -eq 4) { 'System' } else { "PID $pidVal" }
                    $rows += [PSCustomObject]@{
                        Process    = $pName
                        Pid        = $pidVal
                        LocalAddr  = "$($c.LocalAddress):$($c.LocalPort)"
                        RemoteAddr = "$($c.RemoteAddress):$($c.RemotePort)"
                        State      = $c.State.ToString()
                    }
                }
                return @($rows)
            } catch {
                return @()
            }
        })
        $script:tcpConnPs    = $ps
        $script:tcpConnAsync = $ps.BeginInvoke()

        $t = New-Object System.Windows.Threading.DispatcherTimer
        $t.Interval = [TimeSpan]::FromMilliseconds(150)
        $script:tcpConnTimer = $t
        $t.Add_Tick({
            if ($script:tcpConnAsync -and $script:tcpConnAsync.IsCompleted) {
                if ($script:tcpConnTimer) { $script:tcpConnTimer.Stop(); $script:tcpConnTimer = $null }
                try {
                    $script:tcpConnData = @($script:tcpConnPs.EndInvoke($script:tcpConnAsync))
                } catch { $script:tcpConnData = @() }
                finally {
                    if ($script:tcpConnPs) { $script:tcpConnPs.Dispose(); $script:tcpConnPs = $null; $script:tcpConnAsync = $null }
                }
                if ($script:dashCtx -and $script:dashCtx.ActivePage -eq 'Connections' -and $script:dashRefreshAct) {
                    & $script:dashRefreshAct $true
                }
            }
        })
        $t.Start()
    } catch { }
}

# ==============================================================================
# DEVICES ON MY NETWORK (Windows neighbor / ARP table, zero admin)
# - Passive by default: reads the Windows neighbor cache (Get-NetNeighbor).
# - Optional "Scan Subnet": pings the local subnet (max 254 hosts) ONLY on click
#   so idle devices appear in the neighbor cache.
# - Vendor names come from the official IEEE OUI registry, downloaded ONLY when
#   the user clicks "Download Vendor List" (stored locally as oui.tsv).
# - Known devices are remembered locally (devices.json) to flag NEW devices.
# ==============================================================================
$script:lanDevices        = @()
$script:lanScanPs         = $null
$script:lanScanAsync      = $null
$script:lanScanTimer      = $null
$script:lanScanStatus     = 'Not scanned yet. Click Refresh to read the Windows neighbor table.'
$script:lanLastScan       = [DateTime]::MinValue
$script:lanScanContext    = $null
$script:ouiPs             = $null
$script:ouiAsync          = $null
$script:ouiTimer          = $null
$script:ouiPath           = Join-Path $configDir 'oui.tsv'
$script:knownDevicesPath  = Join-Path $configDir 'devices.json'
$script:knownDevices      = @{}

function Load-KnownDevices {
    $script:knownDevices = @{}
    try {
        if (Test-Path $script:knownDevicesPath) {
            $obj = Get-Content -Path $script:knownDevicesPath -Raw -ErrorAction Stop | ConvertFrom-Json
            foreach ($p in $obj.PSObject.Properties) {
                $script:knownDevices[$p.Name] = @{
                    FirstSeen = [string]$p.Value.FirstSeen
                    LastSeen  = [string]$p.Value.LastSeen
                    LastIp    = [string]$p.Value.LastIp
                    Name      = [string]$p.Value.Name
                    New       = [bool]$p.Value.New
                }
            }
        }
    } catch { $script:knownDevices = @{} }
}

function Save-KnownDevices {
    try {
        if (-not (Test-Path $configDir)) { New-Item -ItemType Directory -Path $configDir -Force | Out-Null }
        $script:knownDevices | ConvertTo-Json -Depth 4 | Set-Content -Path $script:knownDevicesPath -Encoding UTF8 -Force
    } catch { }
}
Load-KnownDevices

function Test-RandomizedMac([string]$mac) {
    # Locally administered bit set (2nd hex digit 2/6/A/E) = private/randomized MAC (phones, Windows random HW address)
    if (-not $mac -or $mac.Length -lt 2) { return $false }
    return ('26AE'.IndexOf([char]::ToUpper($mac[1])) -ge 0)
}

function Get-LanSweepTargets([string]$localIp, [int]$prefixLen) {
    $targets = New-Object 'System.Collections.Generic.List[string]'
    try {
        $b = ([System.Net.IPAddress]::Parse($localIp)).GetAddressBytes()
        $ipNum = ([uint64]$b[0] -shl 24) + ([uint64]$b[1] -shl 16) + ([uint64]$b[2] -shl 8) + [uint64]$b[3]
        # Never sweep more than a /24 (254 hosts)
        $eff   = [Math]::Max(24, [Math]::Min(30, $prefixLen))
        $full  = [uint64]4294967295
        $mask  = ($full -shl (32 - $eff)) -band $full
        $net   = $ipNum -band $mask
        $bcast = $net + ($full - $mask)
        for ($n = $net + 1; $n -lt $bcast; $n++) {
            if ($n -eq $ipNum) { continue }
            $targets.Add(('{0}.{1}.{2}.{3}' -f (($n -shr 24) -band 255), (($n -shr 16) -band 255), (($n -shr 8) -band 255), ($n -band 255)))
        }
    } catch { }
    return ,$targets.ToArray()
}

function Start-LanDeviceScan([bool]$sweep = $false) {
    if ($script:lanScanPs) { return }
    try {
        $ifs = @(Get-TargetInterfaces)
        if ($ifs.Count -eq 0) {
            $script:lanDevices    = @()
            $script:lanScanStatus = 'No active network adapter - connect to a network to list devices.'
            if ($script:dashCtx -and $script:dashCtx.ActivePage -eq 'Devices' -and $script:dashRefreshAct) { & $script:dashRefreshAct $true }
            return
        }
        $ifc  = $ifs[0]
        $ipp  = $ifc.GetIPProperties()
        $idx  = 0
        try { $idx = $ipp.GetIPv4Properties().Index } catch { }
        if ($idx -le 0) { try { $idx = $ipp.GetIPv6Properties().Index } catch { } }

        $u4 = $ipp.UnicastAddresses | Where-Object { $_.Address.AddressFamily -eq [System.Net.Sockets.AddressFamily]::InterNetwork } | Select-Object -First 1
        $localIp   = if ($u4) { $u4.Address.ToString() } else { '' }
        $prefixLen = 24
        if ($u4) { try { $prefixLen = [int]$u4.PrefixLength } catch { } }
        $gwObj = $ipp.GatewayAddresses | Where-Object { $_.Address.AddressFamily -eq [System.Net.Sockets.AddressFamily]::InterNetwork -and $_.Address.ToString() -ne '0.0.0.0' } | Select-Object -First 1
        $gwIp  = if ($gwObj) { $gwObj.Address.ToString() } else { '' }
        $macRaw = ''
        try { $macRaw = $ifc.GetPhysicalAddress().ToString() } catch { }
        $ownMac = if ($macRaw.Length -eq 12) { ($macRaw -split '(..)' | Where-Object { $_ }) -join '-' } else { '' }

        $targets = @()
        if ($sweep -and $localIp) { $targets = Get-LanSweepTargets $localIp $prefixLen }

        $script:lanScanContext = @{
            AdapterName = $ifc.Name
            LocalIp     = $localIp
            OwnMac      = $ownMac.ToUpper()
            GatewayIp   = $gwIp
            Swept       = $targets.Count
        }
        $script:lanScanStatus = if ($sweep -and $targets.Count -gt 0) { "Scanning subnet ($($targets.Count) addresses) on $($ifc.Name)..." } else { "Reading Windows neighbor table on $($ifc.Name)..." }
        if ($script:dashCtx -and $script:dashCtx.ActivePage -eq 'Devices' -and $script:dashRefreshAct) { & $script:dashRefreshAct $true }

        $ps = [powershell]::Create()
        [void]$ps.AddScript({
            param($ifIndex, $sweepTargets, $ouiPath)
            $out = New-Object 'System.Collections.Generic.List[object]'
            try {
                # Optional subnet ping sweep (only when user clicked "Scan Subnet")
                if ($sweepTargets -and $sweepTargets.Count -gt 0) {
                    $batch = 64
                    for ($i = 0; $i -lt $sweepTargets.Count; $i += $batch) {
                        $last  = [Math]::Min($i + $batch, $sweepTargets.Count) - 1
                        $pings = @(); $tasks = @()
                        foreach ($ip in $sweepTargets[$i..$last]) {
                            try {
                                $p = New-Object System.Net.NetworkInformation.Ping
                                $pings += $p
                                $tasks += $p.SendPingAsync([string]$ip, 350)
                            } catch { }
                        }
                        if ($tasks.Count -gt 0) { try { [System.Threading.Tasks.Task]::WaitAll([System.Threading.Tasks.Task[]]$tasks, 2500) | Out-Null } catch { } }
                        foreach ($p in $pings) { try { $p.Dispose() } catch { } }
                    }
                    Start-Sleep -Milliseconds 400
                }

                $nbrs = @()
                if ($ifIndex -gt 0) { $nbrs = @(Get-NetNeighbor -InterfaceIndex $ifIndex -ErrorAction SilentlyContinue) }
                else { $nbrs = @(Get-NetNeighbor -ErrorAction SilentlyContinue) }

                $byMac = @{}
                foreach ($n in $nbrs) {
                    $st  = [string]$n.State
                    $mac = ([string]$n.LinkLayerAddress).ToUpper()
                    $ip  = [string]$n.IPAddress
                    if ($st -in @('Unreachable', 'Incomplete')) { continue }
                    if (-not $mac -or $mac.Length -lt 17) { continue }
                    if ($mac -match '^(00-00-00-00-00-00|FF-FF-FF-FF-FF-FF|01-00-5E|33-33)') { continue }
                    if ($ip -match '^(224\.|239\.|255\.)' -or $ip -match '^(?i)ff[0-9a-f]{2}:') { continue }
                    if (-not $byMac.ContainsKey($mac)) {
                        $byMac[$mac] = @{ Mac = $mac; Ipv4 = New-Object 'System.Collections.Generic.List[string]'; Ipv6 = New-Object 'System.Collections.Generic.List[string]'; State = $st }
                    }
                    $e = $byMac[$mac]
                    if ($ip.Contains(':')) { if (-not $e.Ipv6.Contains($ip)) { $e.Ipv6.Add($ip) } }
                    else { if (-not $e.Ipv4.Contains($ip)) { $e.Ipv4.Add($ip) } }
                    if ($st -eq 'Reachable') { $e.State = 'Reachable' }
                    elseif ($e.State -ne 'Reachable' -and $st -in @('Delay', 'Probe')) { $e.State = $st }
                }

                # Reverse DNS / LLMNR host names in parallel (bounded wait)
                $dnsTasks = @{}
                foreach ($e in $byMac.Values) {
                    if ($e.Ipv4.Count -gt 0) { try { $dnsTasks[$e.Mac] = [System.Net.Dns]::GetHostEntryAsync($e.Ipv4[0]) } catch { } }
                }
                if ($dnsTasks.Count -gt 0) {
                    try { [System.Threading.Tasks.Task]::WaitAll([System.Threading.Tasks.Task[]]@($dnsTasks.Values), 2500) | Out-Null } catch { }
                }

                # Vendor lookup from locally cached IEEE OUI registry (only prefixes we need)
                $needed = @{}
                foreach ($e in $byMac.Values) { $needed[$e.Mac.Replace('-', '').Substring(0, 6)] = '' }
                if ($ouiPath -and (Test-Path $ouiPath) -and $needed.Count -gt 0) {
                    try {
                        foreach ($line in [System.IO.File]::ReadLines($ouiPath)) {
                            if ($line.Length -gt 7) {
                                $pfx = $line.Substring(0, 6)
                                if ($needed.ContainsKey($pfx)) { $needed[$pfx] = $line.Substring(7) }
                            }
                        }
                    } catch { }
                }

                foreach ($e in $byMac.Values) {
                    $hn = ''
                    if ($dnsTasks.ContainsKey($e.Mac)) {
                        $t = $dnsTasks[$e.Mac]
                        if ($t.Status -eq [System.Threading.Tasks.TaskStatus]::RanToCompletion -and $t.Result -and $t.Result.HostName) {
                            $hn = [string]$t.Result.HostName
                            if ($hn -eq $e.Ipv4[0] -or $hn -match '^([0-9A-Fa-f]{2}[-:]){5}[0-9A-Fa-f]{2}') { $hn = '' }
                        }
                    }
                    $out.Add([PSCustomObject]@{
                        Mac      = $e.Mac
                        Ipv4     = if ($e.Ipv4.Count -gt 0) { $e.Ipv4[0] } else { '' }
                        Ipv6     = (@($e.Ipv6) -join ', ')
                        State    = $e.State
                        HostName = $hn
                        Vendor   = [string]$needed[$e.Mac.Replace('-', '').Substring(0, 6)]
                    })
                }
            } catch { }
            return ,$out.ToArray()
        }).AddArgument([int]$idx).AddArgument([string[]]$targets).AddArgument([string]$script:ouiPath)

        $script:lanScanPs    = $ps
        $script:lanScanAsync = $ps.BeginInvoke()

        $t = New-Object System.Windows.Threading.DispatcherTimer
        $t.Interval = [TimeSpan]::FromMilliseconds(250)
        $script:lanScanTimer = $t
        $t.Add_Tick({
            if (-not ($script:lanScanAsync -and $script:lanScanAsync.IsCompleted)) { return }
            if ($script:lanScanTimer) { $script:lanScanTimer.Stop(); $script:lanScanTimer = $null }
            $raw = @()
            try {
                $res = $script:lanScanPs.EndInvoke($script:lanScanAsync)
                foreach ($item in $res) { if ($item -is [System.Array]) { $raw += $item } elseif ($item) { $raw += $item } }
            } catch { $raw = @() }
            finally {
                if ($script:lanScanPs) { try { $script:lanScanPs.Dispose() } catch { }; $script:lanScanPs = $null; $script:lanScanAsync = $null }
            }
            Complete-LanDeviceScan $raw
        })
        $t.Start()
    } catch {
        $script:lanScanStatus = "Device scan failed: $($_.Exception.Message)"
        if ($script:lanScanPs) { try { $script:lanScanPs.Dispose() } catch { }; $script:lanScanPs = $null }
    }
}

function Complete-LanDeviceScan($raw) {
    $ctxScan  = $script:lanScanContext
    $nowStr   = [DateTime]::Now.ToString('yyyy-MM-dd HH:mm:ss')
    $isFirstEver = ($script:knownDevices.Count -eq 0)
    $newCount = 0
    $rows = New-Object 'System.Collections.Generic.List[object]'

    # This PC (never appears in its own neighbor table)
    if ($ctxScan -and $ctxScan.LocalIp) {
        $rows.Add([PSCustomObject]@{
            Name = "$env:COMPUTERNAME (This PC)"; Ipv4 = $ctxScan.LocalIp; Ipv6 = ''; Mac = $ctxScan.OwnMac
            Vendor = ''; State = 'Self'; Role = 'ThisPC'; IsNew = $false; IsRandom = (Test-RandomizedMac $ctxScan.OwnMac); FirstSeen = ''
        })
    }

    foreach ($d in $raw) {
        if (-not $d -or -not $d.Mac) { continue }
        if ($ctxScan -and $d.Mac -eq $ctxScan.OwnMac) { continue }
        $role = if ($ctxScan -and $ctxScan.GatewayIp -and $d.Ipv4 -eq $ctxScan.GatewayIp) { 'Router' } else { 'Device' }
        $isRandom = Test-RandomizedMac $d.Mac
        $vendor = if ($d.Vendor) { $d.Vendor } elseif ($isRandom) { 'Private (randomized) address' } else { '' }

        $isNew = $false
        if ($script:knownDevices.ContainsKey($d.Mac)) {
            $k = $script:knownDevices[$d.Mac]
            $k.LastSeen = $nowStr; $k.LastIp = $d.Ipv4
            if ($d.HostName) { $k.Name = $d.HostName }
            try { $isNew = [bool]$k.New -and ([DateTime]::Now - [DateTime]::Parse($k.FirstSeen)).TotalHours -lt 24 } catch { }
        } else {
            $script:knownDevices[$d.Mac] = @{ FirstSeen = $nowStr; LastSeen = $nowStr; LastIp = $d.Ipv4; Name = $d.HostName; New = (-not $isFirstEver) }
            if (-not $isFirstEver) {
                $isNew = $true; $newCount++
                $label = if ($d.HostName) { $d.HostName } elseif ($vendor) { $vendor } else { 'Unknown device' }
                Add-NetworkEvent 'Warning' 'Device' "New device seen on network: $label ($($d.Ipv4), $($d.Mac))"
            }
        }
        $nm = if ($d.HostName) { $d.HostName } elseif ($script:knownDevices[$d.Mac].Name) { $script:knownDevices[$d.Mac].Name } else { '' }
        $rows.Add([PSCustomObject]@{
            Name = $nm; Ipv4 = $d.Ipv4; Ipv6 = $d.Ipv6; Mac = $d.Mac; Vendor = $vendor; State = $d.State
            Role = $role; IsNew = $isNew; IsRandom = $isRandom; FirstSeen = $script:knownDevices[$d.Mac].FirstSeen
        })
    }

    # Sort: This PC, Router, then by IPv4 numerically
    $script:lanDevices = @($rows | Sort-Object @{ Expression = { if ($_.Role -eq 'ThisPC') { 0 } elseif ($_.Role -eq 'Router') { 1 } else { 2 } } },
        @{ Expression = { try { $bb = ([System.Net.IPAddress]::Parse($_.Ipv4)).GetAddressBytes(); ([uint64]$bb[0] -shl 24) + ([uint64]$bb[1] -shl 16) + ([uint64]$bb[2] -shl 8) + [uint64]$bb[3] } catch { [uint64]::MaxValue } } })

    Save-KnownDevices
    $script:lanLastScan = [DateTime]::Now
    $others = [Math]::Max(0, $script:lanDevices.Count - 1)
    $vendNote = if (Test-Path $script:ouiPath) { '' } else { '  Tip: click "Download Vendor List" to show manufacturer names.' }
    $newNote  = if ($newCount -gt 0) { "  $newCount new device(s) detected." } elseif ($isFirstEver -and $others -gt 0) { '  Baseline saved - future new devices will be flagged.' } else { '' }
    $adp = if ($ctxScan) { $ctxScan.AdapterName } else { '--' }
    $script:lanScanStatus = "Last scan $([DateTime]::Now.ToString('HH:mm:ss')) on $adp - $others other device(s) found.$newNote$vendNote"

    if ($newCount -gt 0) {
        try { Show-CapNotification 'NetSpeedTaskbar - New Device on Network' "$newCount new device(s) joined your network. Open Devices to review." 'Info' } catch { }
    }
    if ($script:dashCtx -and $script:dashCtx.ActivePage -eq 'Devices' -and $script:dashRefreshAct) { & $script:dashRefreshAct $true }
}

function Start-OuiDownload {
    if ($script:ouiPs) { return }
    try {
        $script:lanScanStatus = 'Downloading IEEE vendor registry (~4 MB) from standards-oui.ieee.org...'
        if ($script:dashCtx -and $script:dashCtx.ActivePage -eq 'Devices' -and $script:dashRefreshAct) { & $script:dashRefreshAct $true }
        if (-not (Test-Path $configDir)) { New-Item -ItemType Directory -Path $configDir -Force | Out-Null }

        $ps = [powershell]::Create()
        [void]$ps.AddScript({
            param($ouiPath)
            $tmp = "$ouiPath.download.csv"
            try {
                [System.Net.ServicePointManager]::SecurityProtocol = [System.Net.ServicePointManager]::SecurityProtocol -bor [System.Net.SecurityProtocolType]::Tls12
                $wc = New-Object System.Net.WebClient
                $wc.Headers.Add('User-Agent', 'NetSpeedTaskbar/2.0 (+https://github.com/Kgaphola45/NetSpeed)')
                $wc.DownloadFile('https://standards-oui.ieee.org/oui/oui.csv', $tmp)
                $wc.Dispose()
                $sb = New-Object System.Text.StringBuilder
                $count = 0
                foreach ($r in (Import-Csv -Path $tmp)) {
                    $a = ([string]$r.Assignment).Trim().ToUpper()
                    $o = (([string]$r.'Organization Name').Trim()) -replace '\s+', ' '
                    if ($a.Length -eq 6 -and $o) { [void]$sb.Append($a).Append("`t").Append($o).Append("`n"); $count++ }
                }
                if ($count -lt 1000) { throw "Unexpected registry format ($count entries)" }
                [System.IO.File]::WriteAllText($ouiPath, $sb.ToString(), (New-Object System.Text.UTF8Encoding($false)))
                return "OK:$count"
            } catch {
                return "ERR:$($_.Exception.Message)"
            } finally {
                Remove-Item -Path $tmp -Force -ErrorAction SilentlyContinue
            }
        }).AddArgument([string]$script:ouiPath)

        $script:ouiPs    = $ps
        $script:ouiAsync = $ps.BeginInvoke()
        $t = New-Object System.Windows.Threading.DispatcherTimer
        $t.Interval = [TimeSpan]::FromMilliseconds(400)
        $script:ouiTimer = $t
        $t.Add_Tick({
            if (-not ($script:ouiAsync -and $script:ouiAsync.IsCompleted)) { return }
            if ($script:ouiTimer) { $script:ouiTimer.Stop(); $script:ouiTimer = $null }
            $msg = ''
            try { $msg = [string](@($script:ouiPs.EndInvoke($script:ouiAsync)) | Select-Object -Last 1) } catch { $msg = "ERR:$($_.Exception.Message)" }
            finally { if ($script:ouiPs) { try { $script:ouiPs.Dispose() } catch { }; $script:ouiPs = $null; $script:ouiAsync = $null } }
            if ($msg -like 'OK:*') {
                $script:lanScanStatus = "Vendor registry saved ($($msg.Substring(3)) manufacturers). Refreshing device list..."
                Start-LanDeviceScan $false
            } else {
                $script:lanScanStatus = "Vendor registry download failed: $($msg -replace '^ERR:', '')"
                if ($script:dashCtx -and $script:dashCtx.ActivePage -eq 'Devices' -and $script:dashRefreshAct) { & $script:dashRefreshAct $true }
            }
        })
        $t.Start()
    } catch {
        $script:lanScanStatus = "Vendor registry download failed: $($_.Exception.Message)"
        if ($script:ouiPs) { try { $script:ouiPs.Dispose() } catch { }; $script:ouiPs = $null }
    }
}

function Stop-LanDeviceWork {
    foreach ($tn in @('lanScanTimer', 'ouiTimer')) {
        $tv = Get-Variable -Scope Script -Name $tn -ValueOnly -ErrorAction SilentlyContinue
        if ($tv) { try { $tv.Stop() } catch { }; Set-Variable -Scope Script -Name $tn -Value $null }
    }
    foreach ($pn in @('lanScanPs', 'ouiPs')) {
        $pv = Get-Variable -Scope Script -Name $pn -ValueOnly -ErrorAction SilentlyContinue
        if ($pv) { try { $pv.Stop() } catch { }; try { $pv.Dispose() } catch { }; Set-Variable -Scope Script -Name $pn -Value $null }
    }
}

function Start-UnifiedDiagnostics {
    param(
        [string]$TestType = 'Full',
        [string]$CustomTarget = ''
    )
    $ctx = $script:dashCtx
    if (-not $ctx -or -not $ctx.Win -or -not $ctx.Win.IsLoaded) { return }

    Stop-UnifiedDiagnostics

    if ($TestType -eq 'Traceroute' -and [string]::IsNullOrWhiteSpace($CustomTarget)) {
        $CustomTarget = $ctx.TxtTraceTarget.Text.Trim()
        if ([string]::IsNullOrWhiteSpace($CustomTarget)) { $CustomTarget = '1.1.1.1' }
    }

    $titleMap = @{
        'Full'         = 'Full Network Diagnostic Report'
        'Internet'     = 'Internet Connectivity Test'
        'Gateway'      = 'Gateway Ping Test'
        'Latency'      = 'External Latency Test'
        'PacketLoss'   = 'Packet Loss Test (10 Packets)'
        'Dns'          = 'DNS Resolution Test'
        'DnsBenchmark' = 'DNS Server Benchmark'
        'Traceroute'   = "Traceroute to $CustomTarget"
    }
    $ctx.DiagActiveTitle = if ($titleMap.ContainsKey($TestType)) { $titleMap[$TestType] } else { 'Network Diagnostics' }
    $ctx.DiagStatusLbl.Text = "Running: $($ctx.DiagActiveTitle)..."
    $ctx.DiagProgress.Visibility = [System.Windows.Visibility]::Visible
    $ctx.DiagProgress.IsIndeterminate = $true
    $ctx.BtnDiagCancel.IsEnabled = $true
    $ctx.DiagResultsPanel.Children.Clear()

    $activeIfaces = Get-TargetInterfaces
    $hasAdapter   = ($activeIfaces.Count -gt 0)
    $adapterName  = if ($hasAdapter) { "$($activeIfaces[0].Name) ($($activeIfaces[0].Description))" } else { '' }
    $gwIp = ''
    if ($hasAdapter) {
        try {
            $g = $activeIfaces[0].GetIPProperties().GatewayAddresses | Where-Object { $_.Address.ToString() -ne '0.0.0.0' -and $_.Address.ToString() -ne '::' }
            if ($g) { $gwIp = $g[0].Address.ToString() }
        } catch { }
    }
    $extTarget = if ($script:Config.HealthInternetTarget -and $script:Config.HealthInternetTarget -ne 'Auto') { [string]$script:Config.HealthInternetTarget } else { '1.1.1.1' }
    $dnsHost   = if ($script:Config.HealthDnsHost) { [string]$script:Config.HealthDnsHost } else { 'dns.msftncsi.com' }

    $ps = [powershell]::Create()
    [void]$ps.AddScript({
        param([string]$testType, [bool]$hasAdapter, [string]$adapterName, [string]$gwIp, [string]$extTarget, [string]$dnsHost, [string]$customTarget)

        $results = New-Object 'System.Collections.Generic.List[PSCustomObject]'

        function Run-PingBurst([string]$hostIp, [int]$count, [int]$timeoutMs) {
            $p = [System.Net.NetworkInformation.Ping]::new()
            $rtts = New-Object 'System.Collections.Generic.List[int]'
            $sent = 0; $lost = 0; $lastErr = ''
            try {
                for ($i = 0; $i -lt $count; $i++) {
                    $sent++
                    try {
                        $rep = $p.Send($hostIp, $timeoutMs)
                        if ($rep.Status -eq [System.Net.NetworkInformation.IPStatus]::Success) { $rtts.Add([int]$rep.RoundtripTime) }
                        else { $lost++; $lastErr = $rep.Status.ToString() }
                    } catch { $lost++; $lastErr = 'Error' }
                    if ($i -lt ($count - 1)) { Start-Sleep -Milliseconds 110 }
                }
            } finally { $p.Dispose() }
            $lossPct = if ($sent -gt 0) { [Math]::Round(($lost / [double]$sent) * 100.0, 1) } else { 100.0 }
            $min = -1; $avg = -1; $max = -1; $jit = 0
            if ($rtts.Count -gt 0) {
                $min = ($rtts | Measure-Object -Minimum).Minimum
                $max = ($rtts | Measure-Object -Maximum).Maximum
                $avg = [int][Math]::Round(($rtts | Measure-Object -Average).Average)
                if ($rtts.Count -ge 2) {
                    $ds = 0.0
                    for ($j = 1; $j -lt $rtts.Count; $j++) { $ds += [Math]::Abs($rtts[$j] - $rtts[$j - 1]) }
                    $jit = [int][Math]::Round($ds / ($rtts.Count - 1))
                }
            }
            return @{ Sent = $sent; Recv = ($sent - $lost); Lost = $lost; LossPct = $lossPct; Min = $min; Avg = $avg; Max = $max; Jitter = $jit; LastErr = $lastErr }
        }

        function Run-DnsCheck([string]$hostName) {
            $sw = [System.Diagnostics.Stopwatch]::StartNew()
            $code = [Win32]::ProbeDns($hostName)
            $sw.Stop()
            $ips = @()
            if ($code -eq 0) {
                try { $ips = @([System.Net.Dns]::GetHostAddresses($hostName) | Select-Object -First 3 | ForEach-Object { $_.IPAddressToString }) } catch { }
            }
            return @{ Ok = ($code -eq 0); Code = $code; Ms = [int]$sw.ElapsedMilliseconds; Ips = ($ips -join ', ') }
        }

        if ($testType -eq 'Full' -or $testType -eq 'Internet') {
            if ($hasAdapter) { $results.Add([PSCustomObject]@{ Name = '1. Active Network Adapter'; Status = 'Healthy'; ResponseTime = 'Connected'; Info = $adapterName }) }
            else { $results.Add([PSCustomObject]@{ Name = '1. Active Network Adapter'; Status = 'Failure'; ResponseTime = 'Disconnected'; Info = 'No active physical network adapter detected.' }) }
        }

        if ($testType -eq 'Full' -or $testType -eq 'Gateway' -or $testType -eq 'Internet') {
            $label = if ($testType -eq 'Full') { '2. Default Gateway Ping' } else { 'Gateway Ping Test' }
            if (-not $hasAdapter -or [string]::IsNullOrWhiteSpace($gwIp)) {
                $results.Add([PSCustomObject]@{ Name = $label; Status = 'Failure'; ResponseTime = '--'; Info = 'No default gateway configured (check Wi-Fi/Ethernet or DHCP).' })
            } else {
                $r = Run-PingBurst $gwIp $(if ($testType -eq 'Gateway') { 4 } else { 2 }) 1000
                if ($r.Recv -gt 0) {
                    $st = if ($r.Avg -gt 50 -or $r.Lost -gt 0) { 'Warning' } else { 'Healthy' }
                    $results.Add([PSCustomObject]@{ Name = $label; Status = $st; ResponseTime = "$($r.Avg) ms"; Info = "Target: $gwIp | Min/Avg/Max: $($r.Min)/$($r.Avg)/$($r.Max) ms | Loss: $($r.LossPct)%" })
                } else {
                    $results.Add([PSCustomObject]@{ Name = $label; Status = 'Failure'; ResponseTime = 'Timeout'; Info = "Gateway $gwIp did not respond ($($r.LastErr))." })
                }
            }
        }

        if ($testType -eq 'Full' -or $testType -eq 'Internet') {
            $label = if ($testType -eq 'Full') { '3. External Internet Connectivity' } else { 'Internet Connectivity Test' }
            $r = Run-PingBurst $extTarget 2 1400; $used = $extTarget
            if ($r.Recv -eq 0 -and $extTarget -eq '1.1.1.1') {
                $r2 = Run-PingBurst '8.8.8.8' 2 1400
                if ($r2.Recv -gt 0) { $r = $r2; $used = '8.8.8.8' }
            }
            if ($r.Recv -gt 0) {
                $st = if ($r.Avg -gt 150) { 'Warning' } else { 'Healthy' }
                $results.Add([PSCustomObject]@{ Name = $label; Status = $st; ResponseTime = "$($r.Avg) ms"; Info = "Reached external host $used directly (bypassing DNS)." })
            } else {
                $results.Add([PSCustomObject]@{ Name = $label; Status = 'Failure'; ResponseTime = 'Failed'; Info = "Could not reach external target $used ($($r.LastErr)). ISP/Modem WAN may be down." })
            }
        }

        if ($testType -eq 'Full' -or $testType -eq 'Dns' -or $testType -eq 'Internet') {
            $label = if ($testType -eq 'Full') { '4. DNS Resolution' } else { 'DNS Resolution Test' }
            $d = Run-DnsCheck $dnsHost
            if ($d.Ok) {
                $st = if ($d.Ms -gt 200) { 'Warning' } else { 'Healthy' }
                $results.Add([PSCustomObject]@{ Name = $label; Status = $st; ResponseTime = "$($d.Ms) ms"; Info = "Resolved $dnsHost -> $($d.Ips) (live bypass-cache Win32 query)." })
            } else {
                $results.Add([PSCustomObject]@{ Name = $label; Status = 'Failure'; ResponseTime = "$($d.Ms) ms"; Info = "Failed to resolve $dnsHost (Win32 DNS error $($d.Code))." })
            }
        }

        if ($testType -eq 'Full' -or $testType -eq 'Latency') {
            $label = if ($testType -eq 'Full') { '5. Latency & Jitter Measurement' } else { 'External Latency Test (4 Packets)' }
            $r = Run-PingBurst $extTarget 4 1400
            if ($r.Recv -gt 0) {
                $st = if ($r.Avg -ge 150 -or $r.Jitter -ge 35) { 'Warning' } else { 'Healthy' }
                $results.Add([PSCustomObject]@{ Name = $label; Status = $st; ResponseTime = "$($r.Avg) ms"; Info = "Target: $extTarget | Min: $($r.Min) ms | Avg: $($r.Avg) ms | Max: $($r.Max) ms | Jitter: $($r.Jitter) ms" })
            } else {
                $results.Add([PSCustomObject]@{ Name = $label; Status = 'Failure'; ResponseTime = 'Timeout'; Info = "No replies received from $extTarget ($($r.LastErr))." })
            }
        }

        if ($testType -eq 'Full' -or $testType -eq 'PacketLoss') {
            $label = if ($testType -eq 'Full') { '6. Packet Loss Measurement' } else { 'Packet Loss Test (10 Packets)' }
            $r = Run-PingBurst $extTarget $(if ($testType -eq 'PacketLoss') { 10 } else { 8 }) 1200
            $st = if ($r.LossPct -eq 0) { 'Healthy' } elseif ($r.LossPct -lt 10) { 'Warning' } else { 'Failure' }
            $results.Add([PSCustomObject]@{ Name = $label; Status = $st; ResponseTime = "$($r.LossPct)% loss"; Info = "Target: $extTarget | Sent: $($r.Sent) | Received: $($r.Recv) | Lost: $($r.Lost)" })
        }

        if ($testType -eq 'DnsBenchmark') {
            # Benchmark System DNS + 4 major public resolvers (real live queries)
            $sysDns = Run-DnsCheck $dnsHost
            $results.Add([PSCustomObject]@{
                Name         = 'System Configured DNS'
                Status       = if ($sysDns.Ok -and $sysDns.Ms -lt 120) { 'Healthy' } elseif ($sysDns.Ok) { 'Warning' } else { 'Failure' }
                ResponseTime = if ($sysDns.Ok) { "$($sysDns.Ms) ms" } else { 'Failed' }
                Info         = if ($sysDns.Ok) { "Resolved $dnsHost -> $($sysDns.Ips)" } else { "System DNS failed (error $($sysDns.Code))" }
            })
            $resolvers = @(
                @{ Name = 'Cloudflare DNS (1.1.1.1)'; Ip = '1.1.1.1' },
                @{ Name = 'Google Public DNS (8.8.8.8)'; Ip = '8.8.8.8' },
                @{ Name = 'Quad9 DNS (9.9.9.9)'; Ip = '9.9.9.9' },
                @{ Name = 'OpenDNS (208.67.222.222)'; Ip = '208.67.222.222' }
            )
            foreach ($rv in $resolvers) {
                $pr = Run-PingBurst $rv.Ip 3 1200
                if ($pr.Recv -gt 0) {
                    $st = if ($pr.Avg -lt 60) { 'Healthy' } elseif ($pr.Avg -lt 150) { 'Warning' } else { 'Failure' }
                    $results.Add([PSCustomObject]@{ Name = $rv.Name; Status = $st; ResponseTime = "$($pr.Avg) ms"; Info = "Min/Avg/Max: $($pr.Min)/$($pr.Avg)/$($pr.Max) ms | Loss: $($pr.LossPct)%" })
                } else {
                    $results.Add([PSCustomObject]@{ Name = $rv.Name; Status = 'Failure'; ResponseTime = 'Timeout'; Info = "No reply from $($rv.Ip) ($($pr.LastErr))." })
                }
            }
        }

        if ($testType -eq 'Traceroute') {
            $p = [System.Net.NetworkInformation.Ping]::new()
            $buf = [System.Text.Encoding]::ASCII.GetBytes('NetSpeedTrace1234567890123456789')
            try {
                for ($ttl = 1; $ttl -le 18; $ttl++) {
                    $opts = New-Object System.Net.NetworkInformation.PingOptions($ttl, $true)
                    $sw = [System.Diagnostics.Stopwatch]::StartNew()
                    $rep = $null
                    try { $rep = $p.Send($customTarget, 1200, $buf, $opts) } catch { }
                    $sw.Stop()
                    if ($rep -and ($rep.Status -eq [System.Net.NetworkInformation.IPStatus]::Success -or $rep.Status -eq [System.Net.NetworkInformation.IPStatus]::TtlExpired)) {
                        $addr = if ($rep.Address) { $rep.Address.ToString() } else { '*' }
                        $rtt  = [int]$sw.ElapsedMilliseconds
                        $isFinal = ($rep.Status -eq [System.Net.NetworkInformation.IPStatus]::Success)
                        $results.Add([PSCustomObject]@{
                            Name         = "Hop $ttl" + $(if ($isFinal) { ' (Destination)' } else { '' })
                            Status       = if ($isFinal) { 'Healthy' } elseif ($rtt -gt 150) { 'Warning' } else { 'Healthy' }
                            ResponseTime = "$rtt ms"
                            Info         = "Node: $addr"
                        })
                        if ($isFinal) { break }
                    } else {
                        $results.Add([PSCustomObject]@{ Name = "Hop $ttl"; Status = 'Disabled'; ResponseTime = '* ms'; Info = 'Request timed out.' })
                    }
                }
            } finally { $p.Dispose() }
        }

        return @($results)
    }).AddArgument($TestType).AddArgument($hasAdapter).AddArgument($adapterName).AddArgument($gwIp).AddArgument($extTarget).AddArgument($dnsHost).AddArgument($CustomTarget)

    $script:uDiagPs    = $ps
    $script:uDiagAsync = $ps.BeginInvoke()

    $t = New-Object System.Windows.Threading.DispatcherTimer
    $t.Interval = [TimeSpan]::FromMilliseconds(150)
    $script:uDiagTimer = $t
    $t.Add_Tick({
        $ctx = $script:dashCtx
        if ($script:uDiagAsync -and $script:uDiagAsync.IsCompleted) {
            if ($script:uDiagTimer) { $script:uDiagTimer.Stop(); $script:uDiagTimer = $null }
            try {
                $res = @($script:uDiagPs.EndInvoke($script:uDiagAsync))
                $script:uDiagResults = $res
                if ($ctx -and $ctx.Win -and $ctx.Win.IsLoaded) {
                    $ctx.DiagProgress.IsIndeterminate = $false
                    $ctx.DiagProgress.Visibility = [System.Windows.Visibility]::Collapsed
                    $ctx.BtnDiagCancel.IsEnabled = $false
                    $ctx.DiagResultsPanel.Children.Clear()

                    $isDark = ($script:Config.DashboardTheme -ne 'Light')
                    $cardBg = $brushConverter.ConvertFromString($(if ($isDark) { '#252525' } else { '#FFFFFF' }))
                    $cardBd = $brushConverter.ConvertFromString($(if ($isDark) { '#22FFFFFF' } else { '#1E000000' }))
                    $fgMain = $brushConverter.ConvertFromString($(if ($isDark) { '#FFFFFF' } else { '#1A1A1A' }))
                    $fgSub  = $brushConverter.ConvertFromString($(if ($isDark) { '#B2C4D4' } else { '#475569' }))

                    $fails = 0; $warns = 0
                    foreach ($item in $res) {
                        if ($null -eq $item) { continue }
                        if ($item.Status -eq 'Failure') { $fails++ } elseif ($item.Status -eq 'Warning') { $warns++ }
                        $sc = switch ($item.Status) { 'Healthy' { '#38E1B0' } 'Warning' { '#FFA447' } 'Failure' { '#FF4D4D' } default { '#808080' } }
                        $sb = $brushConverter.ConvertFromString($sc)

                        $card = New-Object System.Windows.Controls.Border
                        $card.Background = $cardBg; $card.BorderBrush = $cardBd; $card.BorderThickness = New-Object System.Windows.Thickness(1)
                        $card.CornerRadius = New-Object System.Windows.CornerRadius(6); $card.Padding = New-Object System.Windows.Thickness(12, 8, 12, 8); $card.Margin = New-Object System.Windows.Thickness(0, 3, 0, 3)

                        $sp = New-Object System.Windows.Controls.StackPanel
                        $g  = New-Object System.Windows.Controls.Grid
                        $g.ColumnDefinitions.Add((New-Object System.Windows.Controls.ColumnDefinition))
                        $c2 = New-Object System.Windows.Controls.ColumnDefinition; $c2.Width = [System.Windows.GridLength]::Auto
                        $g.ColumnDefinitions.Add($c2)

                        $lp = New-Object System.Windows.Controls.StackPanel; $lp.Orientation = [System.Windows.Controls.Orientation]::Horizontal
                        $dt = New-Object System.Windows.Shapes.Ellipse; $dt.Width = 7; $dt.Height = 7; $dt.Fill = $sb; $dt.Margin = New-Object System.Windows.Thickness(0,1,7,0); $dt.VerticalAlignment = [System.Windows.VerticalAlignment]::Center
                        $tn = New-Object System.Windows.Controls.TextBlock; $tn.Text = $item.Name; $tn.FontSize = 12; $tn.FontWeight = [System.Windows.FontWeights]::SemiBold; $tn.Foreground = $fgMain
                        $lp.Children.Add($dt) | Out-Null; $lp.Children.Add($tn) | Out-Null
                        [System.Windows.Controls.Grid]::SetColumn($lp, 0); $g.Children.Add($lp) | Out-Null

                        $ts = New-Object System.Windows.Controls.TextBlock; $ts.Text = "$($item.Status)  |  $($item.ResponseTime)"; $ts.FontSize = 11; $ts.FontWeight = [System.Windows.FontWeights]::SemiBold; $ts.Foreground = $sb
                        [System.Windows.Controls.Grid]::SetColumn($ts, 1); $g.Children.Add($ts) | Out-Null
                        $sp.Children.Add($g) | Out-Null

                        if ($item.Info) {
                            $ti = New-Object System.Windows.Controls.TextBlock; $ti.Text = $item.Info; $ti.FontSize = 10.5; $ti.Foreground = $fgSub; $ti.TextWrapping = [System.Windows.TextWrapping]::Wrap; $ti.Margin = New-Object System.Windows.Thickness(14, 4, 0, 0)
                            $sp.Children.Add($ti) | Out-Null
                        }
                        $card.Child = $sp
                        $ctx.DiagResultsPanel.Children.Add($card) | Out-Null
                    }

                    $sum = if ($fails -gt 0) { "$fails issue(s) found" } elseif ($warns -gt 0) { "$warns warning(s)" } else { 'All checks passed' }
                    $ctx.DiagStatusLbl.Text = "$($ctx.DiagActiveTitle) completed at $([DateTime]::Now.ToString('HH:mm:ss')) - $sum"
                    Add-NetworkEvent $(if ($fails -gt 0) { 'Error' } elseif ($warns -gt 0) { 'Warning' } else { 'Info' }) 'Diagnostics' "$($ctx.DiagActiveTitle): $sum"
                }
            } catch {
                if ($ctx -and $ctx.DiagStatusLbl) { $ctx.DiagStatusLbl.Text = 'Diagnostic cancelled.' }
            } finally {
                if ($script:uDiagPs) { $script:uDiagPs.Dispose(); $script:uDiagPs = $null; $script:uDiagAsync = $null }
            }
        }
    })
    $t.Start()
}

$script:appIconCache = @{}
function Get-ProcessIconSource([string]$exeName) {
    if ([string]::IsNullOrWhiteSpace($exeName)) { return $null }
    if ($null -eq $script:appIconCache) { $script:appIconCache = @{} }
    $key = $exeName.ToLower()
    if ($script:appIconCache.ContainsKey($key)) { return $script:appIconCache[$key] }
    $img = $null
    try {
        $procName = [System.IO.Path]::GetFileNameWithoutExtension($exeName)
        $proc = Get-Process -Name $procName -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($proc -and $proc.MainModule -and $proc.MainModule.FileName -and (Test-Path $proc.MainModule.FileName)) {
            $ico = [System.Drawing.Icon]::ExtractAssociatedIcon($proc.MainModule.FileName)
            if ($ico) {
                $bmpSrc = [System.Windows.Interop.Imaging]::CreateBitmapSourceFromHIcon(
                    $ico.Handle,
                    [System.Windows.Int32Rect]::Empty,
                    [System.Windows.Media.Imaging.BitmapSizeOptions]::FromWidthAndHeight(16, 16)
                )
                $bmpSrc.Freeze()
                $ico.Dispose()
                $img = $bmpSrc
            }
        }
    } catch { $img = $null }
    $script:appIconCache[$key] = $img
    return $img
}

function Resolve-UnifiedIsDark([string]$themeMode) {
    if ($themeMode -eq 'Light') { return $false }
    if ($themeMode -eq 'Dark')  { return $true }
    try { return (-not [Win32]::GetSystemAppsUseLightTheme()) } catch { return $true }
}

function Apply-UnifiedTheme([string]$themeMode) {
    $ctx = $script:dashCtx
    if (-not $ctx -or -not $ctx.Win) { return }
    if ($themeMode -notin 'System','Dark','Light') { $themeMode = 'System' }
    $isDark = Resolve-UnifiedIsDark $themeMode
    $ctx.IsDarkResolved = $isDark

    # Apply DWM title bar dark mode, caption/text/border colors, and Windows 11 Mica backdrop
    $micaActive = $false
    try {
        $hwnd = (New-Object System.Windows.Interop.WindowInteropHelper($ctx.Win)).Handle
        if ($hwnd -ne [IntPtr]::Zero) {
            if ($isDark) {
                $capRef = [Win32]::MakeColorRef(0x20, 0x20, 0x20)
                $txtRef = [Win32]::MakeColorRef(0xF3, 0xF3, 0xF3)
                $brdRef = [Win32]::MakeColorRef(0x33, 0x33, 0x33)
            } else {
                $capRef = [Win32]::MakeColorRef(0xF3, 0xF3, 0xF3)
                $txtRef = [Win32]::MakeColorRef(0x1A, 0x1A, 0x1A)
                $brdRef = [Win32]::MakeColorRef(0xD6, 0xD6, 0xD6)
            }
            $micaActive = [Win32]::ApplyWindowChrome($hwnd, $isDark, $capRef, $txtRef, $brdRef, $true)
            $hwndSrc = [System.Windows.Interop.HwndSource]::FromHwnd($hwnd)
            if ($hwndSrc -and $hwndSrc.CompositionTarget) {
                if ($micaActive) {
                    $hwndSrc.CompositionTarget.BackgroundColor = [System.Windows.Media.Colors]::Transparent
                } else {
                    $hwndSrc.CompositionTarget.BackgroundColor = if ($isDark) { [System.Windows.Media.Color]::FromRgb(0x20, 0x20, 0x20) } else { [System.Windows.Media.Color]::FromRgb(0xF3, 0xF3, 0xF3) }
                }
            }
        }
    } catch { $micaActive = $false }
    $ctx.MicaActive = $micaActive

    # Windows Accent Color (for selection & focus) — use $brushConverter so ResourceDictionary gets raw SolidColorBrush (never PSObject-wrapped)
    $accentHex = try { [Win32]::GetWindowsAccentHex($isDark) } catch { if ($isDark) { '#60CDFF' } else { '#0067C0' } }
    $hexBody   = $accentHex.TrimStart('#')
    if ($hexBody.Length -ne 6) { $hexBody = if ($isDark) { '60CDFF' } else { '0067C0' } }
    $accentBrush = $brushConverter.ConvertFromString("#FF$hexBody")
    $accentTint  = $brushConverter.ConvertFromString("#22$hexBody")
    $accentPress = $brushConverter.ConvertFromString("#36$hexBody")

    $res = $ctx.Win.Resources
    $res['AccentBrush'] = $accentBrush
    $res['AccentTint']  = $accentTint
    $res['AccentPress'] = $accentPress
    $res['StatusMint']  = $brushConverter.ConvertFromString($(if ($isDark) { '#38E1B0' } else { '#0F8A64' }))
    $res['StatusAmber'] = $brushConverter.ConvertFromString($(if ($isDark) { '#FFA447' } else { '#C66A00' }))
    $res['StatusRed']   = $brushConverter.ConvertFromString($(if ($isDark) { '#FF6B7A' } else { '#C42B1C' }))

    if ($isDark) {
        $res['BgRoot']        = if ($micaActive) { [System.Windows.Media.Brushes]::Transparent } else { $brushConverter.ConvertFromString('#202020') }
        $res['BgHeader']      = if ($micaActive) { $brushConverter.ConvertFromString('#33202020') } else { $brushConverter.ConvertFromString('#202020') }
        $res['BgSidebar']     = if ($micaActive) { $brushConverter.ConvertFromString('#481A1A1A') } else { $brushConverter.ConvertFromString('#191919') }
        $res['BgCard']        = if ($micaActive) { $brushConverter.ConvertFromString('#9E2B2B2B') } else { $brushConverter.ConvertFromString('#2B2B2B') }
        $res['BgCardAlt']     = if ($micaActive) { $brushConverter.ConvertFromString('#801E1E1E') } else { $brushConverter.ConvertFromString('#222222') }
        $res['BgInput']       = if ($micaActive) { $brushConverter.ConvertFromString('#B31E1E1E') } else { $brushConverter.ConvertFromString('#1C1C1C') }
        $res['BdSubtle']      = $brushConverter.ConvertFromString('#19FFFFFF')
        $res['BdStrong']      = $brushConverter.ConvertFromString('#2EFFFFFF')
        $res['GridLineBrush'] = $brushConverter.ConvertFromString('#14FFFFFF')
        $res['FgPrimary']     = $brushConverter.ConvertFromString('#F3F3F3')
        $res['FgSecondary']   = $brushConverter.ConvertFromString('#C5C9CE')
        $res['FgMuted']       = $brushConverter.ConvertFromString('#8E959E')
        $res['NavHover']      = $brushConverter.ConvertFromString('#12FFFFFF')
        $res['NavPress']      = $brushConverter.ConvertFromString('#0BFFFFFF')
        $res['NavActive']     = $brushConverter.ConvertFromString('#16FFFFFF')
        $res['BtnHover']      = $brushConverter.ConvertFromString('#20FFFFFF')
        $res['BtnPress']      = $brushConverter.ConvertFromString('#12FFFFFF')
    } else {
        $res['BgRoot']        = if ($micaActive) { [System.Windows.Media.Brushes]::Transparent } else { $brushConverter.ConvertFromString('#F3F3F3') }
        $res['BgHeader']      = if ($micaActive) { $brushConverter.ConvertFromString('#55F3F3F3') } else { $brushConverter.ConvertFromString('#F3F3F3') }
        $res['BgSidebar']     = if ($micaActive) { $brushConverter.ConvertFromString('#5CEAEAEA') } else { $brushConverter.ConvertFromString('#ECECEC') }
        $res['BgCard']        = if ($micaActive) { $brushConverter.ConvertFromString('#C4FFFFFF') } else { $brushConverter.ConvertFromString('#FFFFFF') }
        $res['BgCardAlt']     = if ($micaActive) { $brushConverter.ConvertFromString('#A6F8F9FA') } else { $brushConverter.ConvertFromString('#F8F9FA') }
        $res['BgInput']       = $brushConverter.ConvertFromString('#FFFFFF')
        $res['BdSubtle']      = $brushConverter.ConvertFromString('#16000000')
        $res['BdStrong']      = $brushConverter.ConvertFromString('#2B000000')
        $res['GridLineBrush'] = $brushConverter.ConvertFromString('#12000000')
        $res['FgPrimary']     = $brushConverter.ConvertFromString('#1A1A1A')
        $res['FgSecondary']   = $brushConverter.ConvertFromString('#4B5563')
        $res['FgMuted']       = $brushConverter.ConvertFromString('#6B7280')
        $res['NavHover']      = $brushConverter.ConvertFromString('#0D000000')
        $res['NavPress']      = $brushConverter.ConvertFromString('#08000000')
        $res['NavActive']     = $brushConverter.ConvertFromString('#12000000')
        $res['BtnHover']      = $brushConverter.ConvertFromString('#0F000000')
        $res['BtnPress']      = $brushConverter.ConvertFromString('#1A000000')
    }

    $ctx.Win.Background = $res['BgRoot']

    # Update Light / Dark / System icon toggle button
    if ($ctx.BtnThemeToggle) {
        if ($themeMode -eq 'System') {
            $ctx.BtnThemeToggle.Content = [string][char]0xE770
            $ctx.BtnThemeToggle.ToolTip = "Theme: Follow System ($(if ($isDark) { 'Dark' } else { 'Light' })) - Click to switch to Dark"
            [System.Windows.Automation.AutomationProperties]::SetName($ctx.BtnThemeToggle, 'Theme: Follow System. Switch to Dark theme.')
        } elseif ($themeMode -eq 'Dark') {
            $ctx.BtnThemeToggle.Content = [string][char]0xE708
            $ctx.BtnThemeToggle.ToolTip = 'Theme: Dark - Click to switch to Light'
            [System.Windows.Automation.AutomationProperties]::SetName($ctx.BtnThemeToggle, 'Theme: Dark. Switch to Light theme.')
        } else {
            $ctx.BtnThemeToggle.Content = [string][char]0xE706
            $ctx.BtnThemeToggle.ToolTip = 'Theme: Light - Click to switch to Follow System'
            [System.Windows.Automation.AutomationProperties]::SetName($ctx.BtnThemeToggle, 'Theme: Light. Switch to Follow System theme.')
        }
    }
}

function Show-UnifiedDashboardWindow {
    param(
        [string]$Page = '',
        [string]$DiagTest = '',
        [string]$DiagTarget = ''
    )

    $validPages = @('Overview','Diagnostics','Traffic','Connections','Adapters','Devices','Events','Alerts','Settings','About')
    $targetPage = if ($Page -in $validPages) { $Page } elseif ($script:Config.LastDashboardPage -in $validPages) { $script:Config.LastDashboardPage } else { 'Overview' }

    # Single-instance window management: focus existing window and navigate in-place
    if ($script:dashWindow -and $script:dashWindow.IsLoaded -and $script:dashCtx) {
        try {
            if ($script:dashWindow.WindowState -eq [System.Windows.WindowState]::Minimized) {
                $script:dashWindow.WindowState = [System.Windows.WindowState]::Normal
            }
            $script:dashWindow.Activate() | Out-Null
            $script:dashCtx.ActivePage = $targetPage
            $script:Config.LastDashboardPage = $targetPage
            Save-Config
            if ($script:dashSwitchPageAct) { & $script:dashSwitchPageAct $targetPage }
            if ($DiagTest) { Start-UnifiedDiagnostics -TestType $DiagTest -CustomTarget $DiagTarget }
            return
        } catch {
            $script:dashWindow = $null
            $script:dashCtx    = $null
        }
    }

    $unifiedXaml = @"
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        xmlns:sys="clr-namespace:System;assembly=mscorlib"
        Title="NetSpeedTaskbar"
        Width="1040" Height="700"
        MinWidth="900" MinHeight="600"
        WindowStartupLocation="CenterScreen"
        Background="{DynamicResource BgRoot}"
        Foreground="{DynamicResource FgPrimary}"
        FontFamily="Segoe UI Variable Text, Segoe UI Variable, Segoe UI"
        SnapsToDevicePixels="True"
        UseLayoutRounding="True"
        TextOptions.TextFormattingMode="Display">
    <Window.Resources>
        <!-- Design System Tokens: Colors & Brushes (updated dynamically by Apply-UnifiedTheme) -->
        <SolidColorBrush x:Key="BgRoot"        Color="#202020"/>
        <SolidColorBrush x:Key="BgHeader"      Color="#202020"/>
        <SolidColorBrush x:Key="BgSidebar"     Color="#191919"/>
        <SolidColorBrush x:Key="BgCard"        Color="#2B2B2B"/>
        <SolidColorBrush x:Key="BgCardAlt"     Color="#222222"/>
        <SolidColorBrush x:Key="BgInput"       Color="#1C1C1C"/>
        <SolidColorBrush x:Key="BdSubtle"      Color="#19FFFFFF"/>
        <SolidColorBrush x:Key="BdStrong"      Color="#2EFFFFFF"/>
        <SolidColorBrush x:Key="GridLineBrush" Color="#14FFFFFF"/>
        <SolidColorBrush x:Key="FgPrimary"     Color="#F3F3F3"/>
        <SolidColorBrush x:Key="FgSecondary"   Color="#C5C9CE"/>
        <SolidColorBrush x:Key="FgMuted"       Color="#8E959E"/>
        <SolidColorBrush x:Key="NavHover"      Color="#12FFFFFF"/>
        <SolidColorBrush x:Key="NavPress"      Color="#0BFFFFFF"/>
        <SolidColorBrush x:Key="NavActive"     Color="#16FFFFFF"/>
        <SolidColorBrush x:Key="BtnHover"      Color="#20FFFFFF"/>
        <SolidColorBrush x:Key="BtnPress"      Color="#12FFFFFF"/>
        <SolidColorBrush x:Key="AccentBrush"   Color="#60CDFF"/>
        <SolidColorBrush x:Key="AccentTint"    Color="#2260CDFF"/>
        <SolidColorBrush x:Key="AccentPress"   Color="#3660CDFF"/>
        <SolidColorBrush x:Key="StatusMint"    Color="#38E1B0"/>
        <SolidColorBrush x:Key="StatusAmber"   Color="#FFA447"/>
        <SolidColorBrush x:Key="StatusRed"     Color="#FF6B7A"/>

        <!-- Corner Radii & Type Ramp -->
        <CornerRadius x:Key="CardRadius">8</CornerRadius>
        <CornerRadius x:Key="ControlRadius">4</CornerRadius>
        <sys:Double x:Key="TypeCaption">11</sys:Double>
        <sys:Double x:Key="TypeBody">12</sys:Double>
        <sys:Double x:Key="TypeSubtitle">14</sys:Double>
        <sys:Double x:Key="TypeTitle">20</sys:Double>
        <sys:Double x:Key="TypeKpi">28</sys:Double>

        <!-- Accessible Keyboard Focus Ring -->
        <Style x:Key="FluentFocusVisual">
            <Setter Property="Control.Template">
                <Setter.Value>
                    <ControlTemplate>
                        <Border BorderBrush="{DynamicResource AccentBrush}" BorderThickness="2" CornerRadius="5" Margin="-2"/>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>

        <!-- Section Title -->
        <Style x:Key="SectionTitle" TargetType="TextBlock">
            <Setter Property="FontSize" Value="{StaticResource TypeSubtitle}"/>
            <Setter Property="FontWeight" Value="SemiBold"/>
            <Setter Property="Foreground" Value="{DynamicResource FgPrimary}"/>
        </Style>

        <!-- Card & KPI Card -->
        <Style x:Key="CardBorder" TargetType="Border">
            <Setter Property="Background" Value="{DynamicResource BgCard}"/>
            <Setter Property="BorderBrush" Value="{DynamicResource BdSubtle}"/>
            <Setter Property="BorderThickness" Value="1"/>
            <Setter Property="CornerRadius" Value="{StaticResource CardRadius}"/>
            <Setter Property="Padding" Value="16,12"/>
        </Style>

        <Style x:Key="KpiCard" TargetType="Border" BasedOn="{StaticResource CardBorder}">
            <Setter Property="Padding" Value="16,12"/>
        </Style>

        <!-- Chip Badge -->
        <Style x:Key="ChipBadge" TargetType="Border">
            <Setter Property="CornerRadius" Value="12"/>
            <Setter Property="BorderThickness" Value="1"/>
            <Setter Property="Padding" Value="10,4"/>
            <Setter Property="VerticalAlignment" Value="Center"/>
        </Style>

        <!-- Sidebar NavItem (with 3px left accent pill & 150ms hover/press opacity transition) -->
        <Style x:Key="NavBtn" TargetType="Button">
            <Setter Property="Background" Value="Transparent"/>
            <Setter Property="Foreground" Value="{DynamicResource FgSecondary}"/>
            <Setter Property="BorderThickness" Value="0"/>
            <Setter Property="HorizontalContentAlignment" Value="Stretch"/>
            <Setter Property="Padding" Value="8,8"/>
            <Setter Property="Margin" Value="8,2"/>
            <Setter Property="FontSize" Value="{StaticResource TypeBody}"/>
            <Setter Property="Cursor" Value="Hand"/>
            <Setter Property="FocusVisualStyle" Value="{StaticResource FluentFocusVisual}"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="Button">
                        <Grid>
                            <Border Name="HoverLayer" Background="{DynamicResource NavHover}" CornerRadius="{StaticResource ControlRadius}" Opacity="0"/>
                            <Border Name="Bd" Background="{TemplateBinding Background}" CornerRadius="{StaticResource ControlRadius}" Padding="{TemplateBinding Padding}">
                                <Grid>
                                    <Border Name="ActivePill" Width="3" Height="16" CornerRadius="1.5" Background="{DynamicResource AccentBrush}" HorizontalAlignment="Left" VerticalAlignment="Center" Visibility="Collapsed"/>
                                    <ContentPresenter Margin="8,0,0,0" HorizontalAlignment="{TemplateBinding HorizontalContentAlignment}" VerticalAlignment="Center"/>
                                </Grid>
                            </Border>
                        </Grid>
                        <ControlTemplate.Triggers>
                            <Trigger Property="IsMouseOver" Value="True">
                                <Trigger.EnterActions>
                                    <BeginStoryboard><Storyboard><DoubleAnimation Storyboard.TargetName="HoverLayer" Storyboard.TargetProperty="Opacity" To="1" Duration="0:0:0.15"/></Storyboard></BeginStoryboard>
                                </Trigger.EnterActions>
                                <Trigger.ExitActions>
                                    <BeginStoryboard><Storyboard><DoubleAnimation Storyboard.TargetName="HoverLayer" Storyboard.TargetProperty="Opacity" To="0" Duration="0:0:0.15"/></Storyboard></BeginStoryboard>
                                </Trigger.ExitActions>
                            </Trigger>
                            <Trigger Property="IsPressed" Value="True">
                                <Setter TargetName="HoverLayer" Property="Background" Value="{DynamicResource NavPress}"/>
                                <Setter TargetName="HoverLayer" Property="Opacity" Value="1"/>
                            </Trigger>
                        </ControlTemplate.Triggers>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>

        <!-- IconButton (34x34 Fluent icon trigger) -->
        <Style x:Key="IconButton" TargetType="Button">
            <Setter Property="Width" Value="34"/>
            <Setter Property="Height" Value="34"/>
            <Setter Property="Background" Value="Transparent"/>
            <Setter Property="Foreground" Value="{DynamicResource FgPrimary}"/>
            <Setter Property="BorderBrush" Value="Transparent"/>
            <Setter Property="BorderThickness" Value="1"/>
            <Setter Property="FontFamily" Value="Segoe Fluent Icons, Segoe MDL2 Assets"/>
            <Setter Property="FontSize" Value="14"/>
            <Setter Property="Cursor" Value="Hand"/>
            <Setter Property="FocusVisualStyle" Value="{StaticResource FluentFocusVisual}"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="Button">
                        <Grid>
                            <Border Name="HoverLayer" Background="{DynamicResource NavHover}" BorderBrush="{DynamicResource BdSubtle}" BorderThickness="1" CornerRadius="{StaticResource ControlRadius}" Opacity="0"/>
                            <Border Name="Bd" Background="{TemplateBinding Background}" CornerRadius="{StaticResource ControlRadius}">
                                <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
                            </Border>
                        </Grid>
                        <ControlTemplate.Triggers>
                            <Trigger Property="IsMouseOver" Value="True">
                                <Trigger.EnterActions>
                                    <BeginStoryboard><Storyboard><DoubleAnimation Storyboard.TargetName="HoverLayer" Storyboard.TargetProperty="Opacity" To="1" Duration="0:0:0.15"/></Storyboard></BeginStoryboard>
                                </Trigger.EnterActions>
                                <Trigger.ExitActions>
                                    <BeginStoryboard><Storyboard><DoubleAnimation Storyboard.TargetName="HoverLayer" Storyboard.TargetProperty="Opacity" To="0" Duration="0:0:0.15"/></Storyboard></BeginStoryboard>
                                </Trigger.ExitActions>
                            </Trigger>
                            <Trigger Property="IsPressed" Value="True">
                                <Setter TargetName="HoverLayer" Property="Background" Value="{DynamicResource BtnPress}"/>
                                <Setter TargetName="HoverLayer" Property="Opacity" Value="1"/>
                            </Trigger>
                        </ControlTemplate.Triggers>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>

        <!-- Standard Fluent Button -->
        <Style x:Key="FluentBtn" TargetType="Button">
            <Setter Property="Background" Value="{DynamicResource BgCard}"/>
            <Setter Property="Foreground" Value="{DynamicResource FgPrimary}"/>
            <Setter Property="BorderBrush" Value="{DynamicResource BdSubtle}"/>
            <Setter Property="BorderThickness" Value="1"/>
            <Setter Property="Padding" Value="12,6"/>
            <Setter Property="FontSize" Value="{StaticResource TypeBody}"/>
            <Setter Property="Cursor" Value="Hand"/>
            <Setter Property="FocusVisualStyle" Value="{StaticResource FluentFocusVisual}"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="Button">
                        <Grid>
                            <Border Name="Bd" Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="{TemplateBinding BorderThickness}" CornerRadius="{StaticResource ControlRadius}"/>
                            <Border Name="HoverLayer" Background="{DynamicResource BtnHover}" CornerRadius="{StaticResource ControlRadius}" Opacity="0"/>
                            <ContentPresenter Margin="{TemplateBinding Padding}" HorizontalAlignment="Center" VerticalAlignment="Center"/>
                        </Grid>
                        <ControlTemplate.Triggers>
                            <Trigger Property="IsMouseOver" Value="True">
                                <Trigger.EnterActions>
                                    <BeginStoryboard><Storyboard><DoubleAnimation Storyboard.TargetName="HoverLayer" Storyboard.TargetProperty="Opacity" To="1" Duration="0:0:0.15"/></Storyboard></BeginStoryboard>
                                </Trigger.EnterActions>
                                <Trigger.ExitActions>
                                    <BeginStoryboard><Storyboard><DoubleAnimation Storyboard.TargetName="HoverLayer" Storyboard.TargetProperty="Opacity" To="0" Duration="0:0:0.15"/></Storyboard></BeginStoryboard>
                                </Trigger.ExitActions>
                            </Trigger>
                            <Trigger Property="IsPressed" Value="True">
                                <Setter TargetName="HoverLayer" Property="Background" Value="{DynamicResource BtnPress}"/>
                                <Setter TargetName="HoverLayer" Property="Opacity" Value="1"/>
                            </Trigger>
                            <Trigger Property="IsEnabled" Value="False">
                                <Setter Property="Opacity" Value="0.45"/>
                            </Trigger>
                        </ControlTemplate.Triggers>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>

        <!-- Primary Accent Button (uses Windows Accent Color) -->
        <Style x:Key="AccentBtn" TargetType="Button" BasedOn="{StaticResource FluentBtn}">
            <Setter Property="Background" Value="{DynamicResource AccentBrush}"/>
            <Setter Property="Foreground" Value="#FFFFFF"/>
            <Setter Property="BorderBrush" Value="{DynamicResource AccentBrush}"/>
            <Setter Property="FontWeight" Value="SemiBold"/>
        </Style>

        <!-- Compact Chip Button (for 1m / 5m / 1h time range) -->
        <Style x:Key="ChipBtn" TargetType="Button" BasedOn="{StaticResource FluentBtn}">
            <Setter Property="Padding" Value="10,3"/>
            <Setter Property="FontSize" Value="{StaticResource TypeCaption}"/>
            <Setter Property="Background" Value="Transparent"/>
        </Style>

        <!-- Input Box -->
        <Style x:Key="InputBox" TargetType="TextBox">
            <Setter Property="Background" Value="{DynamicResource BgInput}"/>
            <Setter Property="Foreground" Value="{DynamicResource FgPrimary}"/>
            <Setter Property="CaretBrush" Value="{DynamicResource FgPrimary}"/>
            <Setter Property="BorderBrush" Value="{DynamicResource BdSubtle}"/>
            <Setter Property="BorderThickness" Value="1"/>
            <Setter Property="Padding" Value="8,5"/>
            <Setter Property="FontSize" Value="{StaticResource TypeBody}"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="TextBox">
                        <Border Name="Bd" Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="{TemplateBinding BorderThickness}" CornerRadius="{StaticResource ControlRadius}">
                            <ScrollViewer x:Name="PART_ContentHost" Margin="2"/>
                        </Border>
                        <ControlTemplate.Triggers>
                            <Trigger Property="IsKeyboardFocused" Value="True">
                                <Setter TargetName="Bd" Property="BorderBrush" Value="{DynamicResource AccentBrush}"/>
                            </Trigger>
                        </ControlTemplate.Triggers>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>

        <!-- Sleek Fluent ProgressBar -->
        <Style TargetType="ProgressBar">
            <Setter Property="Height" Value="6"/>
            <Setter Property="Background" Value="{DynamicResource BdSubtle}"/>
            <Setter Property="Foreground" Value="{DynamicResource AccentBrush}"/>
            <Setter Property="BorderThickness" Value="0"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="ProgressBar">
                        <Grid x:Name="PART_Track">
                            <Border Background="{TemplateBinding Background}" CornerRadius="3"/>
                            <Border x:Name="PART_Indicator" HorizontalAlignment="Left" Background="{TemplateBinding Foreground}" CornerRadius="3"/>
                        </Grid>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>

        <!-- Subtle Link Button -->
        <Style x:Key="LinkBtn" TargetType="Button">
            <Setter Property="Background" Value="Transparent"/>
            <Setter Property="Foreground" Value="{DynamicResource AccentBrush}"/>
            <Setter Property="BorderThickness" Value="0"/>
            <Setter Property="FontSize" Value="{StaticResource TypeBody}"/>
            <Setter Property="FontWeight" Value="SemiBold"/>
            <Setter Property="Cursor" Value="Hand"/>
            <Setter Property="FocusVisualStyle" Value="{StaticResource FluentFocusVisual}"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="Button">
                        <Border Name="Bd" Background="Transparent" CornerRadius="{StaticResource ControlRadius}" Padding="6,3">
                            <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
                        </Border>
                        <ControlTemplate.Triggers>
                            <Trigger Property="IsMouseOver" Value="True">
                                <Setter TargetName="Bd" Property="Background" Value="{DynamicResource NavHover}"/>
                            </Trigger>
                        </ControlTemplate.Triggers>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>
    </Window.Resources>

    <Grid>
        <Grid.ColumnDefinitions>
            <ColumnDefinition Name="SidebarCol" Width="224"/>
            <ColumnDefinition Width="*"/>
        </Grid.ColumnDefinitions>

        <!-- PERSISTENT LEFT NAVIGATION SIDEBAR -->
        <Border Grid.Column="0" Background="{DynamicResource BgSidebar}" BorderBrush="{DynamicResource BdSubtle}" BorderThickness="0,0,1,0">
            <Grid>
                <Grid.RowDefinitions>
                    <RowDefinition Height="Auto"/>
                    <RowDefinition Height="*"/>
                    <RowDefinition Height="Auto"/>
                </Grid.RowDefinitions>

                <!-- Brand + Collapse Toggle -->
                <Grid Grid.Row="0" Margin="10,12,10,8">
                    <Grid.ColumnDefinitions>
                        <ColumnDefinition Width="Auto"/>
                        <ColumnDefinition Width="*"/>
                    </Grid.ColumnDefinitions>
                    <Button Name="BtnSidebarToggle" Grid.Column="0" Content="&#xE700;" Style="{StaticResource IconButton}" ToolTip="Collapse or expand navigation" AutomationProperties.Name="Toggle navigation sidebar"/>
                    <StackPanel Name="SideBrandPanel" Grid.Column="1" Margin="8,0,0,0" VerticalAlignment="Center">
                        <TextBlock Text="NetSpeedTaskbar" FontSize="14" FontWeight="SemiBold" Foreground="{DynamicResource FgPrimary}" TextTrimming="CharacterEllipsis"/>
                        <TextBlock Text="Network Monitor" FontSize="11" Foreground="{DynamicResource FgMuted}" TextTrimming="CharacterEllipsis"/>
                    </StackPanel>
                </Grid>

                <!-- Grouped Navigation Items with Segoe Fluent Icons -->
                <ScrollViewer Grid.Row="1" VerticalScrollBarVisibility="Auto">
                    <StackPanel Margin="0,4,0,8">
                        <TextBlock Name="NavGrpMonitor" Text="MONITOR" FontSize="10" FontWeight="SemiBold" Foreground="{DynamicResource FgMuted}" Margin="18,6,12,4"/>
                        <Button Name="NavOverview" Style="{StaticResource NavBtn}" ToolTip="Overview" AutomationProperties.Name="Overview">
                            <StackPanel Orientation="Horizontal">
                                <TextBlock Text="&#xE80F;" FontFamily="Segoe Fluent Icons, Segoe MDL2 Assets" FontSize="14" Width="22" VerticalAlignment="Center"/>
                                <TextBlock Name="NavLblOverview" Text="Overview" VerticalAlignment="Center"/>
                            </StackPanel>
                        </Button>
                        <Button Name="NavTraffic" Style="{StaticResource NavBtn}" ToolTip="Traffic Analytics" AutomationProperties.Name="Traffic Analytics">
                            <StackPanel Orientation="Horizontal">
                                <TextBlock Text="&#xE9D2;" FontFamily="Segoe Fluent Icons, Segoe MDL2 Assets" FontSize="14" Width="22" VerticalAlignment="Center"/>
                                <TextBlock Name="NavLblTraffic" Text="Traffic Analytics" VerticalAlignment="Center"/>
                            </StackPanel>
                        </Button>
                        <Button Name="NavEvents" Style="{StaticResource NavBtn}" ToolTip="Event History" AutomationProperties.Name="Event History">
                            <StackPanel Orientation="Horizontal">
                                <TextBlock Text="&#xE81C;" FontFamily="Segoe Fluent Icons, Segoe MDL2 Assets" FontSize="14" Width="22" VerticalAlignment="Center"/>
                                <TextBlock Name="NavLblEvents" Text="Event History" VerticalAlignment="Center"/>
                            </StackPanel>
                        </Button>

                        <TextBlock Name="NavGrpNetwork" Text="NETWORK" FontSize="10" FontWeight="SemiBold" Foreground="{DynamicResource FgMuted}" Margin="18,12,12,4"/>
                        <Button Name="NavDiagnostics" Style="{StaticResource NavBtn}" ToolTip="Diagnostics" AutomationProperties.Name="Diagnostics">
                            <StackPanel Orientation="Horizontal">
                                <TextBlock Text="&#xE9D9;" FontFamily="Segoe Fluent Icons, Segoe MDL2 Assets" FontSize="14" Width="22" VerticalAlignment="Center"/>
                                <TextBlock Name="NavLblDiagnostics" Text="Diagnostics" VerticalAlignment="Center"/>
                            </StackPanel>
                        </Button>
                        <Button Name="NavConnections" Style="{StaticResource NavBtn}" ToolTip="Connections" AutomationProperties.Name="Connections">
                            <StackPanel Orientation="Horizontal">
                                <TextBlock Text="&#xE839;" FontFamily="Segoe Fluent Icons, Segoe MDL2 Assets" FontSize="14" Width="22" VerticalAlignment="Center"/>
                                <TextBlock Name="NavLblConnections" Text="Connections" VerticalAlignment="Center"/>
                            </StackPanel>
                        </Button>
                        <Button Name="NavAdapters" Style="{StaticResource NavBtn}" ToolTip="Wi-Fi &amp; Adapters" AutomationProperties.Name="Wi-Fi and Adapters">
                            <StackPanel Orientation="Horizontal">
                                <TextBlock Text="&#xE701;" FontFamily="Segoe Fluent Icons, Segoe MDL2 Assets" FontSize="14" Width="22" VerticalAlignment="Center"/>
                                <TextBlock Name="NavLblAdapters" Text="Wi-Fi &amp; Adapters" VerticalAlignment="Center"/>
                            </StackPanel>
                        </Button>
                        <Button Name="NavDevices" Style="{StaticResource NavBtn}" ToolTip="Devices on Network" AutomationProperties.Name="Devices on Network">
                            <StackPanel Orientation="Horizontal">
                                <TextBlock Text="&#xE977;" FontFamily="Segoe Fluent Icons, Segoe MDL2 Assets" FontSize="14" Width="22" VerticalAlignment="Center"/>
                                <TextBlock Name="NavLblDevices" Text="Devices on Network" VerticalAlignment="Center"/>
                            </StackPanel>
                        </Button>

                        <TextBlock Name="NavGrpSystem" Text="SYSTEM" FontSize="10" FontWeight="SemiBold" Foreground="{DynamicResource FgMuted}" Margin="18,12,12,4"/>
                        <Button Name="NavAlerts" Style="{StaticResource NavBtn}" ToolTip="Alerts" AutomationProperties.Name="Alerts">
                            <StackPanel Orientation="Horizontal">
                                <TextBlock Text="&#xEA8F;" FontFamily="Segoe Fluent Icons, Segoe MDL2 Assets" FontSize="14" Width="22" VerticalAlignment="Center"/>
                                <TextBlock Name="NavLblAlerts" Text="Alerts" VerticalAlignment="Center"/>
                            </StackPanel>
                        </Button>
                        <Button Name="NavSettings" Style="{StaticResource NavBtn}" ToolTip="Settings" AutomationProperties.Name="Settings">
                            <StackPanel Orientation="Horizontal">
                                <TextBlock Text="&#xE713;" FontFamily="Segoe Fluent Icons, Segoe MDL2 Assets" FontSize="14" Width="22" VerticalAlignment="Center"/>
                                <TextBlock Name="NavLblSettings" Text="Settings" VerticalAlignment="Center"/>
                            </StackPanel>
                        </Button>
                        <Button Name="NavAbout" Style="{StaticResource NavBtn}" ToolTip="About" AutomationProperties.Name="About">
                            <StackPanel Orientation="Horizontal">
                                <TextBlock Text="&#xE946;" FontFamily="Segoe Fluent Icons, Segoe MDL2 Assets" FontSize="14" Width="22" VerticalAlignment="Center"/>
                                <TextBlock Name="NavLblAbout" Text="About" VerticalAlignment="Center"/>
                            </StackPanel>
                        </Button>
                    </StackPanel>
                </ScrollViewer>

                <!-- Sidebar Footer: Single Source of Truth for Active Adapter & Live Speeds -->
                <Border Name="SideFooterCard" Grid.Row="2" Margin="8,8,8,10" Background="{DynamicResource BgCard}" BorderBrush="{DynamicResource BdSubtle}" BorderThickness="1" CornerRadius="{StaticResource CardRadius}" Padding="10,8">
                    <Grid>
                        <StackPanel Name="SideFooterExpanded">
                            <StackPanel Orientation="Horizontal">
                                <Ellipse Name="SideFooterDot" Width="7" Height="7" Fill="{DynamicResource StatusMint}" VerticalAlignment="Center" Margin="0,0,6,0"/>
                                <TextBlock Name="SideAdapterLbl" Text="Checking adapter..." FontSize="11" FontWeight="SemiBold" Foreground="{DynamicResource FgPrimary}" TextTrimming="CharacterEllipsis"/>
                            </StackPanel>
                            <TextBlock Name="SideSpeedLbl" Text="0.0 KB/s / 0.0 KB/s" FontSize="11" Foreground="{DynamicResource FgSecondary}" Typography.NumeralAlignment="Tabular" Margin="0,4,0,0"/>
                        </StackPanel>
                        <TextBlock Name="SideFooterCompactIcon" Text="&#xE839;" FontFamily="Segoe Fluent Icons, Segoe MDL2 Assets" FontSize="14" Foreground="{DynamicResource StatusMint}" HorizontalAlignment="Center" VerticalAlignment="Center" Visibility="Collapsed"/>
                    </Grid>
                </Border>
            </Grid>
        </Border>

        <!-- MAIN CONTENT AREA (HEADER + DYNAMIC PAGE HOST) -->
        <Grid Grid.Column="1">
            <Grid.RowDefinitions>
                <RowDefinition Height="Auto"/>
                <RowDefinition Height="*"/>
            </Grid.RowDefinitions>

            <!-- CONSISTENT TOP HEADER -->
            <Border Grid.Row="0" Background="{DynamicResource BgHeader}" BorderBrush="{DynamicResource BdSubtle}" BorderThickness="0,0,0,1" Padding="24,14">
                <Grid>
                    <Grid.ColumnDefinitions>
                        <ColumnDefinition Width="*"/>
                        <ColumnDefinition Width="Auto"/>
                    </Grid.ColumnDefinitions>
                    <StackPanel Grid.Column="0" VerticalAlignment="Center">
                        <TextBlock Name="HdrPageTitle"    Text="Overview" FontSize="{StaticResource TypeTitle}" FontWeight="SemiBold" Foreground="{DynamicResource FgPrimary}"/>
                        <TextBlock Name="HdrPageSubtitle" Text="Live network throughput, latency, and bandwidth summary" FontSize="{StaticResource TypeBody}" Foreground="{DynamicResource FgMuted}" Margin="0,2,0,0" TextTrimming="CharacterEllipsis"/>
                    </StackPanel>
                    <StackPanel Grid.Column="1" Orientation="Horizontal" VerticalAlignment="Center">
                        <Border Name="HdrStatusPill" Style="{StaticResource ChipBadge}" Background="#1F38E1B0" BorderBrush="#6638E1B0" Margin="0,0,8,0">
                            <StackPanel Orientation="Horizontal">
                                <Ellipse Name="HdrStatusDot" Width="7" Height="7" Fill="{DynamicResource StatusMint}" VerticalAlignment="Center" Margin="0,0,6,0"/>
                                <TextBlock Name="HdrStatusText" Text="Healthy" FontSize="{StaticResource TypeCaption}" FontWeight="SemiBold" Foreground="{DynamicResource StatusMint}"/>
                            </StackPanel>
                        </Border>
                        <Button Name="BtnThemeToggle" Content="&#xE770;" Style="{StaticResource IconButton}" ToolTip="Theme: Follow System" AutomationProperties.Name="Switch theme"/>
                    </StackPanel>
                </Grid>
            </Border>

            <!-- DYNAMIC CONTENT PAGES (animated on switch via PageHostTransform) -->
            <Grid Name="PageHostGrid" Grid.Row="1" Margin="24,16">
                <Grid.RenderTransform>
                    <TranslateTransform x:Name="PageHostTransform" Y="0"/>
                </Grid.RenderTransform>

                <!-- 1. OVERVIEW PAGE -->
                <ScrollViewer Name="PageOverview" VerticalScrollBarVisibility="Auto" Visibility="Visible">
                    <StackPanel>
                        <!-- KPI Row: 28px Tabular Numerals + Mini Sparklines + Status Dots -->
                        <Grid Margin="0,0,0,16">
                            <Grid.ColumnDefinitions>
                                <ColumnDefinition Width="*"/><ColumnDefinition Width="12"/>
                                <ColumnDefinition Width="*"/><ColumnDefinition Width="12"/>
                                <ColumnDefinition Width="*"/><ColumnDefinition Width="12"/>
                                <ColumnDefinition Width="*"/>
                            </Grid.ColumnDefinitions>

                            <!-- KPI 1: Download -->
                            <Border Grid.Column="0" Style="{StaticResource KpiCard}">
                                <StackPanel>
                                    <Grid>
                                        <TextBlock Text="DOWNLOAD" FontSize="{StaticResource TypeCaption}" Foreground="{DynamicResource FgMuted}" FontWeight="SemiBold"/>
                                        <Ellipse Width="7" Height="7" Fill="{DynamicResource StatusMint}" HorizontalAlignment="Right" VerticalAlignment="Center"/>
                                    </Grid>
                                    <TextBlock Name="OvDown" Text="0.0 KB/s" FontSize="{StaticResource TypeKpi}" FontWeight="SemiBold" Foreground="{DynamicResource FgPrimary}" Typography.NumeralAlignment="Tabular" Margin="0,4,0,2" TextTrimming="CharacterEllipsis"/>
                                    <Canvas Name="OvSparkDownCanvas" Height="22" ClipToBounds="True" Margin="0,2,0,4">
                                        <Polyline Name="OvSparkDown" Stroke="{DynamicResource StatusMint}" StrokeThickness="1.6"/>
                                    </Canvas>
                                    <TextBlock Name="OvToday" Text="Today: 0 B" FontSize="{StaticResource TypeCaption}" Foreground="{DynamicResource FgSecondary}" Typography.NumeralAlignment="Tabular"/>
                                </StackPanel>
                            </Border>

                            <!-- KPI 2: Upload -->
                            <Border Grid.Column="2" Style="{StaticResource KpiCard}">
                                <StackPanel>
                                    <Grid>
                                        <TextBlock Text="UPLOAD" FontSize="{StaticResource TypeCaption}" Foreground="{DynamicResource FgMuted}" FontWeight="SemiBold"/>
                                        <Ellipse Width="7" Height="7" Fill="{DynamicResource StatusAmber}" HorizontalAlignment="Right" VerticalAlignment="Center"/>
                                    </Grid>
                                    <TextBlock Name="OvUp" Text="0.0 KB/s" FontSize="{StaticResource TypeKpi}" FontWeight="SemiBold" Foreground="{DynamicResource FgPrimary}" Typography.NumeralAlignment="Tabular" Margin="0,4,0,2" TextTrimming="CharacterEllipsis"/>
                                    <Canvas Name="OvSparkUpCanvas" Height="22" ClipToBounds="True" Margin="0,2,0,4">
                                        <Polyline Name="OvSparkUp" Stroke="{DynamicResource StatusAmber}" StrokeThickness="1.6"/>
                                    </Canvas>
                                    <TextBlock Name="OvMonth" Text="Month: 0 B" FontSize="{StaticResource TypeCaption}" Foreground="{DynamicResource FgSecondary}" Typography.NumeralAlignment="Tabular"/>
                                </StackPanel>
                            </Border>

                            <!-- KPI 3: Latency & Loss -->
                            <Border Grid.Column="4" Style="{StaticResource KpiCard}">
                                <StackPanel>
                                    <Grid>
                                        <TextBlock Text="LATENCY &amp; LOSS" FontSize="{StaticResource TypeCaption}" Foreground="{DynamicResource FgMuted}" FontWeight="SemiBold"/>
                                        <Ellipse Name="OvPingDot" Width="7" Height="7" Fill="{DynamicResource StatusMint}" HorizontalAlignment="Right" VerticalAlignment="Center"/>
                                    </Grid>
                                    <TextBlock Name="OvPing" Text="-- ms" FontSize="{StaticResource TypeKpi}" FontWeight="SemiBold" Foreground="{DynamicResource FgPrimary}" Typography.NumeralAlignment="Tabular" Margin="0,4,0,2"/>
                                    <Canvas Name="OvSparkPingCanvas" Height="22" ClipToBounds="True" Margin="0,2,0,4">
                                        <Polyline Name="OvSparkPing" Stroke="{DynamicResource AccentBrush}" StrokeThickness="1.6"/>
                                    </Canvas>
                                    <TextBlock Name="OvLoss" Text="Loss: 0%  |  Jitter: --" FontSize="{StaticResource TypeCaption}" Foreground="{DynamicResource FgSecondary}" Typography.NumeralAlignment="Tabular" TextTrimming="CharacterEllipsis"/>
                                </StackPanel>
                            </Border>

                            <!-- KPI 4: Quality Score -->
                            <Border Grid.Column="6" Style="{StaticResource KpiCard}">
                                <StackPanel>
                                    <Grid>
                                        <TextBlock Text="QUALITY SCORE" FontSize="{StaticResource TypeCaption}" Foreground="{DynamicResource FgMuted}" FontWeight="SemiBold"/>
                                        <Ellipse Name="OvQualDot" Width="7" Height="7" Fill="{DynamicResource StatusMint}" HorizontalAlignment="Right" VerticalAlignment="Center"/>
                                    </Grid>
                                    <TextBlock Name="OvQuality" Text="--/100" FontSize="{StaticResource TypeKpi}" FontWeight="SemiBold" Foreground="{DynamicResource FgPrimary}" Typography.NumeralAlignment="Tabular" Margin="0,4,0,2"/>
                                    <Canvas Name="OvSparkQualCanvas" Height="22" ClipToBounds="True" Margin="0,2,0,4">
                                        <Polyline Name="OvSparkQual" Stroke="{DynamicResource StatusMint}" StrokeThickness="1.6"/>
                                    </Canvas>
                                    <TextBlock Name="OvAdapter" Text="Adapter: --" FontSize="{StaticResource TypeCaption}" Foreground="{DynamicResource FgSecondary}" TextTrimming="CharacterEllipsis"/>
                                </StackPanel>
                            </Border>
                        </Grid>

                        <!-- Real-Time Bandwidth Graph (Y-axis, gridlines, gradient fills, 1m/5m/1h chips, hover crosshair) -->
                        <Border Style="{StaticResource CardBorder}" Margin="0,0,0,16">
                            <StackPanel>
                                <Grid Margin="0,0,0,10">
                                    <StackPanel Orientation="Horizontal" VerticalAlignment="Center">
                                        <TextBlock Text="Real-Time Bandwidth" Style="{StaticResource SectionTitle}"/>
                                        <Ellipse Width="7" Height="7" Fill="{DynamicResource StatusMint}" Margin="16,0,5,0" VerticalAlignment="Center"/>
                                        <TextBlock Text="Download" FontSize="{StaticResource TypeCaption}" Foreground="{DynamicResource FgSecondary}" VerticalAlignment="Center"/>
                                        <Ellipse Width="7" Height="7" Fill="{DynamicResource StatusAmber}" Margin="12,0,5,0" VerticalAlignment="Center"/>
                                        <TextBlock Text="Upload" FontSize="{StaticResource TypeCaption}" Foreground="{DynamicResource FgSecondary}" VerticalAlignment="Center"/>
                                    </StackPanel>
                                    <StackPanel Orientation="Horizontal" HorizontalAlignment="Right" VerticalAlignment="Center">
                                        <TextBlock Name="OvGraphScale" Text="Peak: 10 KB/s" FontSize="{StaticResource TypeCaption}" Foreground="{DynamicResource FgMuted}" VerticalAlignment="Center" Margin="0,0,12,0" Typography.NumeralAlignment="Tabular"/>
                                        <Button Name="BtnRange1m" Content="1m" Style="{StaticResource ChipBtn}" Margin="0,0,4,0" AutomationProperties.Name="Show 1 minute bandwidth range"/>
                                        <Button Name="BtnRange5m" Content="5m" Style="{StaticResource ChipBtn}" Margin="0,0,4,0" AutomationProperties.Name="Show 5 minute bandwidth range"/>
                                        <Button Name="BtnRange1h" Content="1h" Style="{StaticResource ChipBtn}" AutomationProperties.Name="Show 1 hour bandwidth range"/>
                                    </StackPanel>
                                </Grid>
                                <Grid Height="180">
                                    <Grid.ColumnDefinitions>
                                        <ColumnDefinition Width="64"/>
                                        <ColumnDefinition Width="*"/>
                                    </Grid.ColumnDefinitions>
                                    <!-- Y-Axis Labels -->
                                    <Grid Grid.Column="0" Margin="0,2,8,2">
                                        <TextBlock Name="OvYTop" Text="10 KB/s" FontSize="10" Foreground="{DynamicResource FgMuted}" HorizontalAlignment="Right" VerticalAlignment="Top" Typography.NumeralAlignment="Tabular"/>
                                        <TextBlock Name="OvYMid" Text="5 KB/s"  FontSize="10" Foreground="{DynamicResource FgMuted}" HorizontalAlignment="Right" VerticalAlignment="Center" Typography.NumeralAlignment="Tabular"/>
                                        <TextBlock Name="OvYBot" Text="0"       FontSize="10" Foreground="{DynamicResource FgMuted}" HorizontalAlignment="Right" VerticalAlignment="Bottom" Typography.NumeralAlignment="Tabular"/>
                                    </Grid>
                                    <!-- Graph Surface -->
                                    <Border Grid.Column="1" Background="{DynamicResource BgCardAlt}" BorderBrush="{DynamicResource BdSubtle}" BorderThickness="1" CornerRadius="6" Padding="2">
                                        <Grid>
                                            <!-- Faint Horizontal Gridlines -->
                                            <Grid IsHitTestVisible="False">
                                                <Grid.RowDefinitions>
                                                    <RowDefinition Height="*"/><RowDefinition Height="*"/><RowDefinition Height="*"/><RowDefinition Height="*"/>
                                                </Grid.RowDefinitions>
                                                <Border Grid.Row="0" BorderBrush="{DynamicResource GridLineBrush}" BorderThickness="0,0,0,1"/>
                                                <Border Grid.Row="1" BorderBrush="{DynamicResource GridLineBrush}" BorderThickness="0,0,0,1"/>
                                                <Border Grid.Row="2" BorderBrush="{DynamicResource GridLineBrush}" BorderThickness="0,0,0,1"/>
                                            </Grid>
                                            <Canvas Name="OvBwCanvas" Background="Transparent" ClipToBounds="True">
                                                <Polygon Name="OvBwDownArea">
                                                    <Polygon.Fill>
                                                        <LinearGradientBrush StartPoint="0,0" EndPoint="0,1">
                                                            <GradientStop Color="#4438E1B0" Offset="0"/>
                                                            <GradientStop Color="#0038E1B0" Offset="1"/>
                                                        </LinearGradientBrush>
                                                    </Polygon.Fill>
                                                </Polygon>
                                                <Polygon Name="OvBwUpArea">
                                                    <Polygon.Fill>
                                                        <LinearGradientBrush StartPoint="0,0" EndPoint="0,1">
                                                            <GradientStop Color="#38FFA447" Offset="0"/>
                                                            <GradientStop Color="#00FFA447" Offset="1"/>
                                                        </LinearGradientBrush>
                                                    </Polygon.Fill>
                                                </Polygon>
                                                <Polyline Name="OvBwDownLine" Stroke="{DynamicResource StatusMint}" StrokeThickness="2" StrokeLineJoin="Round"/>
                                                <Polyline Name="OvBwUpLine"   Stroke="{DynamicResource StatusAmber}" StrokeThickness="1.8" StrokeLineJoin="Round"/>
                                                <!-- Hover Crosshair & Floating Tooltip -->
                                                <Line Name="OvCrosshairLine" X1="0" X2="0" Y1="0" Y2="180" Stroke="{DynamicResource BdStrong}" StrokeThickness="1" StrokeDashArray="3,3" Visibility="Collapsed" IsHitTestVisible="False"/>
                                                <Ellipse Name="OvCrosshairDotD" Width="7" Height="7" Fill="{DynamicResource StatusMint}" Visibility="Collapsed" IsHitTestVisible="False"/>
                                                <Ellipse Name="OvCrosshairDotU" Width="7" Height="7" Fill="{DynamicResource StatusAmber}" Visibility="Collapsed" IsHitTestVisible="False"/>
                                                <Border Name="OvGraphTip" Background="{DynamicResource BgCard}" BorderBrush="{DynamicResource BdStrong}" BorderThickness="1" CornerRadius="4" Padding="8,5" Visibility="Collapsed" IsHitTestVisible="False">
                                                    <StackPanel>
                                                        <TextBlock Name="OvGraphTipTime" Text="--:--:--" FontSize="10" FontWeight="SemiBold" Foreground="{DynamicResource FgMuted}" Typography.NumeralAlignment="Tabular"/>
                                                        <TextBlock Name="OvGraphTipDown" Text="Down: --" FontSize="11" Foreground="{DynamicResource StatusMint}" Typography.NumeralAlignment="Tabular"/>
                                                        <TextBlock Name="OvGraphTipUp"   Text="Up: --"   FontSize="11" Foreground="{DynamicResource StatusAmber}" Typography.NumeralAlignment="Tabular"/>
                                                    </StackPanel>
                                                </Border>
                                            </Canvas>
                                        </Grid>
                                    </Border>
                                </Grid>
                            </StackPanel>
                        </Border>

                        <!-- Lower Insights Row: 3-Layer Health | Active Connection | Data Cap -->
                        <Grid Margin="0,0,0,16">
                            <Grid.ColumnDefinitions>
                                <ColumnDefinition Width="*"/><ColumnDefinition Width="12"/>
                                <ColumnDefinition Width="*"/><ColumnDefinition Width="12"/>
                                <ColumnDefinition Width="*"/>
                            </Grid.ColumnDefinitions>

                            <!-- Card A: 3-Layer Internet Health -->
                            <Border Grid.Column="0" Style="{StaticResource CardBorder}">
                                <StackPanel>
                                    <TextBlock Text="3-Layer Health" Style="{StaticResource SectionTitle}" Margin="0,0,0,10"/>
                                    <Grid Margin="0,3">
                                        <StackPanel Orientation="Horizontal">
                                            <Ellipse Name="OvHlthGwDot" Width="8" Height="8" Fill="{DynamicResource StatusMint}" VerticalAlignment="Center" Margin="0,0,8,0"/>
                                            <TextBlock Text="Gateway / Router" FontSize="{StaticResource TypeBody}" Foreground="{DynamicResource FgSecondary}"/>
                                        </StackPanel>
                                        <TextBlock Name="OvHlthGwMs" Text="-- ms" FontSize="{StaticResource TypeBody}" FontWeight="SemiBold" Foreground="{DynamicResource FgPrimary}" HorizontalAlignment="Right" Typography.NumeralAlignment="Tabular"/>
                                    </Grid>
                                    <Grid Margin="0,3">
                                        <StackPanel Orientation="Horizontal">
                                            <Ellipse Name="OvHlthNetDot" Width="8" Height="8" Fill="{DynamicResource StatusMint}" VerticalAlignment="Center" Margin="0,0,8,0"/>
                                            <TextBlock Text="Internet (External IP)" FontSize="{StaticResource TypeBody}" Foreground="{DynamicResource FgSecondary}"/>
                                        </StackPanel>
                                        <TextBlock Name="OvHlthNetMs" Text="-- ms" FontSize="{StaticResource TypeBody}" FontWeight="SemiBold" Foreground="{DynamicResource FgPrimary}" HorizontalAlignment="Right" Typography.NumeralAlignment="Tabular"/>
                                    </Grid>
                                    <Grid Margin="0,3">
                                        <StackPanel Orientation="Horizontal">
                                            <Ellipse Name="OvHlthDnsDot" Width="8" Height="8" Fill="{DynamicResource StatusMint}" VerticalAlignment="Center" Margin="0,0,8,0"/>
                                            <TextBlock Text="DNS Resolution" FontSize="{StaticResource TypeBody}" Foreground="{DynamicResource FgSecondary}"/>
                                        </StackPanel>
                                        <TextBlock Name="OvHlthDnsMs" Text="-- ms" FontSize="{StaticResource TypeBody}" FontWeight="SemiBold" Foreground="{DynamicResource FgPrimary}" HorizontalAlignment="Right" Typography.NumeralAlignment="Tabular"/>
                                    </Grid>
                                </StackPanel>
                            </Border>

                            <!-- Card B: Active Connection / Wi-Fi -->
                            <Border Grid.Column="2" Style="{StaticResource CardBorder}">
                                <StackPanel>
                                    <TextBlock Text="Active Connection" Style="{StaticResource SectionTitle}" Margin="0,0,0,10"/>
                                    <Grid Margin="0,3">
                                        <TextBlock Text="Adapter" FontSize="{StaticResource TypeBody}" Foreground="{DynamicResource FgSecondary}"/>
                                        <TextBlock Name="OvConnName" Text="--" FontSize="{StaticResource TypeBody}" FontWeight="SemiBold" Foreground="{DynamicResource FgPrimary}" HorizontalAlignment="Right" TextTrimming="CharacterEllipsis" MaxWidth="150"/>
                                    </Grid>
                                    <Grid Margin="0,3">
                                        <TextBlock Text="Link / Wi-Fi" FontSize="{StaticResource TypeBody}" Foreground="{DynamicResource FgSecondary}"/>
                                        <TextBlock Name="OvConnLink" Text="--" FontSize="{StaticResource TypeBody}" FontWeight="SemiBold" Foreground="{DynamicResource FgPrimary}" HorizontalAlignment="Right" TextTrimming="CharacterEllipsis" MaxWidth="150"/>
                                    </Grid>
                                    <Grid Margin="0,3">
                                        <TextBlock Text="Local IPv4" FontSize="{StaticResource TypeBody}" Foreground="{DynamicResource FgSecondary}"/>
                                        <TextBlock Name="OvConnIp" Text="--" FontSize="{StaticResource TypeBody}" FontWeight="SemiBold" Foreground="{DynamicResource FgPrimary}" HorizontalAlignment="Right" Typography.NumeralAlignment="Tabular"/>
                                    </Grid>
                                </StackPanel>
                            </Border>

                            <!-- Card C: Data Cap & Usage -->
                            <Border Grid.Column="4" Style="{StaticResource CardBorder}">
                                <StackPanel>
                                    <Grid Margin="0,0,0,8">
                                        <TextBlock Text="Data Cap" Style="{StaticResource SectionTitle}"/>
                                        <TextBlock Name="OvCapPct" Text="Unlimited" FontSize="{StaticResource TypeBody}" FontWeight="SemiBold" Foreground="{DynamicResource StatusMint}" HorizontalAlignment="Right" VerticalAlignment="Center" Typography.NumeralAlignment="Tabular"/>
                                    </Grid>
                                    <ProgressBar Name="OvCapBar" Maximum="100" Value="0" Height="8" Margin="0,2,0,8"/>
                                    <TextBlock Name="OvCapDetail" Text="No data cap configured" FontSize="{StaticResource TypeBody}" Foreground="{DynamicResource FgSecondary}" Typography.NumeralAlignment="Tabular" TextTrimming="CharacterEllipsis"/>
                                    <TextBlock Name="OvCapSub" Text="Today: 0 B  |  Month: 0 B" FontSize="{StaticResource TypeCaption}" Foreground="{DynamicResource FgMuted}" Typography.NumeralAlignment="Tabular" Margin="0,3,0,0"/>
                                </StackPanel>
                            </Border>
                        </Grid>

                        <!-- Top Bandwidth-Consuming Applications -->
                        <Border Style="{StaticResource CardBorder}">
                            <StackPanel>
                                <Grid Margin="0,0,0,8">
                                    <StackPanel Orientation="Horizontal" VerticalAlignment="Center">
                                        <TextBlock Text="Top Applications" Style="{StaticResource SectionTitle}"/>
                                        <TextBlock Text="Estimated (this month)" FontSize="{StaticResource TypeCaption}" Foreground="{DynamicResource FgMuted}" VerticalAlignment="Center" Margin="8,1,0,0"/>
                                    </StackPanel>
                                    <Button Name="BtnOvGoTraffic" Content="View full analytics" Style="{StaticResource LinkBtn}" HorizontalAlignment="Right"/>
                                </Grid>
                                <StackPanel Name="OvTopAppsPanel"/>
                            </StackPanel>
                        </Border>
                    </StackPanel>
                </ScrollViewer>

                <!-- 2. DIAGNOSTICS PAGE -->
                <Grid Name="PageDiagnostics" Visibility="Collapsed">
                    <Grid.RowDefinitions>
                        <RowDefinition Height="Auto"/>
                        <RowDefinition Height="Auto"/>
                        <RowDefinition Height="Auto"/>
                        <RowDefinition Height="*"/>
                    </Grid.RowDefinitions>

                    <Border Grid.Row="0" Style="{StaticResource CardBorder}" Margin="0,0,0,10">
                        <StackPanel>
                            <WrapPanel Margin="0,0,0,8">
                                <Button Name="BtnDiagFull"     Content="Run Full Diagnostic Report" Style="{StaticResource AccentBtn}" Margin="0,0,6,6"/>
                                <Button Name="BtnDiagInternet" Content="Internet Test"              Style="{StaticResource FluentBtn}" Margin="0,0,6,6"/>
                                <Button Name="BtnDiagGateway"  Content="Gateway Ping"               Style="{StaticResource FluentBtn}" Margin="0,0,6,6"/>
                                <Button Name="BtnDiagLatency"  Content="External Latency"           Style="{StaticResource FluentBtn}" Margin="0,0,6,6"/>
                                <Button Name="BtnDiagLoss"     Content="Packet Loss"                Style="{StaticResource FluentBtn}" Margin="0,0,6,6"/>
                                <Button Name="BtnDiagDns"      Content="DNS Resolution"             Style="{StaticResource FluentBtn}" Margin="0,0,6,6"/>
                                <Button Name="BtnDiagDnsBench" Content="DNS Benchmark"              Style="{StaticResource FluentBtn}" Margin="0,0,6,6"/>
                            </WrapPanel>
                            <StackPanel Orientation="Horizontal">
                                <TextBlock Text="Traceroute target:" FontSize="11.5" Foreground="{DynamicResource FgSecondary}" VerticalAlignment="Center" Margin="0,0,8,0"/>
                                <TextBox Name="TxtTraceTarget" Style="{StaticResource InputBox}" Text="1.1.1.1" Width="160" Margin="0,0,6,0"/>
                                <Button Name="BtnDiagTrace"  Content="Run Traceroute" Style="{StaticResource FluentBtn}" Margin="0,0,8,0"/>
                                <Button Name="BtnDiagCancel" Content="Cancel"         Style="{StaticResource FluentBtn}" IsEnabled="False" Margin="0,0,6,0"/>
                                <Button Name="BtnDiagCopy"   Content="Copy Report"    Style="{StaticResource FluentBtn}"/>
                            </StackPanel>
                        </StackPanel>
                    </Border>

                    <TextBlock Name="DiagStatusLbl" Grid.Row="1" Text="Select a diagnostic test above to run asynchronously." FontSize="11" Foreground="{DynamicResource FgSecondary}" Margin="2,0,0,6"/>
                    <ProgressBar Name="DiagProgress" Grid.Row="2" Height="4" Background="{DynamicResource BdSubtle}" Foreground="#38E1B0" BorderThickness="0" Margin="0,0,0,8" Visibility="Collapsed"/>

                    <Border Grid.Row="3" Style="{StaticResource CardBorder}" Padding="8">
                        <ScrollViewer VerticalScrollBarVisibility="Auto">
                            <StackPanel Name="DiagResultsPanel"/>
                        </ScrollViewer>
                    </Border>
                </Grid>

                <!-- 3. TRAFFIC ANALYTICS PAGE -->
                <Grid Name="PageTraffic" Visibility="Collapsed">
                    <Grid.RowDefinitions>
                        <RowDefinition Height="Auto"/>
                        <RowDefinition Height="Auto"/>
                        <RowDefinition Height="*"/>
                    </Grid.RowDefinitions>

                    <Grid Grid.Row="0" Margin="0,0,0,10">
                        <Grid.ColumnDefinitions>
                            <ColumnDefinition Width="*"/><ColumnDefinition Width="*"/><ColumnDefinition Width="*"/>
                        </Grid.ColumnDefinitions>
                        <Border Grid.Column="0" Style="{StaticResource CardBorder}" Margin="0,0,8,0">
                            <StackPanel>
                                <TextBlock Text="TODAY'S USAGE (MEASURED INTERFACE)" FontSize="9.5" Foreground="{DynamicResource FgMuted}" FontWeight="SemiBold"/>
                                <TextBlock Name="TrTodayVal" Text="0 B" FontSize="16" FontWeight="SemiBold" Foreground="{DynamicResource FgPrimary}" Typography.NumeralAlignment="Tabular" Margin="0,2,0,0"/>
                                <TextBlock Name="TrTodaySub" Text="Down: 0 B | Up: 0 B" FontSize="10" Foreground="{DynamicResource FgSecondary}"/>
                            </StackPanel>
                        </Border>
                        <Border Grid.Column="1" Style="{StaticResource CardBorder}" Margin="0,0,8,0">
                            <StackPanel>
                                <TextBlock Text="MONTHLY USAGE (MEASURED INTERFACE)" FontSize="9.5" Foreground="{DynamicResource FgMuted}" FontWeight="SemiBold"/>
                                <TextBlock Name="TrMonthVal" Text="0 B" FontSize="16" FontWeight="SemiBold" Foreground="{DynamicResource FgPrimary}" Typography.NumeralAlignment="Tabular" Margin="0,2,0,0"/>
                                <TextBlock Name="TrMonthSub" Text="Down: 0 B | Up: 0 B" FontSize="10" Foreground="{DynamicResource FgSecondary}"/>
                            </StackPanel>
                        </Border>
                        <Border Grid.Column="2" Style="{StaticResource CardBorder}">
                            <StackPanel>
                                <TextBlock Text="DATA CAP PROGRESS" FontSize="9.5" Foreground="{DynamicResource FgMuted}" FontWeight="SemiBold"/>
                                <TextBlock Name="TrCapVal" Text="Unlimited" FontSize="16" FontWeight="SemiBold" Foreground="#38E1B0" Typography.NumeralAlignment="Tabular" Margin="0,2,0,0"/>
                                <ProgressBar Name="TrCapBar" Height="5" Maximum="100" Value="0" Background="{DynamicResource BdSubtle}" Foreground="#38E1B0" BorderThickness="0" Margin="0,4,0,0"/>
                            </StackPanel>
                        </Border>
                    </Grid>

                    <Border Grid.Row="1" Style="{StaticResource CardBorder}" Margin="0,0,0,10">
                        <StackPanel>
                            <Grid>
                                <StackPanel Orientation="Horizontal">
                                    <Button Name="BtnTrMonth" Content="This Month"      Style="{StaticResource AccentBtn}" Margin="0,0,6,0"/>
                                    <Button Name="BtnTrToday" Content="Today"           Style="{StaticResource FluentBtn}" Margin="0,0,6,0"/>
                                    <Button Name="BtnTrDays"  Content="Daily History"   Style="{StaticResource FluentBtn}" Margin="0,0,12,0"/>
                                    <TextBox Name="TxtTrSearch" Style="{StaticResource InputBox}" Width="170" ToolTip="Filter applications"/>
                                </StackPanel>
                                <StackPanel Orientation="Horizontal" HorizontalAlignment="Right">
                                    <Button Name="BtnTrExport" Content="Export CSV" Style="{StaticResource FluentBtn}" Margin="0,0,6,0"/>
                                    <Button Name="BtnTrReset"  Content="Reset Period" Style="{StaticResource FluentBtn}"/>
                                </StackPanel>
                            </Grid>
                            <TextBlock Text="Note: Interface totals above are exact NIC byte counters (IPv4 + IPv6). Per-application breakdown below is estimated via active TCP/UDP sockets and process I/O." FontSize="10" Foreground="{DynamicResource FgMuted}" Margin="0,6,0,0" TextWrapping="Wrap"/>
                        </StackPanel>
                    </Border>

                    <Border Grid.Row="2" Style="{StaticResource CardBorder}" Padding="8">
                        <ScrollViewer VerticalScrollBarVisibility="Auto">
                            <StackPanel Name="TrListPanel"/>
                        </ScrollViewer>
                    </Border>
                </Grid>

                <!-- 4. CONNECTIONS PAGE -->
                <Grid Name="PageConnections" Visibility="Collapsed">
                    <Grid.RowDefinitions>
                        <RowDefinition Height="Auto"/>
                        <RowDefinition Height="*"/>
                    </Grid.RowDefinitions>
                    <Border Grid.Row="0" Style="{StaticResource CardBorder}" Margin="0,0,0,10">
                        <Grid>
                            <StackPanel Orientation="Horizontal">
                                <Button Name="BtnConnEstab" Content="Established" Style="{StaticResource AccentBtn}" Margin="0,0,6,0"/>
                                <Button Name="BtnConnAll"   Content="All States"  Style="{StaticResource FluentBtn}" Margin="0,0,12,0"/>
                                <TextBox Name="TxtConnSearch" Style="{StaticResource InputBox}" Width="200" ToolTip="Filter by process, IP, or port"/>
                            </StackPanel>
                            <StackPanel Orientation="Horizontal" HorizontalAlignment="Right">
                                <TextBlock Name="ConnCountLbl" Text="0 connections" FontSize="11" Foreground="{DynamicResource FgMuted}" VerticalAlignment="Center" Margin="0,0,10,0"/>
                                <Button Name="BtnConnRefresh" Content="Refresh" Style="{StaticResource FluentBtn}"/>
                            </StackPanel>
                        </Grid>
                    </Border>
                    <Border Grid.Row="1" Style="{StaticResource CardBorder}" Padding="8">
                        <ScrollViewer VerticalScrollBarVisibility="Auto">
                            <StackPanel Name="ConnListPanel"/>
                        </ScrollViewer>
                    </Border>
                </Grid>

                <!-- 5. WI-FI & ADAPTERS PAGE -->
                <ScrollViewer Name="PageAdapters" VerticalScrollBarVisibility="Auto" Visibility="Collapsed">
                    <StackPanel>
                        <Border Style="{StaticResource CardBorder}" Margin="0,0,0,12">
                            <StackPanel>
                                <Grid Margin="0,0,0,8">
                                    <TextBlock Text="Active Connection &amp; Wi-Fi Details" FontSize="13" FontWeight="SemiBold" Foreground="{DynamicResource FgPrimary}"/>
                                    <StackPanel Orientation="Horizontal" HorizontalAlignment="Right">
                                        <Button Name="BtnAdpFlushDns"  Content="Flush DNS"       Style="{StaticResource FluentBtn}" Margin="0,0,6,0"/>
                                        <Button Name="BtnAdpPubIp"     Content="Fetch Public IP" Style="{StaticResource FluentBtn}"/>
                                    </StackPanel>
                                </Grid>
                                <StackPanel Name="AdpActivePanel"/>
                            </StackPanel>
                        </Border>
                        <Border Style="{StaticResource CardBorder}">
                            <StackPanel>
                                <TextBlock Text="Available Network Adapters" FontSize="13" FontWeight="SemiBold" Foreground="{DynamicResource FgPrimary}" Margin="0,0,0,8"/>
                                <StackPanel Name="AdpListPanel"/>
                            </StackPanel>
                        </Border>
                    </StackPanel>
                </ScrollViewer>

                <!-- 5b. DEVICES ON NETWORK PAGE -->
                <Grid Name="PageDevices" Visibility="Collapsed">
                    <Grid.RowDefinitions>
                        <RowDefinition Height="Auto"/>
                        <RowDefinition Height="*"/>
                    </Grid.RowDefinitions>
                    <Border Grid.Row="0" Style="{StaticResource CardBorder}" Margin="0,0,0,10">
                        <StackPanel>
                            <Grid>
                                <StackPanel Orientation="Horizontal">
                                    <Button Name="BtnDevRefresh" Content="Refresh"      Style="{StaticResource AccentBtn}" Margin="0,0,6,0" ToolTip="Read the Windows neighbor (ARP) table - passive, no network traffic"/>
                                    <Button Name="BtnDevSweep"   Content="Scan Subnet"  Style="{StaticResource FluentBtn}" Margin="0,0,12,0" ToolTip="Ping every address on your local subnet (max 254) so idle devices appear"/>
                                    <TextBox Name="TxtDevSearch" Style="{StaticResource InputBox}" Width="190" ToolTip="Filter by name, IP, MAC, or vendor"/>
                                </StackPanel>
                                <StackPanel Orientation="Horizontal" HorizontalAlignment="Right">
                                    <TextBlock Name="DevCountLbl" Text="0 devices" FontSize="11" Foreground="{DynamicResource FgMuted}" VerticalAlignment="Center" Margin="0,0,10,0"/>
                                    <Button Name="BtnDevVendor" Content="Download Vendor List" Style="{StaticResource FluentBtn}" Margin="0,0,6,0" ToolTip="Download the official IEEE manufacturer registry (~4 MB) once and store it locally"/>
                                    <Button Name="BtnDevExport" Content="Export CSV" Style="{StaticResource FluentBtn}"/>
                                </StackPanel>
                            </Grid>
                            <TextBlock Name="DevStatusLbl" Text="" FontSize="10.5" Foreground="{DynamicResource FgSecondary}" Margin="0,8,0,0" TextWrapping="Wrap"/>
                            <TextBlock Text="Devices are read from the Windows neighbor table for the active adapter. Devices that have not communicated recently may be missing until you run Scan Subnet. Right-click a device to copy its details." FontSize="10" Foreground="{DynamicResource FgMuted}" Margin="0,4,0,0" TextWrapping="Wrap"/>
                        </StackPanel>
                    </Border>
                    <Border Grid.Row="1" Style="{StaticResource CardBorder}" Padding="8">
                        <Grid>
                            <Grid.RowDefinitions>
                                <RowDefinition Height="Auto"/>
                                <RowDefinition Height="*"/>
                            </Grid.RowDefinitions>
                            <Grid Grid.Row="0" Margin="9,0,9,6">
                                <Grid.ColumnDefinitions>
                                    <ColumnDefinition Width="2*"/>
                                    <ColumnDefinition Width="120"/>
                                    <ColumnDefinition Width="140"/>
                                    <ColumnDefinition Width="2*"/>
                                    <ColumnDefinition Width="80"/>
                                </Grid.ColumnDefinitions>
                                <TextBlock Grid.Column="0" Text="DEVICE"       FontSize="9.5" FontWeight="SemiBold" Foreground="{DynamicResource FgMuted}"/>
                                <TextBlock Grid.Column="1" Text="IP ADDRESS"   FontSize="9.5" FontWeight="SemiBold" Foreground="{DynamicResource FgMuted}"/>
                                <TextBlock Grid.Column="2" Text="MAC ADDRESS"  FontSize="9.5" FontWeight="SemiBold" Foreground="{DynamicResource FgMuted}"/>
                                <TextBlock Grid.Column="3" Text="VENDOR"       FontSize="9.5" FontWeight="SemiBold" Foreground="{DynamicResource FgMuted}"/>
                                <TextBlock Grid.Column="4" Text="STATE"        FontSize="9.5" FontWeight="SemiBold" Foreground="{DynamicResource FgMuted}" HorizontalAlignment="Right"/>
                            </Grid>
                            <ScrollViewer Grid.Row="1" VerticalScrollBarVisibility="Auto">
                                <StackPanel Name="DevListPanel"/>
                            </ScrollViewer>
                        </Grid>
                    </Border>
                </Grid>

                <!-- 6. EVENT HISTORY PAGE -->
                <Grid Name="PageEvents" Visibility="Collapsed">
                    <Grid.RowDefinitions>
                        <RowDefinition Height="Auto"/>
                        <RowDefinition Height="*"/>
                    </Grid.RowDefinitions>
                    <Border Grid.Row="0" Style="{StaticResource CardBorder}" Margin="0,0,0,10">
                        <Grid>
                            <StackPanel Orientation="Horizontal">
                                <Button Name="BtnEvAll"  Content="All"      Style="{StaticResource AccentBtn}" Margin="0,0,6,0"/>
                                <Button Name="BtnEvErr"  Content="Errors"   Style="{StaticResource FluentBtn}" Margin="0,0,6,0"/>
                                <Button Name="BtnEvWarn" Content="Warnings" Style="{StaticResource FluentBtn}" Margin="0,0,6,0"/>
                                <Button Name="BtnEvInfo" Content="Info"     Style="{StaticResource FluentBtn}"/>
                            </StackPanel>
                            <Button Name="BtnEvClear" Content="Clear History" Style="{StaticResource FluentBtn}" HorizontalAlignment="Right"/>
                        </Grid>
                    </Border>
                    <Border Grid.Row="1" Style="{StaticResource CardBorder}" Padding="10">
                        <ScrollViewer VerticalScrollBarVisibility="Auto">
                            <StackPanel Name="EvListPanel"/>
                        </ScrollViewer>
                    </Border>
                </Grid>

                <!-- 7. ALERTS PAGE -->
                <ScrollViewer Name="PageAlerts" VerticalScrollBarVisibility="Auto" Visibility="Collapsed">
                    <StackPanel>
                        <Border Style="{StaticResource CardBorder}" Margin="0,0,0,10">
                            <StackPanel>
                                <TextBlock Text="Threshold &amp; Outage Notification Rules" FontSize="13" FontWeight="SemiBold" Foreground="{DynamicResource FgPrimary}" Margin="0,0,0,10"/>
                                <Grid Margin="0,4">
                                    <CheckBox Name="AlChkPing" Content="Latency exceeds (ms):" Foreground="{DynamicResource FgPrimary}" VerticalAlignment="Center"/>
                                    <TextBox  Name="AlTxtPing" Style="{StaticResource InputBox}" Width="80" HorizontalAlignment="Right"/>
                                </Grid>
                                <Grid Margin="0,4">
                                    <CheckBox Name="AlChkLoss" Content="Packet loss exceeds (%):" Foreground="{DynamicResource FgPrimary}" VerticalAlignment="Center"/>
                                    <TextBox  Name="AlTxtLoss" Style="{StaticResource InputBox}" Width="80" HorizontalAlignment="Right"/>
                                </Grid>
                                <Grid Margin="0,4">
                                    <CheckBox Name="AlChkSpeed" Content="Download speed drops below (Mbps):" Foreground="{DynamicResource FgPrimary}" VerticalAlignment="Center"/>
                                    <TextBox  Name="AlTxtSpeed" Style="{StaticResource InputBox}" Width="80" HorizontalAlignment="Right"/>
                                </Grid>
                                <CheckBox Name="AlChkSpeedAct" Content="Only alert on low speed while actively downloading (&gt; 50 KB/s)" Foreground="{DynamicResource FgSecondary}" Margin="20,2,0,6"/>
                                <Grid Margin="0,4">
                                    <CheckBox Name="AlChkDisc" Content="Internet disconnects for (seconds):" Foreground="{DynamicResource FgPrimary}" VerticalAlignment="Center"/>
                                    <TextBox  Name="AlTxtDisc" Style="{StaticResource InputBox}" Width="80" HorizontalAlignment="Right"/>
                                </Grid>
                                <CheckBox Name="AlChkHealth" Content="Notify immediately on 3-layer Health Outage / Recovery" Foreground="{DynamicResource FgPrimary}" Margin="0,6,0,4"/>
                                <Grid Margin="0,6,0,0">
                                    <TextBlock Text="Cooldown between repeated alerts (seconds):" Foreground="{DynamicResource FgSecondary}" VerticalAlignment="Center"/>
                                    <TextBox Name="AlTxtCool" Style="{StaticResource InputBox}" Width="80" HorizontalAlignment="Right"/>
                                </Grid>
                            </StackPanel>
                        </Border>

                        <Border Style="{StaticResource CardBorder}" Margin="0,0,0,10">
                            <StackPanel>
                                <TextBlock Text="Data Cap Alerts (80% Warning / 90% Red Alarm / 100% Exceeded)" FontSize="13" FontWeight="SemiBold" Foreground="{DynamicResource FgPrimary}" Margin="0,0,0,8"/>
                                <Grid Margin="0,4">
                                    <TextBlock Text="Data Cap Limit (e.g. 200 GB, 500 MB, or 0 to disable):" Foreground="{DynamicResource FgSecondary}" VerticalAlignment="Center"/>
                                    <TextBox Name="AlTxtCap" Style="{StaticResource InputBox}" Width="110" HorizontalAlignment="Right"/>
                                </Grid>
                                <Grid Margin="0,4">
                                    <TextBlock Text="Cap Period:" Foreground="{DynamicResource FgSecondary}" VerticalAlignment="Center"/>
                                    <ComboBox Name="AlCmbCapPeriod" Width="110" HorizontalAlignment="Right">
                                        <ComboBoxItem Content="Monthly"/>
                                        <ComboBoxItem Content="Daily"/>
                                    </ComboBox>
                                </Grid>
                            </StackPanel>
                        </Border>

                        <StackPanel Orientation="Horizontal">
                            <Button Name="BtnAlSave" Content="Save Alert Settings" Style="{StaticResource AccentBtn}" Margin="0,0,8,0"/>
                            <Button Name="BtnAlTest" Content="Send Test Notification" Style="{StaticResource FluentBtn}"/>
                            <TextBlock Name="AlSavedLbl" Text="" FontSize="11" Foreground="#38E1B0" VerticalAlignment="Center" Margin="12,0,0,0"/>
                        </StackPanel>
                    </StackPanel>
                </ScrollViewer>

                <!-- 8. SETTINGS PAGE -->
                <ScrollViewer Name="PageSettings" VerticalScrollBarVisibility="Auto" Visibility="Collapsed">
                    <StackPanel>
                        <Border Style="{StaticResource CardBorder}" Margin="0,0,0,10">
                            <StackPanel>
                                <TextBlock Text="Appearance &amp; Taskbar Widget" FontSize="13" FontWeight="SemiBold" Foreground="{DynamicResource FgPrimary}" Margin="0,0,0,8"/>
                                <Grid Margin="0,4">
                                    <TextBlock Text="Widget Colour Theme:" Foreground="{DynamicResource FgSecondary}" VerticalAlignment="Center"/>
                                    <ComboBox Name="SetCmbTheme" Width="190" HorizontalAlignment="Right">
                                        <ComboBoxItem Content="Auto" Tag="Auto"/>
                                        <ComboBoxItem Content="Fluent (Dark)" Tag="Fluent"/>
                                        <ComboBoxItem Content="FluentLight (Light)" Tag="FluentLight"/>
                                        <ComboBoxItem Content="Ocean (Blue &amp; Purple)" Tag="BluePurple"/>
                                        <ComboBoxItem Content="Monochrome" Tag="White"/>
                                        <ComboBoxItem Content="Cyber Neon" Tag="Cyber"/>
                                    </ComboBox>
                                </Grid>
                                <Grid Margin="0,4">
                                    <TextBlock Text="Layout Mode:" Foreground="{DynamicResource FgSecondary}" VerticalAlignment="Center"/>
                                    <ComboBox Name="SetCmbLayout" Width="190" HorizontalAlignment="Right">
                                        <ComboBoxItem Content="2 Rows (Stacked)" Tag="Stacked"/>
                                        <ComboBoxItem Content="1 Row (Inline)" Tag="Inline"/>
                                    </ComboBox>
                                </Grid>
                                <Grid Margin="0,4">
                                    <TextBlock Text="Text Size (DPI Scaling):" Foreground="{DynamicResource FgSecondary}" VerticalAlignment="Center"/>
                                    <ComboBox Name="SetCmbSize" Width="190" HorizontalAlignment="Right">
                                        <ComboBoxItem Content="Compact (Small)" Tag="Small"/>
                                        <ComboBoxItem Content="Standard (Default)" Tag="Standard"/>
                                        <ComboBoxItem Content="Large (1440p / 4K)" Tag="Large"/>
                                    </ComboBox>
                                </Grid>
                                <Grid Margin="0,4">
                                    <TextBlock Text="Widget Opacity:" Foreground="{DynamicResource FgSecondary}" VerticalAlignment="Center"/>
                                    <ComboBox Name="SetCmbOpacity" Width="190" HorizontalAlignment="Right">
                                        <ComboBoxItem Content="100% (Solid)" Tag="1.0"/>
                                        <ComboBoxItem Content="85% (Subtle Glass)" Tag="0.85"/>
                                        <ComboBoxItem Content="70% (Translucent)" Tag="0.7"/>
                                        <ComboBoxItem Content="50% (Minimal)" Tag="0.5"/>
                                    </ComboBox>
                                </Grid>
                            </StackPanel>
                        </Border>

                        <Border Style="{StaticResource CardBorder}" Margin="0,0,0,10">
                            <StackPanel>
                                <TextBlock Text="Monitoring, Speed Units &amp; Ping" FontSize="13" FontWeight="SemiBold" Foreground="{DynamicResource FgPrimary}" Margin="0,0,0,8"/>
                                <Grid Margin="0,4">
                                    <TextBlock Text="Refresh Interval:" Foreground="{DynamicResource FgSecondary}" VerticalAlignment="Center"/>
                                    <ComboBox Name="SetCmbRate" Width="190" HorizontalAlignment="Right">
                                        <ComboBoxItem Content="Fast (0.5s)" Tag="500"/>
                                        <ComboBoxItem Content="Normal (1.0s)" Tag="1000"/>
                                        <ComboBoxItem Content="Battery Saver (2.0s)" Tag="2000"/>
                                    </ComboBox>
                                </Grid>
                                <Grid Margin="0,4">
                                    <TextBlock Text="Speed Unit:" Foreground="{DynamicResource FgSecondary}" VerticalAlignment="Center"/>
                                    <ComboBox Name="SetCmbUnit" Width="190" HorizontalAlignment="Right">
                                        <ComboBoxItem Content="Bytes/s (KB/s, MB/s)" Tag="Bytes"/>
                                        <ComboBoxItem Content="Bits/s (Kbps, Mbps)" Tag="Bits"/>
                                    </ComboBox>
                                </Grid>
                                <Grid Margin="0,4">
                                    <TextBlock Text="Ping Target (Gateway / 8.8.8.8 / 1.1.1.1 / Off):" Foreground="{DynamicResource FgSecondary}" VerticalAlignment="Center"/>
                                    <TextBox Name="SetTxtPingTarget" Style="{StaticResource InputBox}" Width="190" HorizontalAlignment="Right"/>
                                </Grid>
                                <CheckBox Name="SetChkHealth" Content="Enable 3-Layer Internet Health Monitor (Gateway, Internet, DNS)" Foreground="{DynamicResource FgPrimary}" Margin="0,6,0,2"/>
                                <CheckBox Name="SetChkLossMon" Content="Enable Rolling Packet Loss Monitoring" Foreground="{DynamicResource FgPrimary}" Margin="0,2,0,2"/>
                            </StackPanel>
                        </Border>

                        <Border Style="{StaticResource CardBorder}" Margin="0,0,0,10">
                            <StackPanel>
                                <TextBlock Text="Taskbar, Multi-Monitor &amp; Startup Behaviour" FontSize="13" FontWeight="SemiBold" Foreground="{DynamicResource FgPrimary}" Margin="0,0,0,8"/>
                                <CheckBox Name="SetChkStartup"    Content="Start NetSpeedTaskbar automatically with Windows" Foreground="{DynamicResource FgPrimary}" Margin="0,2"/>
                                <CheckBox Name="SetChkAutoDock"   Content="Auto-Dock Next to System Tray (tracks Shell_TrayWnd / TrayNotifyWnd)" Foreground="{DynamicResource FgPrimary}" Margin="0,2"/>
                                <CheckBox Name="SetChkLock"       Content="Lock Taskbar Widget Position" Foreground="{DynamicResource FgPrimary}" Margin="0,2"/>
                                <CheckBox Name="SetChkAutoHideFs" Content="Auto-Hide in Fullscreen / Games" Foreground="{DynamicResource FgPrimary}" Margin="0,2"/>
                                <CheckBox Name="SetChkClickThru"  Content="Click-Through Mode (auto-enables System Tray Icon)" Foreground="{DynamicResource FgPrimary}" Margin="0,2"/>
                                <CheckBox Name="SetChkTrayIcon"   Content="Show System Tray Icon" Foreground="{DynamicResource FgPrimary}" Margin="0,2"/>
                                <CheckBox Name="SetChkShowWidget" Content="Show Floating Taskbar Widget" Foreground="{DynamicResource FgPrimary}" Margin="0,2"/>
                                <CheckBox Name="SetChkMiniDash"   Content="Show Floating Mini Dashboard" Foreground="{DynamicResource FgPrimary}" Margin="0,2"/>
                                <CheckBox Name="SetChkSpeedBar"   Content="Show Taskbar Speed Bar (ISP Saturation Fill)" Foreground="{DynamicResource FgPrimary}" Margin="0,2"/>
                                <Grid Margin="20,3,0,3">
                                    <TextBlock Text="ISP Plan Speed for Speed Bar (Mbps):" Foreground="{DynamicResource FgSecondary}" VerticalAlignment="Center"/>
                                    <TextBox Name="SetTxtIspPlan" Style="{StaticResource InputBox}" Width="100" HorizontalAlignment="Right"/>
                                </Grid>
                                <CheckBox Name="SetChkHotkeys"    Content="Enable Global Hotkeys (Ctrl+Alt+N Dashboard, M Mini, D Diagnostics, W Widget)" Foreground="{DynamicResource FgPrimary}" Margin="0,2"/>
                            </StackPanel>
                        </Border>

                        <StackPanel Orientation="Horizontal">
                            <Button Name="BtnSetApply"  Content="Apply Settings"           Style="{StaticResource AccentBtn}" Margin="0,0,8,0"/>
                            <Button Name="BtnSetSnap"   Content="Snap to Primary Taskbar"  Style="{StaticResource FluentBtn}" Margin="0,0,8,0"/>
                            <Button Name="BtnSetReset"  Content="Reset to Factory Defaults" Style="{StaticResource FluentBtn}"/>
                            <TextBlock Name="SetSavedLbl" Text="" FontSize="11" Foreground="#38E1B0" VerticalAlignment="Center" Margin="12,0,0,0"/>
                        </StackPanel>
                    </StackPanel>
                </ScrollViewer>

                <!-- 9. ABOUT PAGE -->
                <ScrollViewer Name="PageAbout" VerticalScrollBarVisibility="Auto" Visibility="Collapsed">
                    <StackPanel>
                        <Border Style="{StaticResource CardBorder}" Margin="0,0,0,12">
                            <StackPanel>
                                <TextBlock Text="NetSpeedTaskbar" FontSize="22" FontWeight="SemiBold" Foreground="{DynamicResource FgPrimary}"/>
                                <TextBlock Text="Lightweight Native Windows 11 Network Speed and Diagnostics Monitor" FontSize="12" Foreground="#38E1B0" Margin="0,3,0,10"/>
                                <TextBlock Name="AbVersion"   Text="Version: 2.0.0" FontSize="11.5" Foreground="{DynamicResource FgPrimary}" Margin="0,2"/>
                                <TextBlock Name="AbPublisher" Text="Publisher: Emmanuel Kgaphola" FontSize="11.5" Foreground="{DynamicResource FgSecondary}" Margin="0,2"/>
                                <TextBlock Text="Copyright: Copyright (c) 2026 Emmanuel Kgaphola" FontSize="11.5" Foreground="{DynamicResource FgSecondary}" Margin="0,2"/>
                                <TextBlock Text="Licence: MIT License (Open Source)" FontSize="11.5" Foreground="{DynamicResource FgSecondary}" Margin="0,2"/>
                                <TextBlock Text="Updates: Manual releases published via GitHub (https://github.com/Kgaphola45/NetSpeed)" FontSize="11.5" Foreground="{DynamicResource FgSecondary}" Margin="0,2"/>
                                <TextBlock Name="AbConfigDir" Text="Config Path: %APPDATA%\NetSpeedTaskbar" FontSize="11" Foreground="{DynamicResource FgMuted}" Margin="0,8,0,0"/>
                            </StackPanel>
                        </Border>
                        <StackPanel Orientation="Horizontal">
                            <Button Name="BtnAbOpenCfg" Content="Open Config Folder" Style="{StaticResource FluentBtn}" Margin="0,0,8,0"/>
                            <Button Name="BtnAbGitHub"  Content="Open Project Repository" Style="{StaticResource FluentBtn}"/>
                        </StackPanel>
                    </StackPanel>
                </ScrollViewer>
            </Grid>
        </Grid>
    </Grid>
</Window>
"@

    $uReader = [System.Xml.XmlReader]::Create([System.IO.StringReader]::new($unifiedXaml))
    $uWin = [System.Windows.Markup.XamlReader]::Load($uReader)
    $script:dashWindow = $uWin

    $script:dashCtx = @{
        Win              = $uWin
        ActivePage       = $targetPage
        TrafficTab       = 'Monthly'
        ConnFilter       = 'Established'
        EventFilter      = 'All'
        DiagActiveTitle  = 'Network Diagnostics'
        # Nav buttons
        NavMap           = @{
            Overview    = $uWin.FindName('NavOverview')
            Diagnostics = $uWin.FindName('NavDiagnostics')
            Traffic     = $uWin.FindName('NavTraffic')
            Connections = $uWin.FindName('NavConnections')
            Adapters    = $uWin.FindName('NavAdapters')
            Devices     = $uWin.FindName('NavDevices')
            Events      = $uWin.FindName('NavEvents')
            Alerts      = $uWin.FindName('NavAlerts')
            Settings    = $uWin.FindName('NavSettings')
            About       = $uWin.FindName('NavAbout')
        }
        PageMap          = @{
            Overview    = $uWin.FindName('PageOverview')
            Diagnostics = $uWin.FindName('PageDiagnostics')
            Traffic     = $uWin.FindName('PageTraffic')
            Connections = $uWin.FindName('PageConnections')
            Adapters    = $uWin.FindName('PageAdapters')
            Devices     = $uWin.FindName('PageDevices')
            Events      = $uWin.FindName('PageEvents')
            Alerts      = $uWin.FindName('PageAlerts')
            Settings    = $uWin.FindName('PageSettings')
            About       = $uWin.FindName('PageAbout')
        }
        # Header / Sidebar
        SidebarCol            = $uWin.FindName('SidebarCol')
        BtnSidebarToggle      = $uWin.FindName('BtnSidebarToggle')
        SideBrandPanel        = $uWin.FindName('SideBrandPanel')
        SideFooterCard        = $uWin.FindName('SideFooterCard')
        SideFooterExpanded    = $uWin.FindName('SideFooterExpanded')
        SideFooterCompactIcon = $uWin.FindName('SideFooterCompactIcon')
        SideFooterDot         = $uWin.FindName('SideFooterDot')
        SideAdapterLbl        = $uWin.FindName('SideAdapterLbl')
        SideSpeedLbl          = $uWin.FindName('SideSpeedLbl')
        NavGroupLabels        = @($uWin.FindName('NavGrpMonitor'), $uWin.FindName('NavGrpNetwork'), $uWin.FindName('NavGrpSystem'))
        NavTextLabels         = @(
            $uWin.FindName('NavLblOverview'), $uWin.FindName('NavLblDiagnostics'), $uWin.FindName('NavLblTraffic'),
            $uWin.FindName('NavLblConnections'), $uWin.FindName('NavLblAdapters'), $uWin.FindName('NavLblDevices'),
            $uWin.FindName('NavLblEvents'), $uWin.FindName('NavLblAlerts'), $uWin.FindName('NavLblSettings'), $uWin.FindName('NavLblAbout')
        )
        HdrPageTitle          = $uWin.FindName('HdrPageTitle')
        HdrPageSubtitle       = $uWin.FindName('HdrPageSubtitle')
        HdrStatusPill         = $uWin.FindName('HdrStatusPill')
        HdrStatusDot          = $uWin.FindName('HdrStatusDot')
        HdrStatusText         = $uWin.FindName('HdrStatusText')
        BtnThemeToggle        = $uWin.FindName('BtnThemeToggle')
        PageHostGrid          = $uWin.FindName('PageHostGrid')
        PageHostTransform     = $uWin.FindName('PageHostTransform')
        IsDarkResolved        = $true
        MicaActive            = $false
        # Overview
        OvDown                = $uWin.FindName('OvDown'); OvUp = $uWin.FindName('OvUp')
        OvToday               = $uWin.FindName('OvToday'); OvMonth = $uWin.FindName('OvMonth')
        OvPing                = $uWin.FindName('OvPing'); OvLoss = $uWin.FindName('OvLoss')
        OvPingDot             = $uWin.FindName('OvPingDot'); OvQualDot = $uWin.FindName('OvQualDot')
        OvQuality             = $uWin.FindName('OvQuality'); OvAdapter = $uWin.FindName('OvAdapter')
        OvSparkDown           = $uWin.FindName('OvSparkDown'); OvSparkUp = $uWin.FindName('OvSparkUp')
        OvSparkPing           = $uWin.FindName('OvSparkPing'); OvSparkQual = $uWin.FindName('OvSparkQual')
        OvSparkDownCanvas     = $uWin.FindName('OvSparkDownCanvas'); OvSparkUpCanvas = $uWin.FindName('OvSparkUpCanvas')
        OvSparkPingCanvas     = $uWin.FindName('OvSparkPingCanvas'); OvSparkQualCanvas = $uWin.FindName('OvSparkQualCanvas')
        OvGraphScale          = $uWin.FindName('OvGraphScale'); OvBwCanvas = $uWin.FindName('OvBwCanvas')
        OvBwDownArea          = $uWin.FindName('OvBwDownArea'); OvBwUpArea = $uWin.FindName('OvBwUpArea')
        OvBwDownLine          = $uWin.FindName('OvBwDownLine'); OvBwUpLine = $uWin.FindName('OvBwUpLine')
        OvYTop                = $uWin.FindName('OvYTop'); OvYMid = $uWin.FindName('OvYMid'); OvYBot = $uWin.FindName('OvYBot')
        BtnRange1m            = $uWin.FindName('BtnRange1m'); BtnRange5m = $uWin.FindName('BtnRange5m'); BtnRange1h = $uWin.FindName('BtnRange1h')
        OvCrosshairLine       = $uWin.FindName('OvCrosshairLine'); OvCrosshairDotD = $uWin.FindName('OvCrosshairDotD'); OvCrosshairDotU = $uWin.FindName('OvCrosshairDotU')
        OvGraphTip            = $uWin.FindName('OvGraphTip'); OvGraphTipTime = $uWin.FindName('OvGraphTipTime')
        OvGraphTipDown        = $uWin.FindName('OvGraphTipDown'); OvGraphTipUp = $uWin.FindName('OvGraphTipUp')
        GraphRangeSec         = 60
        GraphRenderedSamples  = @()
        GraphMaxY             = 10240.0
        OvHlthGwDot           = $uWin.FindName('OvHlthGwDot');  OvHlthGwMs  = $uWin.FindName('OvHlthGwMs')
        OvHlthNetDot          = $uWin.FindName('OvHlthNetDot'); OvHlthNetMs = $uWin.FindName('OvHlthNetMs')
        OvHlthDnsDot          = $uWin.FindName('OvHlthDnsDot'); OvHlthDnsMs = $uWin.FindName('OvHlthDnsMs')
        OvConnName            = $uWin.FindName('OvConnName'); OvConnLink = $uWin.FindName('OvConnLink'); OvConnIp = $uWin.FindName('OvConnIp')
        OvCapPct              = $uWin.FindName('OvCapPct'); OvCapBar = $uWin.FindName('OvCapBar'); OvCapDetail = $uWin.FindName('OvCapDetail'); OvCapSub = $uWin.FindName('OvCapSub')
        OvTopAppsPanel        = $uWin.FindName('OvTopAppsPanel')
        # Diagnostics
        TxtTraceTarget   = $uWin.FindName('TxtTraceTarget')
        BtnDiagCancel    = $uWin.FindName('BtnDiagCancel')
        DiagStatusLbl    = $uWin.FindName('DiagStatusLbl')
        DiagProgress     = $uWin.FindName('DiagProgress')
        DiagResultsPanel = $uWin.FindName('DiagResultsPanel')
        # Traffic
        TrTodayVal       = $uWin.FindName('TrTodayVal'); TrTodaySub = $uWin.FindName('TrTodaySub')
        TrMonthVal       = $uWin.FindName('TrMonthVal'); TrMonthSub = $uWin.FindName('TrMonthSub')
        TrCapVal         = $uWin.FindName('TrCapVal');   TrCapBar   = $uWin.FindName('TrCapBar')
        BtnTrMonth       = $uWin.FindName('BtnTrMonth'); BtnTrToday = $uWin.FindName('BtnTrToday'); BtnTrDays = $uWin.FindName('BtnTrDays')
        TxtTrSearch      = $uWin.FindName('TxtTrSearch'); TrListPanel = $uWin.FindName('TrListPanel')
        # Connections
        BtnConnEstab     = $uWin.FindName('BtnConnEstab'); BtnConnAll = $uWin.FindName('BtnConnAll')
        TxtConnSearch    = $uWin.FindName('TxtConnSearch'); ConnCountLbl = $uWin.FindName('ConnCountLbl'); ConnListPanel = $uWin.FindName('ConnListPanel')
        # Adapters
        AdpActivePanel   = $uWin.FindName('AdpActivePanel'); AdpListPanel = $uWin.FindName('AdpListPanel'); BtnAdpPubIp = $uWin.FindName('BtnAdpPubIp')
        # Devices
        TxtDevSearch     = $uWin.FindName('TxtDevSearch'); DevCountLbl = $uWin.FindName('DevCountLbl'); DevStatusLbl = $uWin.FindName('DevStatusLbl')
        DevListPanel     = $uWin.FindName('DevListPanel'); BtnDevVendor = $uWin.FindName('BtnDevVendor')
        # Events
        BtnEvAll         = $uWin.FindName('BtnEvAll'); BtnEvErr = $uWin.FindName('BtnEvErr'); BtnEvWarn = $uWin.FindName('BtnEvWarn'); BtnEvInfo = $uWin.FindName('BtnEvInfo')
        EvListPanel      = $uWin.FindName('EvListPanel')
        # Alerts
        AlChkPing        = $uWin.FindName('AlChkPing'); AlTxtPing = $uWin.FindName('AlTxtPing')
        AlChkLoss        = $uWin.FindName('AlChkLoss'); AlTxtLoss = $uWin.FindName('AlTxtLoss')
        AlChkSpeed       = $uWin.FindName('AlChkSpeed'); AlTxtSpeed = $uWin.FindName('AlTxtSpeed'); AlChkSpeedAct = $uWin.FindName('AlChkSpeedAct')
        AlChkDisc        = $uWin.FindName('AlChkDisc'); AlTxtDisc = $uWin.FindName('AlTxtDisc')
        AlChkHealth      = $uWin.FindName('AlChkHealth'); AlTxtCool = $uWin.FindName('AlTxtCool')
        AlTxtCap         = $uWin.FindName('AlTxtCap'); AlCmbCapPeriod = $uWin.FindName('AlCmbCapPeriod'); AlSavedLbl = $uWin.FindName('AlSavedLbl')
        # Settings
        SetCmbTheme      = $uWin.FindName('SetCmbTheme'); SetCmbLayout = $uWin.FindName('SetCmbLayout')
        SetCmbSize       = $uWin.FindName('SetCmbSize'); SetCmbOpacity = $uWin.FindName('SetCmbOpacity')
        SetCmbRate       = $uWin.FindName('SetCmbRate'); SetCmbUnit = $uWin.FindName('SetCmbUnit')
        SetTxtPingTarget = $uWin.FindName('SetTxtPingTarget'); SetChkHealth = $uWin.FindName('SetChkHealth'); SetChkLossMon = $uWin.FindName('SetChkLossMon')
        SetChkStartup    = $uWin.FindName('SetChkStartup'); SetChkAutoDock = $uWin.FindName('SetChkAutoDock'); SetChkLock = $uWin.FindName('SetChkLock')
        SetChkAutoHideFs = $uWin.FindName('SetChkAutoHideFs'); SetChkClickThru = $uWin.FindName('SetChkClickThru')
        SetChkTrayIcon   = $uWin.FindName('SetChkTrayIcon'); SetChkShowWidget = $uWin.FindName('SetChkShowWidget'); SetChkMiniDash = $uWin.FindName('SetChkMiniDash')
        SetChkSpeedBar   = $uWin.FindName('SetChkSpeedBar'); SetTxtIspPlan    = $uWin.FindName('SetTxtIspPlan');    SetChkHotkeys  = $uWin.FindName('SetChkHotkeys')
        SetSavedLbl      = $uWin.FindName('SetSavedLbl')
        # About
        AbConfigDir      = $uWin.FindName('AbConfigDir')
    }

    $script:dashCtx.AbConfigDir.Text = "Config Path: $configDir"

    # Restore saved window geometry safely within virtual screen bounds
    try {
        if ($script:Config.DashboardWidth  -ge 900) { $uWin.Width  = [double]$script:Config.DashboardWidth }
        if ($script:Config.DashboardHeight -ge 600) { $uWin.Height = [double]$script:Config.DashboardHeight }
        $vL = [System.Windows.SystemParameters]::VirtualScreenLeft
        $vT = [System.Windows.SystemParameters]::VirtualScreenTop
        $vW = [System.Windows.SystemParameters]::VirtualScreenWidth
        $vH = [System.Windows.SystemParameters]::VirtualScreenHeight
        if ([double]$script:Config.DashboardLeft -ge ($vL - 40) -and [double]$script:Config.DashboardLeft -le ($vL + $vW - 120) -and
            [double]$script:Config.DashboardTop  -ge ($vT - 10) -and [double]$script:Config.DashboardTop  -le ($vT + $vH - 120)) {
            $uWin.WindowStartupLocation = [System.Windows.WindowStartupLocation]::Manual
            $uWin.Left = [double]$script:Config.DashboardLeft
            $uWin.Top  = [double]$script:Config.DashboardTop
        }
    } catch { }

    # Apply DWM Mica + Dark/Light titlebar immediately when HWND is created
    $uWin.Add_SourceInitialized({
        Apply-UnifiedTheme $script:Config.DashboardTheme
    })

    # Sidebar collapse helper
    $script:dashApplySidebarAct = {
        param([bool]$collapsed)
        $ctx = $script:dashCtx; if (-not $ctx) { return }
        $ctx.SidebarCol.Width = New-Object System.Windows.GridLength($(if ($collapsed) { 56 } else { 224 }))
        $vis = if ($collapsed) { [System.Windows.Visibility]::Collapsed } else { [System.Windows.Visibility]::Visible }
        $ctx.SideBrandPanel.Visibility = $vis
        foreach ($gl in $ctx.NavGroupLabels) { if ($gl) { $gl.Visibility = $vis } }
        foreach ($nl in $ctx.NavTextLabels)  { if ($nl) { $nl.Visibility = $vis } }
        $ctx.SideFooterExpanded.Visibility    = $vis
        $ctx.SideFooterCompactIcon.Visibility = if ($collapsed) { [System.Windows.Visibility]::Visible } else { [System.Windows.Visibility]::Collapsed }
    }
    & $script:dashApplySidebarAct ([bool]$script:Config.SidebarCollapsed)

    Apply-UnifiedTheme $script:Config.DashboardTheme

    # Populate Alerts & Settings controls from current config
    $script:dashPopulateFormsAct = {
        $ctx = $script:dashCtx; if (-not $ctx) { return }
        $ctx.AlChkPing.IsChecked     = [bool]$script:Config.AlertPingEnabled
        $ctx.AlTxtPing.Text          = [string]$script:Config.AlertPingThresholdMs
        $ctx.AlChkLoss.IsChecked     = [bool]$script:Config.AlertLossEnabled
        $ctx.AlTxtLoss.Text          = [string]$script:Config.AlertLossThresholdPct
        $ctx.AlChkSpeed.IsChecked    = [bool]$script:Config.AlertLowSpeedEnabled
        $ctx.AlTxtSpeed.Text         = [string]$script:Config.AlertLowSpeedThresholdMbps
        $ctx.AlChkSpeedAct.IsChecked = [bool]$script:Config.AlertLowSpeedActiveOnly
        $ctx.AlChkDisc.IsChecked     = [bool]$script:Config.AlertDisconnectEnabled
        $ctx.AlTxtDisc.Text          = [string]$script:Config.AlertDisconnectSeconds
        $ctx.AlChkHealth.IsChecked   = [bool]$script:Config.HealthAlertEnabled
        $ctx.AlTxtCool.Text          = [string]$script:Config.AlertCooldownSeconds
        $ctx.AlTxtCap.Text           = if ($script:Config.DataCapValue -gt 0) { "$($script:Config.DataCapValue) $($script:Config.DataCapUnit)" } else { '0' }
        $ctx.AlCmbCapPeriod.SelectedIndex = if ($script:Config.DataCapPeriod -eq 'Daily') { 1 } else { 0 }

        foreach ($ci in $ctx.SetCmbTheme.Items)   { if ($ci.Tag -eq $script:Config.Theme) { $ctx.SetCmbTheme.SelectedItem = $ci; break } }
        foreach ($ci in $ctx.SetCmbLayout.Items)  { if ($ci.Tag -eq $script:Config.Layout) { $ctx.SetCmbLayout.SelectedItem = $ci; break } }
        foreach ($ci in $ctx.SetCmbSize.Items)    { if ($ci.Tag -eq $script:Config.FontSizePreset) { $ctx.SetCmbSize.SelectedItem = $ci; break } }
        foreach ($ci in $ctx.SetCmbOpacity.Items) { if ([Math]::Abs([double]$ci.Tag - [double]$script:Config.Opacity) -lt 0.05) { $ctx.SetCmbOpacity.SelectedItem = $ci; break } }
        foreach ($ci in $ctx.SetCmbRate.Items)    { if ([int]$ci.Tag -eq [int]$script:Config.IntervalMs) { $ctx.SetCmbRate.SelectedItem = $ci; break } }
        foreach ($ci in $ctx.SetCmbUnit.Items)    { if ($ci.Tag -eq $script:Config.SpeedUnit) { $ctx.SetCmbUnit.SelectedItem = $ci; break } }
        $ctx.SetTxtPingTarget.Text       = [string]$script:Config.PingTarget
        $ctx.SetChkHealth.IsChecked      = [bool]$script:Config.HealthMonitorEnabled
        $ctx.SetChkLossMon.IsChecked     = [bool]$script:Config.PacketLossMonitoringEnabled
        $ctx.SetChkStartup.IsChecked     = Test-StartupEnabled
        $ctx.SetChkAutoDock.IsChecked    = [bool]$script:Config.AutoDockToTray
        $ctx.SetChkLock.IsChecked        = [bool]$script:Config.Locked
        $ctx.SetChkAutoHideFs.IsChecked  = [bool]$script:Config.AutoHideFullscreen
        $ctx.SetChkClickThru.IsChecked   = [bool]$script:Config.ClickThrough
        $ctx.SetChkTrayIcon.IsChecked    = [bool]$script:Config.ShowTrayIcon
        $ctx.SetChkShowWidget.IsChecked  = [bool]$script:Config.ShowTaskbarWidget
        $ctx.SetChkMiniDash.IsChecked    = [bool]$script:Config.ShowMiniDashboard
        $ctx.SetChkSpeedBar.IsChecked    = [bool]$script:Config.ShowSpeedBar
        $ctx.SetTxtIspPlan.Text          = [string]$script:Config.IspPlanMbps
        $ctx.SetChkHotkeys.IsChecked     = [bool]$script:Config.GlobalHotkeysEnabled
    }

    # Main Refresh Controller (consumes existing monitoring state; zero duplicate polling!)
    $script:dashRefreshAct = {
        param([bool]$forceStatic = $false)
        $ctx = $script:dashCtx
        if (-not $ctx -or -not $ctx.Win -or -not $ctx.Win.IsLoaded) { return }

        $aD = [char]0x2193; $aU = [char]0x2191
        $downTxt = "$($valDownStacked.Text)$($unitDownStacked.Text)"
        $upTxt   = "$($valUpStacked.Text)$($unitUpStacked.Text)"
        $adpTxt  = if ($tipAdapterName) { [string]$tipAdapterName.Text } else { 'Checking...' }
        $qObj    = $script:currentQuality

        $ctx.SideAdapterLbl.Text = $adpTxt
        $ctx.SideSpeedLbl.Text   = "$aD $downTxt   $aU $upTxt"
        $pingStr = if ($qObj -and $qObj.LatencyMs -ge 0) { "$($qObj.LatencyMs) ms" } else { '-- ms' }
        $qStr    = if ($qObj) { "$($qObj.Score)/100 ($($qObj.Label))" } else { '--' }
        $ctx.SideFooterCard.ToolTip = "$adpTxt`n$aD $downTxt  |  $aU $upTxt`nPing: $pingStr  |  Quality: $qStr"

        $isDark = [bool]$ctx.IsDarkResolved
        $fgMain = $ctx.Win.Resources['FgPrimary']
        $fgSub  = $ctx.Win.Resources['FgSecondary']
        $rowBg  = $ctx.Win.Resources['BgCardAlt']
        $bMint  = $ctx.Win.Resources['StatusMint']
        $bAmber = $ctx.Win.Resources['StatusAmber']
        $bRed   = $ctx.Win.Resources['StatusRed']

        # Header Status Chip & Sidebar Dot (semantic status colors only)
        if ($script:Config.HealthMonitorEnabled -and $script:healthData) {
            $ctx.HdrStatusText.Text = $script:healthData.ShortStatus
            $stBrush = if ($script:healthData.OverallState -eq 'Healthy') { $bMint } elseif ($script:healthData.OverallState -eq 'Warn') { $bAmber } else { $bRed }
            $stHex   = if ($script:healthData.OverallState -eq 'Healthy') { '#1F38E1B0' } elseif ($script:healthData.OverallState -eq 'Warn') { '#24FFA447' } else { '#26FF6B7A' }
            $ctx.HdrStatusText.Foreground          = $stBrush
            $ctx.HdrStatusDot.Fill                 = $stBrush
            $ctx.HdrStatusPill.BorderBrush         = $stBrush
            $ctx.HdrStatusPill.Background          = $brushConverter.ConvertFromString($stHex)
            $ctx.SideFooterDot.Fill                = $stBrush
            $ctx.SideFooterCompactIcon.Foreground  = $stBrush
        }

        $pg = $ctx.ActivePage

        if ($pg -eq 'Overview') {
            $tToday = $script:Config.DailyRxBytes + $script:Config.DailyTxBytes
            $tMonth = $script:Config.MonthlyRxBytes + $script:Config.MonthlyTxBytes
            $ctx.OvDown.Text    = $downTxt
            $ctx.OvUp.Text      = $upTxt
            $ctx.OvToday.Text   = "Today: $(Format-DataSize $tToday)"
            $ctx.OvMonth.Text   = "Month: $(Format-DataSize $tMonth)"
            $ctx.OvPing.Text    = $pingStr
            $ctx.OvLoss.Text    = if ($qObj) { ("Loss: {0:0.#}%  |  Jitter: {1} ms" -f $qObj.LossPct, $(if ($qObj.JitterMs -ge 0) { $qObj.JitterMs } else { '--' })) } else { 'Loss: --' }
            $ctx.OvQuality.Text = if ($qObj) { "$($qObj.Score)/100" } else { '--/100' }
            $ctx.OvAdapter.Text = $adpTxt

            # KPI semantic status dots
            if ($qObj) {
                $ctx.OvPingDot.Fill = if ($qObj.LatencyMs -lt 0 -or $qObj.LossPct -ge 5) { $bRed } elseif ($qObj.LatencyMs -ge 100 -or $qObj.LossPct -ge 1) { $bAmber } else { $bMint }
                $ctx.OvQualDot.Fill = if ($qObj.Score -ge 80) { $bMint } elseif ($qObj.Score -ge 50) { $bAmber } else { $bRed }
            }

            # Mini KPI Sparklines (last 30 samples)
            $allHist = $script:analyticsHistory
            $spCnt   = [Math]::Min(30, $allHist.Count)
            if ($spCnt -ge 2) {
                $spStart = $allHist.Count - $spCnt
                $maxD = 10240.0; $maxU = 10240.0; $maxP = 50.0
                for ($i = $spStart; $i -lt $allHist.Count; $i++) {
                    if ($allHist[$i].DownBps   -gt $maxD) { $maxD = $allHist[$i].DownBps }
                    if ($allHist[$i].UpBps     -gt $maxU) { $maxU = $allHist[$i].UpBps }
                    if ($allHist[$i].LatencyMs -gt $maxP) { $maxP = [double]$allHist[$i].LatencyMs }
                }
                $spW = if ($ctx.OvSparkDownCanvas.ActualWidth -gt 20) { $ctx.OvSparkDownCanvas.ActualWidth } else { 150.0 }
                $spH = 20.0
                $pSD = New-Object System.Windows.Media.PointCollection; $pSU = New-Object System.Windows.Media.PointCollection
                $pSP = New-Object System.Windows.Media.PointCollection; $pSQ = New-Object System.Windows.Media.PointCollection
                for ($k = 0; $k -lt $spCnt; $k++) {
                    $pt = $allHist[$spStart + $k]
                    $sx = ($k / [Math]::Max(1, $spCnt - 1)) * $spW
                    $pSD.Add((New-Object System.Windows.Point($sx, [Math]::Max(1.0, $spH - ($pt.DownBps / $maxD) * ($spH - 2.0)))))
                    $pSU.Add((New-Object System.Windows.Point($sx, [Math]::Max(1.0, $spH - ($pt.UpBps   / $maxU) * ($spH - 2.0)))))
                    $pv = if ($pt.LatencyMs -ge 0) { [double]$pt.LatencyMs } else { 0.0 }
                    $pSP.Add((New-Object System.Windows.Point($sx, [Math]::Max(1.0, $spH - ($pv / $maxP) * ($spH - 2.0)))))
                    $qv = [Math]::Max(0.0, [Math]::Min(100.0, [double]$pt.QualityScore))
                    $pSQ.Add((New-Object System.Windows.Point($sx, [Math]::Max(1.0, $spH - ($qv / 100.0) * ($spH - 2.0)))))
                }
                $ctx.OvSparkDown.Points = $pSD; $ctx.OvSparkUp.Points = $pSU
                $ctx.OvSparkPing.Points = $pSP; $ctx.OvSparkQual.Points = $pSQ
            }

            # Real-time bandwidth graph (1m / 5m / 1h window with clean downsampling)
            $rangeSec = if ($ctx.GraphRangeSec -gt 0) { [int]$ctx.GraphRangeSec } else { 60 }
            $cutoff   = [DateTime]::Now.AddSeconds(-$rangeSec)
            $windowed = New-Object 'System.Collections.Generic.List[PSCustomObject]'
            foreach ($pt in $allHist) { if ($pt.Time -ge $cutoff) { $windowed.Add($pt) } }
            if ($windowed.Count -lt 2 -and $allHist.Count -ge 2) {
                $take = [Math]::Min($allHist.Count, 60)
                for ($i = $allHist.Count - $take; $i -lt $allHist.Count; $i++) { $windowed.Add($allHist[$i]) }
            }
            # Downsample to <= 160 points so 1h graph stays crisp & low-CPU
            $plot = New-Object 'System.Collections.Generic.List[PSCustomObject]'
            if ($windowed.Count -gt 160) {
                $step = $windowed.Count / 160.0
                for ($k = 0; $k -lt 160; $k++) { $plot.Add($windowed[[int][Math]::Min($windowed.Count - 1, [Math]::Floor($k * $step))]) }
            } else {
                foreach ($pt in $windowed) { $plot.Add($pt) }
            }

            $cnt = $plot.Count
            $w = if ($ctx.OvBwCanvas.ActualWidth -gt 20)  { $ctx.OvBwCanvas.ActualWidth }  else { 660.0 }
            $h = if ($ctx.OvBwCanvas.ActualHeight -gt 20) { $ctx.OvBwCanvas.ActualHeight } else { 172.0 }
            $maxY = 10240.0
            foreach ($pt in $plot) { if ($pt.DownBps -gt $maxY) { $maxY = $pt.DownBps }; if ($pt.UpBps -gt $maxY) { $maxY = $pt.UpBps } }
            $maxY = $maxY * 1.15
            $fmTop = Format-Speed $maxY
            $fmMid = Format-Speed ($maxY * 0.5)
            $ctx.OvGraphScale.Text = "Peak: $($fmTop.Val)$($fmTop.Unit)"
            $ctx.OvYTop.Text       = "$($fmTop.Val)$($fmTop.Unit)"
            $ctx.OvYMid.Text       = "$($fmMid.Val)$($fmMid.Unit)"
            $ctx.GraphRenderedSamples = @($plot)
            $ctx.GraphMaxY            = $maxY

            # Style active range chip
            $accBrush = $ctx.Win.Resources['AccentBrush']; $accTint = $ctx.Win.Resources['AccentTint']; $bdSub = $ctx.Win.Resources['BdSubtle']
            foreach ($rc in @(@($ctx.BtnRange1m, 60), @($ctx.BtnRange5m, 300), @($ctx.BtnRange1h, 3600))) {
                $isSel = ($rangeSec -eq $rc[1])
                $rc[0].Background  = if ($isSel) { $accTint } else { [System.Windows.Media.Brushes]::Transparent }
                $rc[0].BorderBrush = if ($isSel) { $accBrush } else { $bdSub }
                $rc[0].Foreground  = if ($isSel) { $accBrush } else { $fgSub }
            }

            if ($cnt -ge 2) {
                $pD = New-Object System.Windows.Media.PointCollection; $pU = New-Object System.Windows.Media.PointCollection
                $aDA = New-Object System.Windows.Media.PointCollection; $aUA = New-Object System.Windows.Media.PointCollection
                $aDA.Add((New-Object System.Windows.Point(0, $h))); $aUA.Add((New-Object System.Windows.Point(0, $h)))
                for ($i = 0; $i -lt $cnt; $i++) {
                    $x  = ($i / [Math]::Max(1, $cnt - 1)) * $w
                    $yD = [Math]::Max(3.0, $h - (($plot[$i].DownBps / $maxY) * ($h - 6.0)) - 2.0)
                    $yU = [Math]::Max(3.0, $h - (($plot[$i].UpBps   / $maxY) * ($h - 6.0)) - 2.0)
                    $pD.Add((New-Object System.Windows.Point($x, $yD))); $pU.Add((New-Object System.Windows.Point($x, $yU)))
                    $aDA.Add((New-Object System.Windows.Point($x, $yD))); $aUA.Add((New-Object System.Windows.Point($x, $yU)))
                }
                $aDA.Add((New-Object System.Windows.Point($w, $h))); $aUA.Add((New-Object System.Windows.Point($w, $h)))
                $ctx.OvBwDownLine.Points = $pD; $ctx.OvBwUpLine.Points = $pU
                $ctx.OvBwDownArea.Points = $aDA; $ctx.OvBwUpArea.Points = $aUA
            }

            # Lower Card A: 3-Layer Health
            if ($script:healthData) {
                $hd = $script:healthData
                $ctx.OvHlthGwDot.Fill  = if ($hd.Gateway.Ok)  { $bMint } else { $bRed }
                $ctx.OvHlthGwMs.Text   = if ($hd.Gateway.Ok  -and $hd.Gateway.Ms  -ge 0) { "$($hd.Gateway.Ms) ms" }  else { 'Failed' }
                $ctx.OvHlthNetDot.Fill = if ($hd.Internet.Ok) { $bMint } else { $bRed }
                $ctx.OvHlthNetMs.Text  = if ($hd.Internet.Ok -and $hd.Internet.Ms -ge 0) { "$($hd.Internet.Ms) ms" } else { 'Failed' }
                $ctx.OvHlthDnsDot.Fill = if ($hd.Dns.Ok)      { $bMint } else { $bRed }
                $ctx.OvHlthDnsMs.Text  = if ($hd.Dns.Ok      -and $hd.Dns.Ms      -ge 0) { "$($hd.Dns.Ms) ms" }      else { 'Failed' }
            }

            # Lower Card B: Active Connection / Wi-Fi & Card C: Data Cap (refresh every 3s or on page switch)
            if ($forceStatic -or ($script:tickCounter % 3 -eq 0)) {
                $actIfs = @(Get-TargetInterfaces)
                if ($actIfs.Count -gt 0) {
                    $ifc = $actIfs[0]; $cat = Get-AdapterCategory $ifc
                    $ctx.OvConnName.Text = "$($ifc.Name) ($cat)"
                    if ($ifc.NetworkInterfaceType -eq 'Wireless80211') {
                        $wDet = Get-CachedWifiDetails $ifc.Id
                        $ctx.OvConnLink.Text = if ($wDet -and $wDet.Connected) { "$($wDet.Ssid) ($($wDet.SignalQuality)%)" } else { 'Wi-Fi' }
                    } else {
                        $ctx.OvConnLink.Text = if ($ifc.Speed -gt 0) { "$([int]($ifc.Speed / 1000000)) Mbps" } else { 'Connected' }
                    }
                    try {
                        $u4 = $ifc.GetIPProperties().UnicastAddresses | Where-Object { $_.Address.AddressFamily -eq [System.Net.Sockets.AddressFamily]::InterNetwork } | Select-Object -First 1
                        $ctx.OvConnIp.Text = if ($u4) { $u4.Address.ToString() } else { '--' }
                    } catch { $ctx.OvConnIp.Text = '--' }
                } else {
                    $ctx.OvConnName.Text = 'Disconnected'; $ctx.OvConnLink.Text = '--'; $ctx.OvConnIp.Text = '--'
                }

                # Lower Card C: Data Cap
                $capB = Get-DataCapBytes
                $ctx.OvCapSub.Text = "Today: $(Format-DataSize $tToday)  |  Month: $(Format-DataSize $tMonth)"
                if ($capB -gt 0) {
                    $usedB  = if ($script:Config.DataCapPeriod -eq 'Daily') { $tToday } else { $tMonth }
                    $pctRaw = ($usedB / $capB) * 100.0
                    $pctCl  = [Math]::Min(100.0, $pctRaw)
                    $capCol = if ($pctRaw -ge 90.0) { $bRed } elseif ($pctRaw -ge 75.0) { $bAmber } else { $bMint }
                    $ctx.OvCapPct.Text        = ("{0:0.0}%" -f $pctRaw)
                    $ctx.OvCapPct.Foreground  = $capCol
                    $ctx.OvCapBar.Value       = $pctCl
                    $ctx.OvCapBar.Foreground  = $capCol
                    $ctx.OvCapDetail.Text     = "$(Format-DataSize $usedB) of $(Get-DataCapDisplay) ($($script:Config.DataCapPeriod))"
                } else {
                    $ctx.OvCapPct.Text        = 'Unlimited'
                    $ctx.OvCapPct.Foreground  = $bMint
                    $ctx.OvCapBar.Value       = 0
                    $ctx.OvCapDetail.Text     = 'No data cap configured'
                }

                # Top Applications (app icon + proportional mint/amber bars + right-aligned tabular numbers)
                $ctx.OvTopAppsPanel.Children.Clear()
                $topApps = @(Get-AppUsageSortedList $script:AppUsage.Monthly 'Total' | Select-Object -First 5)
                if ($topApps.Count -eq 0) {
                    $tb = New-Object System.Windows.Controls.TextBlock; $tb.Text = 'Collecting per-app usage data...'; $tb.Foreground = $fgSub; $tb.FontSize = 11.5
                    $ctx.OvTopAppsPanel.Children.Add($tb) | Out-Null
                } else {
                    $maxAppBytes = [Math]::Max(1.0, [double]$topApps[0].Total)
                    $barMint = $brushConverter.ConvertFromString($(if ($isDark) { '#2838E1B0' } else { '#280F8A64' }))
                    $barAmb  = $brushConverter.ConvertFromString($(if ($isDark) { '#28FFA447' } else { '#28C66A00' }))
                    foreach ($ap in $topApps) {
                        $rowWrap = New-Object System.Windows.Controls.Border
                        $rowWrap.Background = $rowBg; $rowWrap.CornerRadius = New-Object System.Windows.CornerRadius(4)
                        $rowWrap.Margin = New-Object System.Windows.Thickness(0, 2, 0, 2); $rowWrap.ClipToBounds = $true

                        $outerGrid = New-Object System.Windows.Controls.Grid
                        # Proportional stacked background bar (download mint + upload amber)
                        $barGrid = New-Object System.Windows.Controls.Grid; $barGrid.IsHitTestVisible = $false
                        $rxShare = [Math]::Max(0.0, ($ap.Rx / $maxAppBytes))
                        $txShare = [Math]::Max(0.0, ($ap.Tx / $maxAppBytes))
                        $remShare = [Math]::Max(0.0, 1.0 - ($rxShare + $txShare))
                        $colRx  = New-Object System.Windows.Controls.ColumnDefinition; $colRx.Width  = New-Object System.Windows.GridLength($rxShare,  [System.Windows.GridUnitType]::Star)
                        $colTx  = New-Object System.Windows.Controls.ColumnDefinition; $colTx.Width  = New-Object System.Windows.GridLength($txShare,  [System.Windows.GridUnitType]::Star)
                        $colRem = New-Object System.Windows.Controls.ColumnDefinition; $colRem.Width = New-Object System.Windows.GridLength($remShare, [System.Windows.GridUnitType]::Star)
                        $barGrid.ColumnDefinitions.Add($colRx); $barGrid.ColumnDefinitions.Add($colTx); $barGrid.ColumnDefinitions.Add($colRem)
                        $bD = New-Object System.Windows.Controls.Border; $bD.Background = $barMint; [System.Windows.Controls.Grid]::SetColumn($bD, 0)
                        $bU = New-Object System.Windows.Controls.Border; $bU.Background = $barAmb;  [System.Windows.Controls.Grid]::SetColumn($bU, 1)
                        $barGrid.Children.Add($bD) | Out-Null; $barGrid.Children.Add($bU) | Out-Null

                        # Foreground row content
                        $fgGrid = New-Object System.Windows.Controls.Grid; $fgGrid.Margin = New-Object System.Windows.Thickness(10, 6, 10, 6)
                        $leftSp = New-Object System.Windows.Controls.StackPanel; $leftSp.Orientation = 'Horizontal'; $leftSp.VerticalAlignment = 'Center'
                        $icoSrc = Get-ProcessIconSource $ap.Exe
                        if ($icoSrc) {
                            $im = New-Object System.Windows.Controls.Image; $im.Source = $icoSrc; $im.Width = 16; $im.Height = 16; $im.Margin = New-Object System.Windows.Thickness(0, 0, 8, 0)
                            $leftSp.Children.Add($im) | Out-Null
                        } else {
                            $gl = New-Object System.Windows.Controls.TextBlock; $gl.Text = [string][char]0xE737; $gl.FontFamily = New-Object System.Windows.Media.FontFamily('Segoe Fluent Icons, Segoe MDL2 Assets'); $gl.FontSize = 13; $gl.Foreground = $fgSub; $gl.Width = 16; $gl.Margin = New-Object System.Windows.Thickness(0, 0, 8, 0); $gl.VerticalAlignment = 'Center'
                            $leftSp.Children.Add($gl) | Out-Null
                        }
                        $t1 = New-Object System.Windows.Controls.TextBlock; $t1.Text = $ap.Name; $t1.Foreground = $fgMain; $t1.FontSize = 12; $t1.FontWeight = [System.Windows.FontWeights]::SemiBold; $t1.VerticalAlignment = 'Center'
                        $leftSp.Children.Add($t1) | Out-Null

                        $t2 = New-Object System.Windows.Controls.TextBlock
                        $t2.Text = ("{0}   {1}{2}  /  {3}{4}" -f (Format-DataSize $ap.Total), $aD, (Format-DataSize $ap.Rx), $aU, (Format-DataSize $ap.Tx))
                        $t2.Foreground = $fgSub; $t2.FontSize = 11.5; $t2.HorizontalAlignment = [System.Windows.HorizontalAlignment]::Right; $t2.VerticalAlignment = 'Center'
                        [System.Windows.Documents.Typography]::SetNumeralAlignment($t2, [System.Windows.FontNumeralAlignment]::Tabular)

                        $fgGrid.Children.Add($leftSp) | Out-Null; $fgGrid.Children.Add($t2) | Out-Null
                        $outerGrid.Children.Add($barGrid) | Out-Null; $outerGrid.Children.Add($fgGrid) | Out-Null
                        $rowWrap.Child = $outerGrid
                        $ctx.OvTopAppsPanel.Children.Add($rowWrap) | Out-Null
                    }
                }
            }
        } elseif ($pg -eq 'Traffic' -and ($forceStatic -or ($script:tickCounter % 4 -eq 0))) {
            $tToday = $script:Config.DailyRxBytes + $script:Config.DailyTxBytes
            $tMonth = $script:Config.MonthlyRxBytes + $script:Config.MonthlyTxBytes
            $ctx.TrTodayVal.Text = Format-DataSize $tToday
            $ctx.TrTodaySub.Text = "$aD $(Format-DataSize $script:Config.DailyRxBytes)  |  $aU $(Format-DataSize $script:Config.DailyTxBytes)"
            $ctx.TrMonthVal.Text = Format-DataSize $tMonth
            $ctx.TrMonthSub.Text = "$aD $(Format-DataSize $script:Config.MonthlyRxBytes)  |  $aU $(Format-DataSize $script:Config.MonthlyTxBytes)"
            $capB = Get-DataCapBytes
            if ($capB -gt 0) {
                $usedB = if ($script:Config.DataCapPeriod -eq 'Daily') { $tToday } else { $tMonth }
                $pct   = [Math]::Min(100.0, ($usedB / $capB) * 100.0)
                $ctx.TrCapVal.Text  = ("{0:0.1}% of {1}" -f (($usedB / $capB) * 100.0), (Get-DataCapDisplay))
                $ctx.TrCapBar.Value = $pct
            } else {
                $ctx.TrCapVal.Text  = 'Unlimited (No Cap)'
                $ctx.TrCapBar.Value = 0
            }

            $ctx.TrListPanel.Children.Clear()
            $flt = if ($ctx.TxtTrSearch.Text) { $ctx.TxtTrSearch.Text.Trim().ToLower() } else { '' }
            if ($ctx.TrafficTab -eq 'Days') {
                $days = @([PSCustomObject]@{ Key = "$($script:AppUsage.DailyDate) (Today)"; Rx = $script:Config.DailyRxBytes; Tx = $script:Config.DailyTxBytes })
                foreach ($dk in ($script:AppUsage.DailyArchive.Keys | Sort-Object -Descending)) {
                    if ($dk -eq $script:AppUsage.DailyDate) { continue }
                    $d = $script:AppUsage.DailyArchive[$dk]
                    $days += [PSCustomObject]@{ Key = $dk; Rx = [long]$d.TotalRx; Tx = [long]$d.TotalTx }
                }
                foreach ($dy in $days) {
                    $bd = New-Object System.Windows.Controls.Border; $bd.Background = $rowBg; $bd.CornerRadius = New-Object System.Windows.CornerRadius(5); $bd.Padding = New-Object System.Windows.Thickness(10,6,10,6); $bd.Margin = New-Object System.Windows.Thickness(0,2,0,2)
                    $g = New-Object System.Windows.Controls.Grid
                    $t1 = New-Object System.Windows.Controls.TextBlock; $t1.Text = $dy.Key; $t1.Foreground = $fgMain; $t1.FontSize = 11.5; $t1.FontWeight = [System.Windows.FontWeights]::SemiBold
                    $t2 = New-Object System.Windows.Controls.TextBlock; $t2.Text = ("{0}   ({1}{2} / {3}{4})" -f (Format-DataSize ($dy.Rx + $dy.Tx)), $aD, (Format-DataSize $dy.Rx), $aU, (Format-DataSize $dy.Tx)); $t2.Foreground = $fgSub; $t2.FontSize = 11; $t2.HorizontalAlignment = [System.Windows.HorizontalAlignment]::Right
                    $g.Children.Add($t1) | Out-Null; $g.Children.Add($t2) | Out-Null; $bd.Child = $g; $ctx.TrListPanel.Children.Add($bd) | Out-Null
                }
            } else {
                $map = if ($ctx.TrafficTab -eq 'Daily') { $script:AppUsage.Daily } else { $script:AppUsage.Monthly }
                $rows = @(Get-AppUsageSortedList $map 'Total')
                if ($flt) { $rows = @($rows | Where-Object { $_.Name.ToLower().Contains($flt) -or $_.Exe.ToLower().Contains($flt) }) }
                if ($rows.Count -eq 0) {
                    $tb = New-Object System.Windows.Controls.TextBlock; $tb.Text = 'No per-app usage recorded yet for this period.'; $tb.Foreground = $fgSub; $tb.Margin = New-Object System.Windows.Thickness(8,16,8,8)
                    $ctx.TrListPanel.Children.Add($tb) | Out-Null
                } else {
                    $rk = 0
                    foreach ($r in ($rows | Select-Object -First 40)) {
                        $rk++
                        $bd = New-Object System.Windows.Controls.Border; $bd.Background = $rowBg; $bd.CornerRadius = New-Object System.Windows.CornerRadius(5); $bd.Padding = New-Object System.Windows.Thickness(10,6,10,6); $bd.Margin = New-Object System.Windows.Thickness(0,2,0,2)
                        $g = New-Object System.Windows.Controls.Grid
                        $t1 = New-Object System.Windows.Controls.TextBlock; $t1.Text = "#$rk  $($r.Name)  ($($r.Exe))"; $t1.Foreground = $fgMain; $t1.FontSize = 11.5; $t1.FontWeight = [System.Windows.FontWeights]::SemiBold
                        $t2 = New-Object System.Windows.Controls.TextBlock; $t2.Text = ("{0} ({1:0.1}%)   {2}{3} / {4}{5}" -f (Format-DataSize $r.Total), $r.Pct, $aD, (Format-DataSize $r.Rx), $aU, (Format-DataSize $r.Tx)); $t2.Foreground = $fgSub; $t2.FontSize = 11; $t2.HorizontalAlignment = [System.Windows.HorizontalAlignment]::Right
                        $g.Children.Add($t1) | Out-Null; $g.Children.Add($t2) | Out-Null; $bd.Child = $g; $ctx.TrListPanel.Children.Add($bd) | Out-Null
                    }
                }
            }
        } elseif ($pg -eq 'Connections' -and $forceStatic) {
            $ctx.ConnListPanel.Children.Clear()
            $flt = if ($ctx.TxtConnSearch.Text) { $ctx.TxtConnSearch.Text.Trim().ToLower() } else { '' }
            $rows = @($script:tcpConnData)
            if ($ctx.ConnFilter -eq 'Established') { $rows = @($rows | Where-Object { $_.State -eq 'Established' }) }
            if ($flt) { $rows = @($rows | Where-Object { $_.Process.ToLower().Contains($flt) -or $_.LocalAddr.ToLower().Contains($flt) -or $_.RemoteAddr.ToLower().Contains($flt) }) }
            $ctx.ConnCountLbl.Text = "$($rows.Count) connection(s)"
            if ($rows.Count -eq 0) {
                $tb = New-Object System.Windows.Controls.TextBlock; $tb.Text = 'No matching TCP connections (click Refresh to scan).'; $tb.Foreground = $fgSub; $tb.Margin = New-Object System.Windows.Thickness(8,16,8,8)
                $ctx.ConnListPanel.Children.Add($tb) | Out-Null
            } else {
                foreach ($c in ($rows | Select-Object -First 80)) {
                    $bd = New-Object System.Windows.Controls.Border; $bd.Background = $rowBg; $bd.CornerRadius = New-Object System.Windows.CornerRadius(4); $bd.Padding = New-Object System.Windows.Thickness(9,5,9,5); $bd.Margin = New-Object System.Windows.Thickness(0,2,0,2)
                    $g = New-Object System.Windows.Controls.Grid
                    $c1 = New-Object System.Windows.Controls.ColumnDefinition; $c1.Width = New-Object System.Windows.GridLength(160)
                    $c2 = New-Object System.Windows.Controls.ColumnDefinition; $c2.Width = New-Object System.Windows.GridLength(1, [System.Windows.GridUnitType]::Star)
                    $c3 = New-Object System.Windows.Controls.ColumnDefinition; $c3.Width = New-Object System.Windows.GridLength(1, [System.Windows.GridUnitType]::Star)
                    $c4 = New-Object System.Windows.Controls.ColumnDefinition; $c4.Width = New-Object System.Windows.GridLength(90)
                    $g.ColumnDefinitions.Add($c1); $g.ColumnDefinitions.Add($c2); $g.ColumnDefinitions.Add($c3); $g.ColumnDefinitions.Add($c4)

                    $tP = New-Object System.Windows.Controls.TextBlock; $tP.Text = "$($c.Process) ($($c.Pid))"; $tP.Foreground = $fgMain; $tP.FontSize = 11; $tP.FontWeight = [System.Windows.FontWeights]::SemiBold; $tP.TextTrimming = 'CharacterEllipsis'
                    $tL = New-Object System.Windows.Controls.TextBlock; $tL.Text = $c.LocalAddr;  $tL.Foreground = $fgSub; $tL.FontSize = 10.5; $tL.TextTrimming = 'CharacterEllipsis'
                    $tR = New-Object System.Windows.Controls.TextBlock; $tR.Text = $c.RemoteAddr; $tR.Foreground = $fgSub; $tR.FontSize = 10.5; $tR.TextTrimming = 'CharacterEllipsis'
                    $tS = New-Object System.Windows.Controls.TextBlock; $tS.Text = $c.State;      $tS.Foreground = $(if ($c.State -eq 'Established') { $bMint } else { $fgSub }); $tS.FontSize = 10.5; $tS.HorizontalAlignment = 'Right'
                    [System.Windows.Controls.Grid]::SetColumn($tP,0); [System.Windows.Controls.Grid]::SetColumn($tL,1); [System.Windows.Controls.Grid]::SetColumn($tR,2); [System.Windows.Controls.Grid]::SetColumn($tS,3)
                    $g.Children.Add($tP)|Out-Null; $g.Children.Add($tL)|Out-Null; $g.Children.Add($tR)|Out-Null; $g.Children.Add($tS)|Out-Null
                    $bd.Child = $g; $ctx.ConnListPanel.Children.Add($bd) | Out-Null
                }
            }
        } elseif ($pg -eq 'Adapters' -and $forceStatic) {
            $ctx.AdpActivePanel.Children.Clear()
            $ctx.AdpListPanel.Children.Clear()
            $actIfs = Get-TargetInterfaces
            if ($actIfs.Count -gt 0) {
                $ifc = $actIfs[0]; $ipp = $ifc.GetIPProperties()
                $cat = Get-AdapterCategory $ifc
                $u4Obj = $ipp.UnicastAddresses | Where-Object { $_.Address.AddressFamily -eq [System.Net.Sockets.AddressFamily]::InterNetwork } | Select-Object -First 1
                $u4 = if ($u4Obj) { $u4Obj.Address.ToString() } else { $null }
                $u6All = @($ipp.UnicastAddresses | Where-Object { $_.Address.AddressFamily -eq [System.Net.Sockets.AddressFamily]::InterNetworkV6 } | ForEach-Object { $_.Address.ToString() })
                $u6Global = @($u6All | Where-Object { $_ -notmatch '^fe80:' -and $_ -ne '::1' })
                $u6 = if ($u6Global.Count -gt 0) { $u6Global[0] } elseif ($u6All.Count -gt 0) { $u6All[0] } else { $null }
                $gwList = @($ipp.GatewayAddresses | Where-Object { $_.Address.ToString() -ne '0.0.0.0' -and $_.Address.ToString() -ne '::' } | ForEach-Object { $_.Address.ToString() } | Select-Object -Unique -First 2)
                $gw = if ($gwList.Count -gt 0) { $gwList -join ', ' } else { $null }
                $dnsList = @($ipp.DnsAddresses | Where-Object { $_.AddressFamily -in @([System.Net.Sockets.AddressFamily]::InterNetwork, [System.Net.Sockets.AddressFamily]::InterNetworkV6) } | ForEach-Object { $_.ToString() } | Select-Object -Unique -First 4)
                $dns = if ($dnsList.Count -gt 0) { $dnsList -join ', ' } else { $null }
                $kvPairs = @(
                    @('Active Adapter', "$($ifc.Name) - $($ifc.Description)"),
                    @('Category / Status', "$cat  |  $($ifc.OperationalStatus)"),
                    @('Local IPv4', $(if ($u4) { $u4 } else { '--' })),
                    @('Local IPv6', $(if ($u6) { $u6 } else { '--' })),
                    @('Default Gateway', $(if ($gw) { $gw } else { '--' })),
                    @('DNS Servers (v4/v6)', $(if ($dns) { $dns } else { '--' })),
                    @('Public IP', $(if ($script:cachedPublicIp) { $script:cachedPublicIp } else { 'Click "Fetch Public IP" above' }))
                )
                if ($ifc.NetworkInterfaceType -eq 'Wireless80211') {
                    $w = Get-CachedWifiDetails $ifc.Id
                    if ($w -and $w.Connected) {
                        $kvPairs += ,@('Wi-Fi SSID', $w.Ssid)
                        $kvPairs += ,@('Signal Strength', "$($w.SignalQuality)% ($($w.RssiDbm) dBm)")
                        $kvPairs += ,@('Band / Channel', "$($w.Band) | Ch $($w.Channel) ($($w.PhyLabel))")
                        $kvPairs += ,@('Link Speed', "$([int]$w.RxMbps) / $([int]$w.TxMbps) Mbps")
                    }
                } else {
                    $kvPairs += ,@('Link Speed', $(if ($ifc.Speed -gt 0) { "$([int]($ifc.Speed / 1000000)) Mbps" } else { '--' }))
                }
                foreach ($kv in $kvPairs) {
                    $g = New-Object System.Windows.Controls.Grid; $g.Margin = New-Object System.Windows.Thickness(0, 3, 0, 3)
                    $k = New-Object System.Windows.Controls.TextBlock; $k.Text = $kv[0]; $k.Foreground = $fgSub; $k.FontSize = 11.5
                    $v = New-Object System.Windows.Controls.TextBlock; $v.Text = $kv[1]; $v.Foreground = $fgMain; $v.FontSize = 11.5; $v.FontWeight = [System.Windows.FontWeights]::SemiBold; $v.HorizontalAlignment = 'Right'
                    $g.Children.Add($k)|Out-Null; $g.Children.Add($v)|Out-Null
                    $ctx.AdpActivePanel.Children.Add($g) | Out-Null
                }
            } else {
                $tb = New-Object System.Windows.Controls.TextBlock; $tb.Text = 'No active network adapter connected.'; $tb.Foreground = $bRed
                $ctx.AdpActivePanel.Children.Add($tb) | Out-Null
            }

            $allIfs = [Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces() | Where-Object { $_.NetworkInterfaceType -ne 'Loopback' } | Sort-Object OperationalStatus, Name -Descending
            foreach ($ni in $allIfs) {
                $niCat = Get-AdapterCategory $ni
                $catBadge = if ($niCat -eq 'VPN') { ' [VPN]' } elseif ($niCat -eq 'Virtual') { ' [Virtual]' } else { ' [Physical]' }
                $bd = New-Object System.Windows.Controls.Border; $bd.Background = $rowBg; $bd.CornerRadius = New-Object System.Windows.CornerRadius(5); $bd.Padding = New-Object System.Windows.Thickness(10,6,10,6); $bd.Margin = New-Object System.Windows.Thickness(0,2,0,2)
                $g = New-Object System.Windows.Controls.Grid
                $t1 = New-Object System.Windows.Controls.TextBlock; $t1.Text = "$($ni.Name)$catBadge  ($($ni.Description))"; $t1.Foreground = $fgMain; $t1.FontSize = 11.5; $t1.FontWeight = [System.Windows.FontWeights]::SemiBold
                $t2 = New-Object System.Windows.Controls.TextBlock; $t2.Text = "$($ni.OperationalStatus)  |  $($ni.NetworkInterfaceType)"; $t2.Foreground = $(if ($ni.OperationalStatus -eq 'Up') { $bMint } else { $fgSub }); $t2.FontSize = 11; $t2.HorizontalAlignment = 'Right'
                $g.Children.Add($t1)|Out-Null; $g.Children.Add($t2)|Out-Null; $bd.Child = $g; $ctx.AdpListPanel.Children.Add($bd) | Out-Null
            }
        } elseif ($pg -eq 'Devices' -and $forceStatic) {
            $ctx.DevStatusLbl.Text = $script:lanScanStatus
            $ctx.BtnDevVendor.Content = if ($script:ouiPs) { 'Downloading...' } elseif (Test-Path $script:ouiPath) { 'Update Vendor List' } else { 'Download Vendor List' }
            $ctx.DevListPanel.Children.Clear()
            $flt  = if ($ctx.TxtDevSearch.Text) { $ctx.TxtDevSearch.Text.Trim().ToLower() } else { '' }
            $rows = @($script:lanDevices)
            if ($flt) {
                $rows = @($rows | Where-Object {
                    ("$($_.Name) $($_.Ipv4) $($_.Ipv6) $($_.Mac) $($_.Vendor)").ToLower().Contains($flt)
                })
            }
            $total = @($script:lanDevices).Count
            $ctx.DevCountLbl.Text = if ($flt) { "$($rows.Count) of $total device(s)" } else { "$total device(s)" }
            if ($rows.Count -eq 0) {
                $tb = New-Object System.Windows.Controls.TextBlock
                $tb.Text = if ($script:lanScanPs) { 'Scanning...' } elseif ($total -eq 0) { 'No devices listed yet. Click Refresh, or Scan Subnet to discover idle devices.' } else { 'No devices match your filter.' }
                $tb.Foreground = $fgSub; $tb.Margin = New-Object System.Windows.Thickness(8,16,8,8)
                $ctx.DevListPanel.Children.Add($tb) | Out-Null
            } else {
                foreach ($dv in $rows) {
                    $bd = New-Object System.Windows.Controls.Border; $bd.Background = $rowBg; $bd.CornerRadius = New-Object System.Windows.CornerRadius(4); $bd.Padding = New-Object System.Windows.Thickness(9,6,9,6); $bd.Margin = New-Object System.Windows.Thickness(0,2,0,2)
                    $g = New-Object System.Windows.Controls.Grid
                    foreach ($cw in @(@(2,'Star'), @(120,'Pixel'), @(140,'Pixel'), @(2,'Star'), @(80,'Pixel'))) {
                        $cd = New-Object System.Windows.Controls.ColumnDefinition
                        $cd.Width = New-Object System.Windows.GridLength([double]$cw[0], [System.Windows.GridUnitType]$cw[1])
                        $g.ColumnDefinitions.Add($cd)
                    }

                    # Device name + badges
                    $sp = New-Object System.Windows.Controls.StackPanel; $sp.Orientation = 'Horizontal'
                    $tN = New-Object System.Windows.Controls.TextBlock
                    $tN.Text = if ($dv.Name) { $dv.Name } elseif ($dv.Role -eq 'Router') { 'Router / Gateway' } else { 'Unknown device' }
                    $tN.Foreground = $fgMain; $tN.FontSize = 11.5; $tN.FontWeight = [System.Windows.FontWeights]::SemiBold; $tN.TextTrimming = 'CharacterEllipsis'; $tN.VerticalAlignment = 'Center'
                    $sp.Children.Add($tN) | Out-Null
                    $badges = @()
                    if ($dv.Role -eq 'ThisPC') { $badges += ,@('THIS PC', $bMint) }
                    if ($dv.Role -eq 'Router') { $badges += ,@('ROUTER', $bAmber) }
                    if ($dv.IsNew)             { $badges += ,@('NEW', $bRed) }
                    if ($dv.IsRandom -and $dv.Role -ne 'ThisPC') { $badges += ,@('PRIVATE MAC', $fgSub) }
                    foreach ($bg in $badges) {
                        $bb = New-Object System.Windows.Controls.Border; $bb.BorderBrush = $bg[1]; $bb.BorderThickness = New-Object System.Windows.Thickness(1); $bb.CornerRadius = New-Object System.Windows.CornerRadius(3); $bb.Padding = New-Object System.Windows.Thickness(4,0,4,0); $bb.Margin = New-Object System.Windows.Thickness(6,0,0,0); $bb.VerticalAlignment = 'Center'
                        $bt = New-Object System.Windows.Controls.TextBlock; $bt.Text = $bg[0]; $bt.FontSize = 8.5; $bt.FontWeight = [System.Windows.FontWeights]::SemiBold; $bt.Foreground = $bg[1]
                        $bb.Child = $bt; $sp.Children.Add($bb) | Out-Null
                    }

                    $ipTxt = if ($dv.Ipv4) { $dv.Ipv4 } elseif ($dv.Ipv6) { ($dv.Ipv6 -split ',')[0].Trim() } else { '--' }
                    $tI = New-Object System.Windows.Controls.TextBlock; $tI.Text = $ipTxt; $tI.Foreground = $fgSub; $tI.FontSize = 10.5; $tI.TextTrimming = 'CharacterEllipsis'; $tI.VerticalAlignment = 'Center'
                    if ($dv.Ipv6) { $tI.ToolTip = "IPv6: $($dv.Ipv6)" }
                    $tM = New-Object System.Windows.Controls.TextBlock; $tM.Text = if ($dv.Mac) { $dv.Mac } else { '--' }; $tM.Foreground = $fgSub; $tM.FontSize = 10.5; $tM.FontFamily = New-Object System.Windows.Media.FontFamily('Consolas'); $tM.VerticalAlignment = 'Center'
                    $tV = New-Object System.Windows.Controls.TextBlock; $tV.Text = if ($dv.Vendor) { $dv.Vendor } else { '--' }; $tV.Foreground = $fgSub; $tV.FontSize = 10.5; $tV.TextTrimming = 'CharacterEllipsis'; $tV.VerticalAlignment = 'Center'; $tV.ToolTip = $tV.Text
                    $tS = New-Object System.Windows.Controls.TextBlock; $tS.Text = $dv.State; $tS.FontSize = 10.5; $tS.HorizontalAlignment = 'Right'; $tS.VerticalAlignment = 'Center'
                    $tS.Foreground = if ($dv.State -in @('Reachable','Self')) { $bMint } elseif ($dv.State -in @('Delay','Probe')) { $bAmber } else { $fgSub }

                    [System.Windows.Controls.Grid]::SetColumn($sp,0); [System.Windows.Controls.Grid]::SetColumn($tI,1); [System.Windows.Controls.Grid]::SetColumn($tM,2); [System.Windows.Controls.Grid]::SetColumn($tV,3); [System.Windows.Controls.Grid]::SetColumn($tS,4)
                    $g.Children.Add($sp)|Out-Null; $g.Children.Add($tI)|Out-Null; $g.Children.Add($tM)|Out-Null; $g.Children.Add($tV)|Out-Null; $g.Children.Add($tS)|Out-Null
                    $bd.Child = $g
                    $seen = if ($dv.FirstSeen) { "`nFirst seen: $($dv.FirstSeen)" } else { '' }
                    $bd.ToolTip = "$($tN.Text)`nIP: $ipTxt`nMAC: $($dv.Mac)`nVendor: $($tV.Text)$seen"

                    # Right-click: copy details / mark as known
                    $cm = New-Object System.Windows.Controls.ContextMenu
                    foreach ($ci in @(@('Copy IP Address', $ipTxt), @('Copy MAC Address', $dv.Mac), @('Copy Device Name', $tN.Text), @('Copy All Details', "$($tN.Text)`t$ipTxt`t$($dv.Mac)`t$($tV.Text)"))) {
                        $mi = New-Object System.Windows.Controls.MenuItem; $mi.Header = $ci[0]; $mi.Tag = [string]$ci[1]
                        $mi.Add_Click($script:devCopyHandler)
                        $cm.Items.Add($mi) | Out-Null
                    }
                    if ($dv.IsNew) {
                        $cm.Items.Add((New-Object System.Windows.Controls.Separator)) | Out-Null
                        $mk = New-Object System.Windows.Controls.MenuItem; $mk.Header = 'Mark as Known Device'; $mk.Tag = [string]$dv.Mac
                        $mk.Add_Click($script:devMarkKnownHandler)
                        $cm.Items.Add($mk) | Out-Null
                    }
                    $bd.ContextMenu = $cm
                    $ctx.DevListPanel.Children.Add($bd) | Out-Null
                }
            }
        } elseif ($pg -eq 'Events' -and ($forceStatic -or ($script:tickCounter % 3 -eq 0))) {
            $ctx.EvListPanel.Children.Clear()
            $evts = @($script:networkEventLog)
            if ($ctx.EventFilter -ne 'All') { $evts = @($evts | Where-Object { $_.Level -eq $ctx.EventFilter }) }
            if ($evts.Count -eq 0) {
                $tb = New-Object System.Windows.Controls.TextBlock; $tb.Text = 'No network events recorded for this filter yet.'; $tb.Foreground = $fgSub; $tb.Margin = New-Object System.Windows.Thickness(6,12,6,6)
                $ctx.EvListPanel.Children.Add($tb) | Out-Null
            } else {
                foreach ($ev in $evts) {
                    $tb = New-Object System.Windows.Controls.TextBlock
                    $tb.Text = "[$($ev.TimeStr)]  $($ev.Category)  -  $($ev.Message)"
                    $tb.FontSize = 11.5; $tb.TextWrapping = 'Wrap'; $tb.Margin = New-Object System.Windows.Thickness(4, 3, 4, 3)
                    $tb.Foreground = if ($ev.Level -eq 'Error') { $bRed } elseif ($ev.Level -eq 'Warning') { $bAmber } else { $bMint }
                    $ctx.EvListPanel.Children.Add($tb) | Out-Null
                }
            }
        }
    }

    # Navigation Controller (switches pages strictly inside this single window)
    $script:dashSwitchPageAct = {
        param([string]$pgName)
        $ctx = $script:dashCtx; if (-not $ctx) { return }
        $ctx.ActivePage = $pgName
        $script:Config.LastDashboardPage = $pgName
        Save-Config

        $subtitles = @{
            Overview    = 'Live network throughput, latency, quality score, and top consumers'
            Diagnostics = 'Run real asynchronous network tests, DNS benchmarks, and traceroute'
            Traffic     = 'Daily and monthly bandwidth consumption, per-app usage, and data cap progress'
            Connections = 'Live active TCP connections with remote endpoints and process ownership'
            Adapters    = 'Network adapters, Wi-Fi signal strength, band, channel, IPv4, gateway, and DNS'
            Devices     = 'Devices on your local network from the Windows neighbor table - IP, MAC, and vendor'
            Events      = 'Timestamped log of disconnections, outages, adapter changes, and alerts'
            Alerts      = 'Configure latency, packet loss, speed, outage, and data cap alert thresholds'
            Settings    = 'Appearance, taskbar widget behaviour, multi-monitor docking, and startup'
            About       = 'Application version, publisher, licence, and configuration details'
        }
        $titles = @{
            Overview = 'Overview'; Diagnostics = 'Diagnostics'; Traffic = 'Traffic Analytics'
            Connections = 'Connections'; Adapters = 'Wi-Fi & Adapters'; Devices = 'Devices on Network'; Events = 'Event History'
            Alerts = 'Alerts'; Settings = 'Settings'; About = 'About NetSpeedTaskbar'
        }
        $ctx.HdrPageTitle.Text    = $titles[$pgName]
        $ctx.HdrPageSubtitle.Text = $subtitles[$pgName]

        $actBg = $ctx.Win.Resources['NavActive']
        $fgAct = $ctx.Win.Resources['FgPrimary']
        $fgDef = $ctx.Win.Resources['FgSecondary']
        foreach ($k in $ctx.NavMap.Keys) {
            $isAct = ($k -eq $pgName)
            $nb    = $ctx.NavMap[$k]
            $nb.Background = if ($isAct) { $actBg } else { [System.Windows.Media.Brushes]::Transparent }
            $nb.Foreground = if ($isAct) { $fgAct } else { $fgDef }
            $nb.FontWeight = if ($isAct) { [System.Windows.FontWeights]::SemiBold } else { [System.Windows.FontWeights]::Normal }
            $ctx.PageMap[$k].Visibility = if ($isAct) { [System.Windows.Visibility]::Visible } else { [System.Windows.Visibility]::Collapsed }
            try {
                $nb.ApplyTemplate() | Out-Null
                $pill = $nb.Template.FindName('ActivePill', $nb)
                if ($pill) { $pill.Visibility = if ($isAct) { [System.Windows.Visibility]::Visible } else { [System.Windows.Visibility]::Collapsed } }
            } catch { }
        }

        # Smooth 150ms fade + subtle 6px slide transition on page switch (zero animation on live numbers)
        try {
            $ease  = New-Object System.Windows.Media.Animation.CubicEase
            $ease.EasingMode = [System.Windows.Media.Animation.EasingMode]::EaseOut
            $dur   = New-Object System.Windows.Duration([TimeSpan]::FromMilliseconds(150))
            $aOp   = New-Object System.Windows.Media.Animation.DoubleAnimation(0.55, 1.0, $dur); $aOp.EasingFunction = $ease
            $aY    = New-Object System.Windows.Media.Animation.DoubleAnimation(6.0, 0.0, $dur);  $aY.EasingFunction  = $ease
            $ctx.PageHostGrid.BeginAnimation([System.Windows.UIElement]::OpacityProperty, $aOp)
            $ctx.PageHostTransform.BeginAnimation([System.Windows.Media.TranslateTransform]::YProperty, $aY)
        } catch { }

        if ($pgName -eq 'Connections') { Start-TcpConnectionsSnapshot }
        if ($pgName -eq 'Devices' -and [DateTime]::Now.Subtract($script:lanLastScan).TotalSeconds -gt 60) { Start-LanDeviceScan $false }
        if ($pgName -in 'Alerts','Settings') { & $script:dashPopulateFormsAct }
        & $script:dashRefreshAct $true
    }

    # Wire Sidebar Navigation Buttons
    foreach ($nk in @('Overview','Diagnostics','Traffic','Connections','Adapters','Devices','Events','Alerts','Settings','About')) {
        $btn = $script:dashCtx.NavMap[$nk]
        $btn.Tag = $nk
        $btn.Add_Click({
            param($s, $e)
            if ($script:dashSwitchPageAct) { & $script:dashSwitchPageAct ([string]$s.Tag) }
        })
    }

    # Sidebar Collapse Toggle (persists in config.json)
    $script:dashCtx.BtnSidebarToggle.Add_Click({
        $script:Config.SidebarCollapsed = (-not [bool]$script:Config.SidebarCollapsed)
        Save-Config
        if ($script:dashApplySidebarAct) { & $script:dashApplySidebarAct ([bool]$script:Config.SidebarCollapsed) }
    })

    # Header Theme Toggle: cycles System -> Dark -> Light -> System
    $script:dashCtx.BtnThemeToggle.Add_Click({
        $cur = [string]$script:Config.DashboardTheme
        $script:Config.DashboardTheme = if ($cur -eq 'System') { 'Dark' } elseif ($cur -eq 'Dark') { 'Light' } else { 'System' }
        Save-Config
        Apply-UnifiedTheme $script:Config.DashboardTheme
        if ($script:dashSwitchPageAct -and $script:dashCtx) { & $script:dashSwitchPageAct $script:dashCtx.ActivePage }
    })

    # Overview Graph Time-Range Chips (1m / 5m / 1h)
    $script:dashCtx.BtnRange1m.Add_Click({ if ($script:dashCtx) { $script:dashCtx.GraphRangeSec = 60;   & $script:dashRefreshAct $true } })
    $script:dashCtx.BtnRange5m.Add_Click({ if ($script:dashCtx) { $script:dashCtx.GraphRangeSec = 300;  & $script:dashRefreshAct $true } })
    $script:dashCtx.BtnRange1h.Add_Click({ if ($script:dashCtx) { $script:dashCtx.GraphRangeSec = 3600; & $script:dashRefreshAct $true } })

    # Interactive Graph Hover Crosshair & Tooltip
    $script:dashCtx.OvBwCanvas.Add_MouseMove({
        param($s, $e)
        $ctx = $script:dashCtx
        if (-not $ctx -or -not $ctx.GraphRenderedSamples -or $ctx.GraphRenderedSamples.Count -lt 2) { return }
        try {
            $pos = $e.GetPosition($s)
            $w   = [Math]::Max(1.0, $s.ActualWidth)
            $h   = [Math]::Max(1.0, $s.ActualHeight)
            $cnt = $ctx.GraphRenderedSamples.Count
            $idx = [int][Math]::Round(([Math]::Max(0.0, [Math]::Min($w, $pos.X)) / $w) * ($cnt - 1))
            $pt  = $ctx.GraphRenderedSamples[$idx]
            $x   = ($idx / [Math]::Max(1, $cnt - 1)) * $w
            $maxY = if ($ctx.GraphMaxY -gt 0) { $ctx.GraphMaxY } else { 10240.0 }
            $yD  = [Math]::Max(3.0, $h - (($pt.DownBps / $maxY) * ($h - 6.0)) - 2.0)
            $yU  = [Math]::Max(3.0, $h - (($pt.UpBps   / $maxY) * ($h - 6.0)) - 2.0)

            $ctx.OvCrosshairLine.X1 = $x; $ctx.OvCrosshairLine.X2 = $x; $ctx.OvCrosshairLine.Y2 = $h
            $ctx.OvCrosshairLine.Visibility = [System.Windows.Visibility]::Visible
            [System.Windows.Controls.Canvas]::SetLeft($ctx.OvCrosshairDotD, $x - 3.5); [System.Windows.Controls.Canvas]::SetTop($ctx.OvCrosshairDotD, $yD - 3.5)
            [System.Windows.Controls.Canvas]::SetLeft($ctx.OvCrosshairDotU, $x - 3.5); [System.Windows.Controls.Canvas]::SetTop($ctx.OvCrosshairDotU, $yU - 3.5)
            $ctx.OvCrosshairDotD.Visibility = [System.Windows.Visibility]::Visible
            $ctx.OvCrosshairDotU.Visibility = [System.Windows.Visibility]::Visible

            $fD = Format-Speed $pt.DownBps; $fU = Format-Speed $pt.UpBps
            $ctx.OvGraphTipTime.Text = $pt.Time.ToString('HH:mm:ss')
            $ctx.OvGraphTipDown.Text = "Down: $($fD.Val)$($fD.Unit)"
            $ctx.OvGraphTipUp.Text   = "Up: $($fU.Val)$($fU.Unit)"
            $tipX = if ($x -gt ($w - 145)) { [Math]::Max(4.0, $x - 135) } else { $x + 10 }
            [System.Windows.Controls.Canvas]::SetLeft($ctx.OvGraphTip, $tipX)
            [System.Windows.Controls.Canvas]::SetTop($ctx.OvGraphTip, 8.0)
            $ctx.OvGraphTip.Visibility = [System.Windows.Visibility]::Visible
        } catch { }
    })
    $script:dashCtx.OvBwCanvas.Add_MouseLeave({
        $ctx = $script:dashCtx; if (-not $ctx) { return }
        $ctx.OvCrosshairLine.Visibility = [System.Windows.Visibility]::Collapsed
        $ctx.OvCrosshairDotD.Visibility = [System.Windows.Visibility]::Collapsed
        $ctx.OvCrosshairDotU.Visibility = [System.Windows.Visibility]::Collapsed
        $ctx.OvGraphTip.Visibility      = [System.Windows.Visibility]::Collapsed
    })

    # Overview shortcut button
    $uWin.FindName('BtnOvGoTraffic').Add_Click({ if ($script:dashSwitchPageAct) { & $script:dashSwitchPageAct 'Traffic' } })

    # Diagnostics buttons
    $uWin.FindName('BtnDiagFull').Add_Click({     Start-UnifiedDiagnostics -TestType 'Full' })
    $uWin.FindName('BtnDiagInternet').Add_Click({ Start-UnifiedDiagnostics -TestType 'Internet' })
    $uWin.FindName('BtnDiagGateway').Add_Click({  Start-UnifiedDiagnostics -TestType 'Gateway' })
    $uWin.FindName('BtnDiagLatency').Add_Click({  Start-UnifiedDiagnostics -TestType 'Latency' })
    $uWin.FindName('BtnDiagLoss').Add_Click({     Start-UnifiedDiagnostics -TestType 'PacketLoss' })
    $uWin.FindName('BtnDiagDns').Add_Click({      Start-UnifiedDiagnostics -TestType 'Dns' })
    $uWin.FindName('BtnDiagDnsBench').Add_Click({ Start-UnifiedDiagnostics -TestType 'DnsBenchmark' })
    $uWin.FindName('BtnDiagTrace').Add_Click({    Start-UnifiedDiagnostics -TestType 'Traceroute' })
    $uWin.FindName('BtnDiagCancel').Add_Click({
        Stop-UnifiedDiagnostics
        if ($script:dashCtx) {
            $script:dashCtx.DiagProgress.Visibility = [System.Windows.Visibility]::Collapsed
            $script:dashCtx.BtnDiagCancel.IsEnabled = $false
            $script:dashCtx.DiagStatusLbl.Text = 'Diagnostic cancelled.'
        }
    })
    $uWin.FindName('BtnDiagCopy').Add_Click({
        try {
            $lines = @("NetSpeedTaskbar Diagnostics ($([DateTime]::Now.ToString('yyyy-MM-dd HH:mm:ss')))", "------------------------------------------------------------")
            foreach ($r in $script:uDiagResults) { $lines += ("[{0}] {1} ({2}) - {3}" -f $r.Status, $r.Name, $r.ResponseTime, $r.Info) }
            [System.Windows.Clipboard]::SetText(($lines -join "`r`n"))
            if ($script:dashCtx) { $script:dashCtx.DiagStatusLbl.Text = 'Diagnostic report copied to clipboard.' }
        } catch { }
    })

    # Traffic buttons
    $script:dashCtx.BtnTrMonth.Add_Click({ if ($script:dashCtx) { $script:dashCtx.TrafficTab = 'Monthly'; & $script:dashRefreshAct $true } })
    $script:dashCtx.BtnTrToday.Add_Click({ if ($script:dashCtx) { $script:dashCtx.TrafficTab = 'Daily';   & $script:dashRefreshAct $true } })
    $script:dashCtx.BtnTrDays.Add_Click({  if ($script:dashCtx) { $script:dashCtx.TrafficTab = 'Days';    & $script:dashRefreshAct $true } })
    $script:dashCtx.TxtTrSearch.Add_TextChanged({ if ($script:dashRefreshAct) { & $script:dashRefreshAct $true } })
    $uWin.FindName('BtnTrExport').Add_Click({
        $p = if ($script:dashCtx -and $script:dashCtx.TrafficTab -eq 'Daily') { 'Daily' } else { 'Monthly' }
        Export-AppUsageCsv $p
    })
    $uWin.FindName('BtnTrReset').Add_Click({
        if (-not $script:dashCtx) { return }
        $isD = ($script:dashCtx.TrafficTab -eq 'Daily')
        $ans = [System.Windows.MessageBox]::Show("Reset $(if ($isD) { "today's" } else { "this month's" }) per-app usage?", "NetSpeedTaskbar", [System.Windows.MessageBoxButton]::YesNo, [System.Windows.MessageBoxImage]::Question)
        if ($ans -eq [System.Windows.MessageBoxResult]::Yes) {
            if ($isD) { $script:AppUsage.Daily = @{} } else { $script:AppUsage.Monthly = @{} }
            Save-AppUsage; & $script:dashRefreshAct $true
        }
    })

    # Connections buttons
    $script:dashCtx.BtnConnEstab.Add_Click({ if ($script:dashCtx) { $script:dashCtx.ConnFilter = 'Established'; & $script:dashRefreshAct $true } })
    $script:dashCtx.BtnConnAll.Add_Click({   if ($script:dashCtx) { $script:dashCtx.ConnFilter = 'All';         & $script:dashRefreshAct $true } })
    $script:dashCtx.TxtConnSearch.Add_TextChanged({ if ($script:dashRefreshAct) { & $script:dashRefreshAct $true } })
    $uWin.FindName('BtnConnRefresh').Add_Click({ Start-TcpConnectionsSnapshot })

    # Adapters buttons
    $uWin.FindName('BtnAdpFlushDns').Add_Click({ Invoke-FlushDnsCache })
    $script:dashCtx.BtnAdpPubIp.Add_Click({
        Start-PublicIpLookup $null
        if ($script:dashCtx) { $script:dashCtx.BtnAdpPubIp.Content = 'Fetching...' }
        $tPub = New-Object System.Windows.Threading.DispatcherTimer
        $tPub.Interval = [TimeSpan]::FromMilliseconds(400)
        $script:adpPubTimer = $tPub
        $tPub.Add_Tick({
            if (-not $script:publicIpPs) {
                if ($script:adpPubTimer) { $script:adpPubTimer.Stop(); $script:adpPubTimer = $null }
                if ($script:dashCtx) {
                    $script:dashCtx.BtnAdpPubIp.Content = 'Fetch Public IP'
                    if ($script:dashCtx.ActivePage -eq 'Adapters') { & $script:dashRefreshAct $true }
                }
            }
        })
        $tPub.Start()
    })

    # Devices on Network buttons
    $script:devCopyHandler = [System.Windows.RoutedEventHandler]{
        param($s, $e)
        if ($s.Tag -and $s.Tag -ne '--') { try { [System.Windows.Clipboard]::SetText([string]$s.Tag) } catch { } }
    }
    $script:devMarkKnownHandler = [System.Windows.RoutedEventHandler]{
        param($s, $e)
        $mac = [string]$s.Tag
        if ($mac -and $script:knownDevices.ContainsKey($mac)) {
            $script:knownDevices[$mac].New = $false
            Save-KnownDevices
            foreach ($dv in $script:lanDevices) { if ($dv.Mac -eq $mac) { $dv.IsNew = $false } }
            if ($script:dashRefreshAct) { & $script:dashRefreshAct $true }
        }
    }
    $uWin.FindName('BtnDevRefresh').Add_Click({ Start-LanDeviceScan $false })
    $uWin.FindName('BtnDevSweep').Add_Click({ Start-LanDeviceScan $true })
    $script:dashCtx.BtnDevVendor.Add_Click({ Start-OuiDownload })
    $script:dashCtx.TxtDevSearch.Add_TextChanged({ if ($script:dashRefreshAct) { & $script:dashRefreshAct $true } })
    $uWin.FindName('BtnDevExport').Add_Click({
        try {
            $dlg = New-Object System.Windows.Forms.SaveFileDialog
            $dlg.Title    = 'Export Devices on Network'
            $dlg.Filter   = 'CSV Files (*.csv)|*.csv|All Files (*.*)|*.*'
            $dlg.FileName = "NetSpeed_Devices_$([DateTime]::Now.ToString('yyyy-MM-dd_HHmm')).csv"
            if ($dlg.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
                @($script:lanDevices) | Select-Object Name, Ipv4, Ipv6, Mac, Vendor, State, Role, IsNew, IsRandom, FirstSeen |
                    Export-Csv -Path $dlg.FileName -NoTypeInformation -Encoding UTF8 -Force
                $script:lanScanStatus = "Exported $(@($script:lanDevices).Count) device(s) to $($dlg.FileName)"
                if ($script:dashRefreshAct) { & $script:dashRefreshAct $true }
            }
        } catch { }
    })

    # Events buttons
    $script:dashCtx.BtnEvAll.Add_Click({  if ($script:dashCtx) { $script:dashCtx.EventFilter = 'All';     & $script:dashRefreshAct $true } })
    $script:dashCtx.BtnEvErr.Add_Click({  if ($script:dashCtx) { $script:dashCtx.EventFilter = 'Error';   & $script:dashRefreshAct $true } })
    $script:dashCtx.BtnEvWarn.Add_Click({ if ($script:dashCtx) { $script:dashCtx.EventFilter = 'Warning'; & $script:dashRefreshAct $true } })
    $script:dashCtx.BtnEvInfo.Add_Click({ if ($script:dashCtx) { $script:dashCtx.EventFilter = 'Info';    & $script:dashRefreshAct $true } })
    $uWin.FindName('BtnEvClear').Add_Click({ $script:networkEventLog.Clear(); if ($script:dashRefreshAct) { & $script:dashRefreshAct $true } })

    # Alerts Save & Test
    $uWin.FindName('BtnAlSave').Add_Click({
        $ctx = $script:dashCtx; if (-not $ctx) { return }
        $pV = 150; $lV = 5.0; $sV = 1.0; $dV = 30; $cV = 60
        if ([int]::TryParse($ctx.AlTxtPing.Text.Trim(), [ref]$pV) -and $pV -ge 10) { $script:Config.AlertPingThresholdMs = $pV }
        if ([double]::TryParse($ctx.AlTxtLoss.Text.Trim(), [System.Globalization.NumberStyles]::Float, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$lV) -and $lV -gt 0) { $script:Config.AlertLossThresholdPct = $lV }
        if ([double]::TryParse($ctx.AlTxtSpeed.Text.Trim(), [System.Globalization.NumberStyles]::Float, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$sV) -and $sV -gt 0) { $script:Config.AlertLowSpeedThresholdMbps = $sV }
        if ([int]::TryParse($ctx.AlTxtDisc.Text.Trim(), [ref]$dV) -and $dV -ge 5) { $script:Config.AlertDisconnectSeconds = $dV }
        if ([int]::TryParse($ctx.AlTxtCool.Text.Trim(), [ref]$cV) -and $cV -ge 10) { $script:Config.AlertCooldownSeconds = $cV }
        $script:Config.AlertPingEnabled        = [bool]$ctx.AlChkPing.IsChecked
        $script:Config.AlertLossEnabled        = [bool]$ctx.AlChkLoss.IsChecked
        $script:Config.AlertLowSpeedEnabled    = [bool]$ctx.AlChkSpeed.IsChecked
        $script:Config.AlertLowSpeedActiveOnly = [bool]$ctx.AlChkSpeedAct.IsChecked
        $script:Config.AlertDisconnectEnabled  = [bool]$ctx.AlChkDisc.IsChecked
        $script:Config.HealthAlertEnabled      = [bool]$ctx.AlChkHealth.IsChecked
        $script:Config.DataCapPeriod           = if ($ctx.AlCmbCapPeriod.SelectedIndex -eq 1) { 'Daily' } else { 'Monthly' }
        $capIn = $ctx.AlTxtCap.Text.Trim()
        if ($capIn -match '^(?i)\s*([0-9]+(?:\.[0-9]+)?)\s*(mb|gb)?\s*$') {
            $cn = [double]$Matches[1]; $cu = if ($Matches[2]) { $Matches[2].ToUpper() } else { 'GB' }
            Set-DataCapSetting $(if ($cn -le 0) { 0 } else { $cn }) $cu
        }
        Save-Config
        if ($script:updateSmartAlertsMenuAction) { & $script:updateSmartAlertsMenuAction }
        $ctx.AlSavedLbl.Text = "Saved at $([DateTime]::Now.ToString('HH:mm:ss'))"
    })
    $uWin.FindName('BtnAlTest').Add_Click({
        $script:smartAlertState.LastFired.Remove('TestAlert')
        [void](Invoke-SmartAlertFire 'TestAlert' 'Smart Alert Test' 'Notifications are working! Your alert rules are active.' 'Info')
    })

    # Settings Apply / Snap / Reset
    $uWin.FindName('BtnSetApply').Add_Click({
        $ctx = $script:dashCtx; if (-not $ctx) { return }
        if ($ctx.SetCmbTheme.SelectedItem)   { Set-ThemeColors ([string]$ctx.SetCmbTheme.SelectedItem.Tag) }
        if ($ctx.SetCmbLayout.SelectedItem)  { Set-LayoutMode ([string]$ctx.SetCmbLayout.SelectedItem.Tag) }
        if ($ctx.SetCmbSize.SelectedItem)    { Set-FontSizePreset ([string]$ctx.SetCmbSize.SelectedItem.Tag) }
        if ($ctx.SetCmbOpacity.SelectedItem) { Set-WidgetOpacity ([double]$ctx.SetCmbOpacity.SelectedItem.Tag) }
        if ($ctx.SetCmbRate.SelectedItem) {
            $script:Config.IntervalMs = [int]$ctx.SetCmbRate.SelectedItem.Tag
            $timer.Interval = [TimeSpan]::FromMilliseconds($script:Config.IntervalMs)
        }
        if ($ctx.SetCmbUnit.SelectedItem) { $script:Config.SpeedUnit = [string]$ctx.SetCmbUnit.SelectedItem.Tag }
        if (-not [string]::IsNullOrWhiteSpace($ctx.SetTxtPingTarget.Text)) {
            $script:Config.PingTarget = $ctx.SetTxtPingTarget.Text.Trim()
            $script:currentPing = $null
        }
        $script:Config.HealthMonitorEnabled        = [bool]$ctx.SetChkHealth.IsChecked
        $script:Config.PacketLossMonitoringEnabled = [bool]$ctx.SetChkLossMon.IsChecked
        $script:Config.Locked                      = [bool]$ctx.SetChkLock.IsChecked
        $script:Config.AutoDockToTray              = [bool]$ctx.SetChkAutoDock.IsChecked
        $script:Config.AutoHideFullscreen          = [bool]$ctx.SetChkAutoHideFs.IsChecked
        if ($menuLock)       { $menuLock.IsChecked = $script:Config.Locked }
        if ($menuAutoDock)   { $menuAutoDock.IsChecked = $script:Config.AutoDockToTray }
        if ($menuAutoHideFs) { $menuAutoHideFs.IsChecked = $script:Config.AutoHideFullscreen }

        # Sync startup registry
        $wantStart = [bool]$ctx.SetChkStartup.IsChecked
        if ($wantStart -ne (Test-StartupEnabled)) {
            $menuStartup.IsChecked = $wantStart
            if ($wantStart) {
                $exe = Join-Path $script:ScriptDir 'NetSpeedTaskbar.exe'
                $cmd = if (Test-Path $exe) { "`"$exe`"" } else { "powershell.exe -WindowStyle Hidden -NoProfile -ExecutionPolicy Bypass -Sta -File `"$($script:ScriptPath)`"" }
                Set-ItemProperty -Path $runKeyPath -Name $runKeyName -Value $cmd -Force
            } else {
                Remove-ItemProperty -Path $runKeyPath -Name $runKeyName -ErrorAction SilentlyContinue
            }
        }
        Set-ClickThroughMode ([bool]$ctx.SetChkClickThru.IsChecked) $false
        Set-TrayIconVisible ([bool]$ctx.SetChkTrayIcon.IsChecked) $false
        Set-TaskbarWidgetVisible ([bool]$ctx.SetChkShowWidget.IsChecked) $false
        Set-MiniDashboardVisible ([bool]$ctx.SetChkMiniDash.IsChecked) $false
        $script:Config.ShowSpeedBar = [bool]$ctx.SetChkSpeedBar.IsChecked
        if ($menuSpeedBar) { $menuSpeedBar.IsChecked = $script:Config.ShowSpeedBar }
        $ispV = 100.0
        if ([double]::TryParse($ctx.SetTxtIspPlan.Text.Trim(), [System.Globalization.NumberStyles]::Float, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$ispV) -and $ispV -ge 1) {
            $script:Config.IspPlanMbps = $ispV
        }
        $script:Config.GlobalHotkeysEnabled = [bool]$ctx.SetChkHotkeys.IsChecked
        if ($menuGlobalHotkeys) { $menuGlobalHotkeys.IsChecked = $script:Config.GlobalHotkeysEnabled }
        Update-GlobalHotkeys $script:Config.GlobalHotkeysEnabled
        if ($script:Config.AutoDockToTray) { Update-SmartAutoDock $true }
        Save-Config
        $ctx.SetSavedLbl.Text = "Settings applied at $([DateTime]::Now.ToString('HH:mm:ss'))"
    })
    $uWin.FindName('BtnSetSnap').Add_Click({ Snap-ToPrimaryTaskbar })
    $uWin.FindName('BtnSetReset').Add_Click({
        $menuReset.RaiseEvent((New-Object System.Windows.RoutedEventArgs([System.Windows.Controls.MenuItem]::ClickEvent)))
        if ($script:dashPopulateFormsAct) { & $script:dashPopulateFormsAct }
    })

    # About buttons
    $uWin.FindName('BtnAbOpenCfg').Add_Click({ try { Start-Process explorer.exe $configDir } catch { } })
    $uWin.FindName('BtnAbGitHub').Add_Click({ try { Start-Process 'https://github.com/Kgaphola45/NetSpeed' } catch { } })

    $uWin.Add_Closing({
        try {
            if ($script:dashWindow -and $script:dashWindow.WindowState -eq [System.Windows.WindowState]::Normal) {
                $script:Config.DashboardWidth  = [Math]::Max(900, [int]$script:dashWindow.Width)
                $script:Config.DashboardHeight = [Math]::Max(600, [int]$script:dashWindow.Height)
                $script:Config.DashboardLeft   = [int]$script:dashWindow.Left
                $script:Config.DashboardTop    = [int]$script:dashWindow.Top
                Save-Config
            }
        } catch { }
    })

    $uWin.Add_Closed({
        Stop-UnifiedDiagnostics
        if ($script:tcpConnTimer) { try { $script:tcpConnTimer.Stop() } catch { }; $script:tcpConnTimer = $null }
        if ($script:tcpConnPs)    { try { $script:tcpConnPs.Dispose() } catch { }; $script:tcpConnPs = $null }
        $script:dashWindow     = $null
        $script:dashCtx        = $null
        $script:dashRefreshAct = $null
    })

    $uWin.Show()
    & $script:dashSwitchPageAct $targetPage
    if ($DiagTest) { Start-UnifiedDiagnostics -TestType $DiagTest -CustomTarget $DiagTarget }
}

# Route ALL existing window entry points into the single Unified Main Application Window
function Show-SmartAlertsWindow { Show-UnifiedDashboardWindow -Page 'Alerts' }
function Show-AdvancedAnalyticsWindow([string]$initialTab = 'Bandwidth') {
    if ($initialTab -eq 'Events') { Show-UnifiedDashboardWindow -Page 'Events' }
    else { Show-UnifiedDashboardWindow -Page 'Traffic' }
}
function Show-AppUsageHistoryWindow([string]$initialTab = 'Monthly') { Show-UnifiedDashboardWindow -Page 'Traffic' }
function Show-NetworkDiagnosticsWindow {
    param([string]$TestType = 'Full', [string]$CustomTarget = '')
    Show-UnifiedDashboardWindow -Page 'Diagnostics' -DiagTest $TestType -DiagTarget $CustomTarget
}
function Show-AboutWindow { Show-UnifiedDashboardWindow -Page 'About' }

# ------------------------------------------------------------------------------
# 9f. Professional Structured Context Menu Assembly (Preserves All Existing Features)
# ------------------------------------------------------------------------------
# Detach all previously added items so every submenu can be cleanly re-parented
$menu.Items.Clear()
$menuDataUsage.Items.Clear()

# --- 1. NETSPEEDTASKBAR LIVE STATUS HEADER ---
$hdrStatus = New-Object System.Windows.Controls.MenuItem
$hdrStatus.Header    = 'NetSpeedTaskbar  Â·  Checking...'
$hdrStatus.FontWeight = [System.Windows.FontWeights]::SemiBold
$hdrStatus.IsEnabled = $false

$hdrSpeed = New-Object System.Windows.Controls.MenuItem
$hdrSpeed.Header    = 'Live:  -- / --'
$hdrSpeed.IsEnabled = $false

$menu.Add_Opened({
    try {
        $arrowD = [char]0x2193
        $arrowU = [char]0x2191
        $dot    = [char]0x25CF
        $statusTxt = if ($script:Config.HealthMonitorEnabled -and $script:healthData) {
            $script:healthData.ShortStatus
        } elseif ($script:currentQuality -and $script:currentQuality.Score -gt 0) {
            'Connected'
        } else {
            'Checking...'
        }
        $qBadge = if ($script:currentQuality) { " ($($script:currentQuality.Score)/100)" } else { '' }
        $hdrStatus.Header = "NetSpeedTaskbar  $dot  $statusTxt$qBadge"
        $hdrSpeed.Header  = "Down: $($valDownStacked.Text)$($unitDownStacked.Text)  $arrowD   Up: $($valUpStacked.Text)$($unitUpStacked.Text)  $arrowU"
    } catch { }
})

$menu.Items.Add($hdrStatus) | Out-Null
$menu.Items.Add($hdrSpeed)  | Out-Null
$menu.Items.Add((New-Object System.Windows.Controls.Separator)) | Out-Null

$itemOpenDash = New-Object System.Windows.Controls.MenuItem
$itemOpenDash.Header     = 'Open NetSpeedTaskbar Dashboard...'
$itemOpenDash.FontWeight = [System.Windows.FontWeights]::SemiBold
$itemOpenDash.Add_Click({ Show-UnifiedDashboardWindow })
$menu.Items.Add($itemOpenDash) | Out-Null
$menu.Items.Add((New-Object System.Windows.Controls.Separator)) | Out-Null

# --- 2. NETWORK DIAGNOSTICS ---
$catDiag = New-Object System.Windows.Controls.MenuItem
$catDiag.Header = 'Network Diagnostics'

$diagTests = @(
    @{ Header = 'Internet Connection Test'; Type = 'Internet' },
    @{ Header = 'Gateway Ping Test';        Type = 'Gateway' },
    @{ Header = 'Internet Latency Test';    Type = 'Latency' },
    @{ Header = 'Packet Loss Test';         Type = 'PacketLoss' },
    @{ Header = 'DNS Resolution Test';      Type = 'Dns' },
    @{ Header = 'Traceroute...';            Type = 'Traceroute' }
)
foreach ($dt in $diagTests) {
    $mi = New-Object System.Windows.Controls.MenuItem
    $mi.Header = $dt.Header
    $mi.Tag    = $dt.Type
    $mi.Add_Click({
        param($s, $e)
        Show-NetworkDiagnosticsWindow -TestType ([string]$s.Tag)
    })
    $catDiag.Items.Add($mi) | Out-Null
}
$catDiag.Items.Add((New-Object System.Windows.Controls.Separator)) | Out-Null

$itemFullDiag = New-Object System.Windows.Controls.MenuItem
$itemFullDiag.Header     = 'Run Full Network Diagnostics'
$itemFullDiag.FontWeight = [System.Windows.FontWeights]::SemiBold
$itemFullDiag.Add_Click({ Show-NetworkDiagnosticsWindow -TestType 'Full' })
$catDiag.Items.Add($itemFullDiag) | Out-Null

$catDiag.Items.Add((New-Object System.Windows.Controls.Separator)) | Out-Null
$catDiag.Items.Add($menuHealth) | Out-Null
$menu.Items.Add($catDiag) | Out-Null

# --- 3. TRAFFIC & BANDWIDTH ---
$catTraffic = New-Object System.Windows.Controls.MenuItem
$catTraffic.Header = 'Traffic & Bandwidth'

$menuTopConsumers.Header = 'Top Bandwidth Consumers (last 10s)'
$menuAppHistory.Header   = 'Application Network Usage'

$trafSessItem  = New-Object System.Windows.Controls.MenuItem; $trafSessItem.IsEnabled  = $false
$trafTodayItem = New-Object System.Windows.Controls.MenuItem; $trafTodayItem.IsEnabled = $false
$trafMonthItem = New-Object System.Windows.Controls.MenuItem; $trafMonthItem.IsEnabled = $false

$catTraffic.Add_SubmenuOpened({
    $aD = [char]0x2193; $aU = [char]0x2191
    $tSess  = $script:sessionRxBytes + $script:sessionTxBytes
    $tToday = $script:Config.DailyRxBytes + $script:Config.DailyTxBytes
    $tMonth = $script:Config.MonthlyRxBytes + $script:Config.MonthlyTxBytes
    $trafSessItem.Header  = ("Session:    {0}  ({1}{2} / {3}{4})" -f (Format-DataSize $tSess),  $aD, (Format-DataSize $script:sessionRxBytes),      $aU, (Format-DataSize $script:sessionTxBytes))
    $trafTodayItem.Header = ("Today:      {0}  ({1}{2} / {3}{4})" -f (Format-DataSize $tToday), $aD, (Format-DataSize $script:Config.DailyRxBytes),   $aU, (Format-DataSize $script:Config.DailyTxBytes))
    $trafMonthItem.Header = ("This Month: {0}  ({1}{2} / {3}{4})" -f (Format-DataSize $tMonth), $aD, (Format-DataSize $script:Config.MonthlyRxBytes), $aU, (Format-DataSize $script:Config.MonthlyTxBytes))
})

$catTraffic.Items.Add($menuTopConsumers) | Out-Null
$catTraffic.Items.Add($menuAppHistory)   | Out-Null
$catTraffic.Items.Add((New-Object System.Windows.Controls.Separator)) | Out-Null
$catTraffic.Items.Add($trafSessItem)  | Out-Null
$catTraffic.Items.Add($trafTodayItem) | Out-Null
$catTraffic.Items.Add($trafMonthItem) | Out-Null
$catTraffic.Items.Add((New-Object System.Windows.Controls.Separator)) | Out-Null
$menuAnalytics.Header = 'Traffic History (Advanced Analytics)...'
$catTraffic.Items.Add($menuAnalytics) | Out-Null
$catTraffic.Items.Add($menuMiniDash)  | Out-Null
$catTraffic.Items.Add($menuUnit)      | Out-Null
$menu.Items.Add($catTraffic) | Out-Null

# --- 4. CONNECTION INFORMATION ---
$catConnInfo = New-Object System.Windows.Controls.MenuItem
$catConnInfo.Header = 'Connection Information'

$menuAdapter.Header = 'Active Network Adapter'
$ciType     = New-Object System.Windows.Controls.MenuItem; $ciType.IsEnabled    = $false
$ciSsid     = New-Object System.Windows.Controls.MenuItem; $ciSsid.IsEnabled    = $false
$ciLocalIp  = New-Object System.Windows.Controls.MenuItem; $ciLocalIp.Tag       = ''
$ciLocalIp6 = New-Object System.Windows.Controls.MenuItem; $ciLocalIp6.Tag      = ''; $ciLocalIp6.Visibility = [System.Windows.Visibility]::Collapsed
$ciPublic   = New-Object System.Windows.Controls.MenuItem; $ciPublic.Header     = 'Public IP: Click to Fetch...' ; $ciPublic.Tag = 'NoDismiss'
$ciGateway  = New-Object System.Windows.Controls.MenuItem; $ciGateway.Tag       = ''
$ciDns      = New-Object System.Windows.Controls.MenuItem; $ciDns.Tag           = ''
$ciLink     = New-Object System.Windows.Controls.MenuItem; $ciLink.IsEnabled    = $false

$copyTagHandler = [System.Windows.RoutedEventHandler]{
    param($s, $e)
    if ($s.Tag -and $s.Tag -ne '--') {
        try { [System.Windows.Clipboard]::SetText([string]$s.Tag) } catch { }
    }
}
$ciLocalIp.Add_Click($copyTagHandler)
$ciLocalIp6.Add_Click($copyTagHandler)
$ciGateway.Add_Click($copyTagHandler)
$ciDns.Add_Click($copyTagHandler)

$ciPublic.Add_Click({
    if ($script:cachedPublicIp) {
        try { [System.Windows.Clipboard]::SetText($script:cachedPublicIp) } catch { }
        $ciPublic.Header = "Public IP: $($script:cachedPublicIp) (Copied!)"
    } else {
        Start-PublicIpLookup $ciPublic
    }
})

$catConnInfo.Add_SubmenuOpened({
    try {
        $ifaces = Get-TargetInterfaces
        if ($ifaces -and $ifaces.Count -gt 0) {
            $ifc = $ifaces[0]
            $cat = Get-AdapterCategory $ifc
            $catBadge = if ($cat -eq 'VPN') { ' [VPN]' } elseif ($cat -eq 'Virtual') { ' [Virtual]' } else { '' }
            $ipProps = $ifc.GetIPProperties()
            if ($ifc.NetworkInterfaceType -eq 'Wireless80211') {
                $w = Get-CachedWifiDetails $ifc.Id
                $bInfo = if ($w -and $w.Band -and $w.Band -ne '--') { " ($($w.Band), Ch $($w.Channel))" } else { '' }
                $ciType.Header = "Connection Type: Wi-Fi$bInfo$catBadge"
                $ssidName = if ($w -and $w.Ssid) { $w.Ssid } else { Get-WifiSsid }
                $ciSsid.Header = "Wi-Fi SSID: $(if ($ssidName) { $ssidName } else { '--' })"
                $ciSsid.Visibility = [System.Windows.Visibility]::Visible
                $linkTxt = if ($w -and $w.RxMbps -gt 0) { "$([int]$w.RxMbps) / $([int]$w.TxMbps) Mbps (Signal $($w.SignalQuality)%)" } elseif ($ifc.Speed -gt 0) { "$([int]($ifc.Speed / 1000000)) Mbps" } else { '--' }
                $ciLink.Header = "Adapter Link Speed: $linkTxt"
            } else {
                $typeLbl = if ($cat -eq 'VPN') { 'VPN Tunnel' } else { 'Ethernet' }
                $ciType.Header = "Connection Type: $typeLbl ($($ifc.Name))$catBadge"
                $ciSsid.Header = 'Wi-Fi SSID: N/A (Wired)'
                $ciSsid.Visibility = [System.Windows.Visibility]::Collapsed
                $linkTxt = if ($ifc.Speed -gt 0) { "$([int]($ifc.Speed / 1000000)) Mbps" } else { '--' }
                $ciLink.Header = "Adapter Link Speed: $linkTxt"
            }

            $u4 = @($ipProps.UnicastAddresses | Where-Object { $_.Address.AddressFamily -eq [System.Net.Sockets.AddressFamily]::InterNetwork })
            $locIp = if ($u4.Count -gt 0) { $u4[0].Address.ToString() } else { '--' }
            $ciLocalIp.Header = "Local IPv4: $locIp  (Click to Copy)"
            $ciLocalIp.Tag    = $locIp

            $u6All = @($ipProps.UnicastAddresses | Where-Object { $_.Address.AddressFamily -eq [System.Net.Sockets.AddressFamily]::InterNetworkV6 } | ForEach-Object { $_.Address.ToString() })
            $u6Global = @($u6All | Where-Object { $_ -notmatch '^fe80:' -and $_ -ne '::1' })
            $locIp6 = if ($u6Global.Count -gt 0) { $u6Global[0] } elseif ($u6All.Count -gt 0) { $u6All[0] } else { $null }
            if ($locIp6) {
                $ciLocalIp6.Header     = "Local IPv6: $locIp6  (Click to Copy)"
                $ciLocalIp6.Tag        = $locIp6
                $ciLocalIp6.Visibility = [System.Windows.Visibility]::Visible
            } else {
                $ciLocalIp6.Visibility = [System.Windows.Visibility]::Collapsed
            }

            $gw = @($ipProps.GatewayAddresses | Where-Object { $_.Address.ToString() -ne '0.0.0.0' -and $_.Address.ToString() -ne '::' })
            $gwStr = if ($gw.Count -gt 0) { $gw[0].Address.ToString() } else { '--' }
            $ciGateway.Header = "Default Gateway: $gwStr  (Click to Copy)"
            $ciGateway.Tag    = $gwStr

            $dnsList = @($ipProps.DnsAddresses | Where-Object { $_.AddressFamily -in @([System.Net.Sockets.AddressFamily]::InterNetwork, [System.Net.Sockets.AddressFamily]::InterNetworkV6) } | ForEach-Object { $_.ToString() } | Select-Object -Unique -First 3)
            $dnsStr  = if ($dnsList.Count -gt 0) { $dnsList -join ', ' } else { '--' }
            $ciDns.Header = "DNS Servers: $dnsStr  (Click to Copy)"
            $ciDns.Tag    = $dnsStr
        } else {
            $ciType.Header         = 'Connection Type: Disconnected'
            $ciSsid.Visibility     = [System.Windows.Visibility]::Collapsed
            $ciLocalIp.Header      = 'Local IPv4: --';      $ciLocalIp.Tag  = ''
            $ciLocalIp6.Visibility = [System.Windows.Visibility]::Collapsed
            $ciGateway.Header      = 'Default Gateway: --'; $ciGateway.Tag  = ''
            $ciDns.Header          = 'DNS Servers: --';     $ciDns.Tag      = ''
            $ciLink.Header         = 'Adapter Link Speed: --'
        }
        if ($script:cachedPublicIp) {
            $ciPublic.Header = "Public IP: $($script:cachedPublicIp) (Click to Copy)"
        } else {
            $ciPublic.Header = 'Public IP: Click to Fetch...'
        }
    } catch { }
})

$catConnInfo.Items.Add($menuAdapter) | Out-Null
$catConnInfo.Items.Add((New-Object System.Windows.Controls.Separator)) | Out-Null
$catConnInfo.Items.Add($ciType)     | Out-Null
$catConnInfo.Items.Add($ciSsid)     | Out-Null
$catConnInfo.Items.Add($ciLocalIp)  | Out-Null
$catConnInfo.Items.Add($ciLocalIp6) | Out-Null
$catConnInfo.Items.Add($ciPublic)   | Out-Null
$catConnInfo.Items.Add($ciGateway)  | Out-Null
$catConnInfo.Items.Add($ciDns)      | Out-Null
$catConnInfo.Items.Add($ciLink)     | Out-Null
$menu.Items.Add($catConnInfo) | Out-Null

# --- 5. NETWORK TOOLS ---
$catTools = New-Object System.Windows.Controls.MenuItem
$catTools.Header = 'Network Tools'

$toolFlushDns = New-Object System.Windows.Controls.MenuItem
$toolFlushDns.Header = 'Flush DNS Cache'
$toolFlushDns.Add_Click({ Invoke-FlushDnsCache })

$toolDevices = New-Object System.Windows.Controls.MenuItem
$toolDevices.Header = 'Devices on My Network...'
$toolDevices.Add_Click({ Show-UnifiedDashboardWindow -Page 'Devices' })

$toolNcpa = New-Object System.Windows.Controls.MenuItem
$toolNcpa.Header = 'Open Network Connections'
$toolNcpa.Add_Click({ try { Start-Process ncpa.cpl } catch { } })

$toolNetSet = New-Object System.Windows.Controls.MenuItem
$toolNetSet.Header = 'Open Windows Network Settings'
$toolNetSet.Add_Click({ try { Start-Process 'ms-settings:network' } catch { } })

$toolResmon = New-Object System.Windows.Controls.MenuItem
$toolResmon.Header = 'Open Resource Monitor (Network)'
$toolResmon.Add_Click({ try { Start-Process resmon.exe } catch { } })

$toolTaskMgr = New-Object System.Windows.Controls.MenuItem
$toolTaskMgr.Header = 'Open Windows Task Manager'
$toolTaskMgr.Add_Click({ try { Start-Process taskmgr.exe } catch { } })

$toolCmd = New-Object System.Windows.Controls.MenuItem
$toolCmd.Header = 'Open Command Prompt'
$toolCmd.Add_Click({ try { Start-Process cmd.exe } catch { } })

$toolPs = New-Object System.Windows.Controls.MenuItem
$toolPs.Header = 'Open PowerShell'
$toolPs.Add_Click({ try { Start-Process powershell.exe } catch { } })

$catTools.Items.Add($toolFlushDns) | Out-Null
$catTools.Items.Add($toolDevices)  | Out-Null
$catTools.Items.Add((New-Object System.Windows.Controls.Separator)) | Out-Null
$catTools.Items.Add($toolNcpa)     | Out-Null
$catTools.Items.Add($toolNetSet)   | Out-Null
$catTools.Items.Add($toolResmon)   | Out-Null
$catTools.Items.Add($toolTaskMgr)  | Out-Null
$catTools.Items.Add((New-Object System.Windows.Controls.Separator)) | Out-Null
$catTools.Items.Add($toolCmd)      | Out-Null
$catTools.Items.Add($toolPs)       | Out-Null
$menu.Items.Add($catTools) | Out-Null

$menu.Items.Add((New-Object System.Windows.Controls.Separator)) | Out-Null

# --- 6. MONITORING & ALERTS ---
$catMon = New-Object System.Windows.Controls.MenuItem
$catMon.Header = 'Monitoring & Alerts'

$monToggleLat = New-Object System.Windows.Controls.MenuItem
$monToggleLat.Header      = 'Enable Latency Monitoring'
$monToggleLat.IsCheckable = $true
$monToggleLat.Add_Click({
    if ($monToggleLat.IsChecked) {
        $restore = if ($script:Config.LastPingTarget -and $script:Config.LastPingTarget -notin 'Off','Disabled') { $script:Config.LastPingTarget } else { 'Gateway' }
        $script:Config.PingTarget = $restore
        $script:currentPing = $null
    } else {
        if ($script:Config.PingTarget -and $script:Config.PingTarget -notin 'Off','Disabled') {
            $script:Config.LastPingTarget = $script:Config.PingTarget
        }
        $script:Config.PingTarget = 'Off'
        $script:currentPing = -2
    }
    Save-Config
    Update-PingMenuChecks
})

$monToggleLoss = New-Object System.Windows.Controls.MenuItem
$monToggleLoss.Header      = 'Enable Packet Loss Monitoring'
$monToggleLoss.IsCheckable = $true
$monToggleLoss.Add_Click({
    $script:Config.PacketLossMonitoringEnabled = $monToggleLoss.IsChecked
    if (-not $script:Config.PacketLossMonitoringEnabled) {
        $script:qualityPingHistory.Clear()
    }
    Save-Config
})

$monLatThresh = New-Object System.Windows.Controls.MenuItem
$monLatThresh.Add_Click({
    try {
        $in = [Microsoft.VisualBasic.Interaction]::InputBox("Alert when latency exceeds (ms):", "NetSpeedTaskbar - Latency Threshold", [string]$script:Config.AlertPingThresholdMs)
        $v = 0
        if ([int]::TryParse($in.Trim(), [ref]$v) -and $v -ge 10) {
            $script:Config.AlertPingThresholdMs = $v
            $script:Config.AlertPingEnabled     = $true
            Save-Config
            if ($script:updateSmartAlertsMenuAction) { & $script:updateSmartAlertsMenuAction }
        }
    } catch { }
})

$monLossThresh = New-Object System.Windows.Controls.MenuItem
$monLossThresh.Add_Click({
    try {
        $in = [Microsoft.VisualBasic.Interaction]::InputBox("Alert when packet loss exceeds (%):", "NetSpeedTaskbar - Packet Loss Threshold", [string]$script:Config.AlertLossThresholdPct)
        $v = 0.0
        if ([double]::TryParse($in.Trim(), [System.Globalization.NumberStyles]::Float, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$v) -and $v -gt 0 -and $v -le 100) {
            $script:Config.AlertLossThresholdPct = $v
            $script:Config.AlertLossEnabled      = $true
            Save-Config
            if ($script:updateSmartAlertsMenuAction) { & $script:updateSmartAlertsMenuAction }
        }
    } catch { }
})

$monConfigAlerts = New-Object System.Windows.Controls.MenuItem
$monConfigAlerts.Header = 'Configure Connection Alerts...'
$monConfigAlerts.Add_Click({ Show-SmartAlertsWindow })

$monEventHist = New-Object System.Windows.Controls.MenuItem
$monEventHist.Header = 'Connection Event History...'
$monEventHist.Add_Click({ Show-AdvancedAnalyticsWindow 'Events' })

$catMon.Add_SubmenuOpened({
    $monToggleLat.IsChecked  = ($script:Config.PingTarget -notin 'Off','Disabled')
    $monToggleLoss.IsChecked = [bool]$script:Config.PacketLossMonitoringEnabled
    $monLatThresh.Header     = "Configure Latency Threshold ($($script:Config.AlertPingThresholdMs) ms)..."
    $monLossThresh.Header    = ("Configure Packet Loss Threshold ({0:0.#}%)..." -f $script:Config.AlertLossThresholdPct)
})

$catMon.Items.Add($monToggleLat)    | Out-Null
$catMon.Items.Add($monToggleLoss)   | Out-Null
$catMon.Items.Add((New-Object System.Windows.Controls.Separator)) | Out-Null
$catMon.Items.Add($menuPing)        | Out-Null
$catMon.Items.Add($monLatThresh)    | Out-Null
$catMon.Items.Add($monLossThresh)   | Out-Null
$catMon.Items.Add($monConfigAlerts) | Out-Null
$catMon.Items.Add($menuSmartAlerts) | Out-Null
$catMon.Items.Add((New-Object System.Windows.Controls.Separator)) | Out-Null
$catMon.Items.Add($monEventHist)    | Out-Null
$menu.Items.Add($catMon) | Out-Null

# --- 7. DATA CAP MANAGEMENT ---
$catCap = New-Object System.Windows.Controls.MenuItem
$catCap.Header = 'Data Cap Management'

$capProgressItem = New-Object System.Windows.Controls.MenuItem
$capProgressItem.IsEnabled = $false

$catCap.Add_SubmenuOpened({
    $capBytes   = Get-DataCapBytes
    $capDisplay = Get-DataCapDisplay
    $usedBytes  = if ($script:Config.DataCapPeriod -eq 'Daily') {
        $script:Config.DailyRxBytes + $script:Config.DailyTxBytes
    } else {
        $script:Config.MonthlyRxBytes + $script:Config.MonthlyTxBytes
    }
    if ($capBytes -gt 0) {
        $pct = ($usedBytes / $capBytes) * 100.0
        $capProgressItem.Header = ("{0} Progress: {1} / {2} ({3:0.1}%)" -f $script:Config.DataCapPeriod, (Format-DataSize $usedBytes), $capDisplay, $pct)
    } else {
        $capProgressItem.Header = "Usage Progress: Unlimited (Cap Disabled)"
    }

    # Keep preset & period checkmarks synchronized
    $curVal  = if ($script:Config.DataCapValue -gt 0) { [double]$script:Config.DataCapValue } else { [double]$script:Config.DataCapGB }
    $curUnit = if ($script:Config.DataCapUnit) { $script:Config.DataCapUnit } else { 'GB' }
    foreach ($sub in $menuCapPresetsGB.Items) {
        if ($sub -is [System.Windows.Controls.MenuItem] -and $sub.Tag) {
            $tv = [double]$sub.Tag.Val
            $sub.IsChecked = if ($tv -eq 0) { ($curVal -le 0) } else { ($curUnit -eq 'GB' -and $curVal -eq $tv) }
        }
    }
    foreach ($sub in $menuCapPresetsMB.Items) {
        if ($sub -is [System.Windows.Controls.MenuItem] -and $sub.Tag) {
            $sub.IsChecked = ($curUnit -eq 'MB' -and $curVal -eq [double]$sub.Tag.Val)
        }
    }
    foreach ($sub in $menuCapPeriod.Items) {
        if ($sub -is [System.Windows.Controls.MenuItem] -and $sub.Tag) {
            $sub.IsChecked = ($sub.Tag -eq $script:Config.DataCapPeriod)
        }
    }
})

$catCap.Items.Add($menuSetCapDirect) | Out-Null
$catCap.Items.Add($menuCapPeriod)    | Out-Null
$catCap.Items.Add($menuCapPresetsGB) | Out-Null
$catCap.Items.Add($menuCapPresetsMB) | Out-Null
$catCap.Items.Add((New-Object System.Windows.Controls.Separator)) | Out-Null
$catCap.Items.Add($capProgressItem)  | Out-Null
$catCap.Items.Add((New-Object System.Windows.Controls.Separator)) | Out-Null
$catCap.Items.Add($itemResetToday)   | Out-Null
$catCap.Items.Add($itemResetMonth)   | Out-Null
$catCap.Items.Add($itemResetSession) | Out-Null
$menu.Items.Add($catCap) | Out-Null

# --- 8. APPEARANCE & LAYOUT ---
$catAppear = New-Object System.Windows.Controls.MenuItem
$catAppear.Header = 'Appearance & Layout'

$menuThemes.Header = 'Colour Themes'
$menuLayout.Header = 'Layout Mode'
$menuSize.Header   = 'Text Size'

$catAppear.Items.Add($menuThemes)       | Out-Null
$catAppear.Items.Add($menuLayout)       | Out-Null
$catAppear.Items.Add($menuSize)         | Out-Null
$catAppear.Items.Add($menuOpacity)      | Out-Null

# Taskbar Speed Bar & ISP Plan Speed Submenu
$menuSpeedBar = New-Object System.Windows.Controls.MenuItem
$menuSpeedBar.Header      = 'Taskbar Speed Bar'
$menuSpeedBar.IsCheckable = $true
$menuSpeedBar.IsChecked   = [bool]$script:Config.ShowSpeedBar
$menuSpeedBar.ToolTip     = 'Show a subtle ISP-scaled horizontal bandwidth bar beneath the numbers'
$menuSpeedBar.Add_Click({
    $script:Config.ShowSpeedBar = $menuSpeedBar.IsChecked
    Save-Config
    if ($speedBarTrack) {
        $speedBarTrack.Visibility = if ($script:Config.ShowSpeedBar) { [System.Windows.Visibility]::Visible } else { [System.Windows.Visibility]::Collapsed }
    }
})

$menuIspPlan = New-Object System.Windows.Controls.MenuItem
$menuIspPlan.Header = 'ISP Plan Speed (Speed Bar Scale)'
$ispPresets = @(
    @{ Val = 25;   Name = '25 Mbps' },
    @{ Val = 50;   Name = '50 Mbps' },
    @{ Val = 100;  Name = '100 Mbps (Default)' },
    @{ Val = 250;  Name = '250 Mbps' },
    @{ Val = 500;  Name = '500 Mbps' },
    @{ Val = 1000; Name = '1 Gbps (1000 Mbps)' },
    @{ Val = 2500; Name = '2.5 Gbps (2500 Mbps)' }
)
foreach ($ip in $ispPresets) {
    $mi = New-Object System.Windows.Controls.MenuItem
    $mi.Header = $ip.Name; $mi.Tag = [double]$ip.Val
    $mi.Add_Click({
        param($s, $e)
        $script:Config.IspPlanMbps = [double]$s.Tag
        Save-Config
    })
    $menuIspPlan.Items.Add($mi) | Out-Null
}
$itemIspCustom = New-Object System.Windows.Controls.MenuItem
$itemIspCustom.Header = 'Custom Plan Speed (Mbps)...'
$itemIspCustom.Tag    = 'Custom'
$itemIspCustom.Add_Click({
    try {
        $in = [Microsoft.VisualBasic.Interaction]::InputBox("Enter your ISP plan download speed in Mbps (e.g. 50, 100, 500, 1000):", "NetSpeedTaskbar - ISP Plan Speed", [string]$script:Config.IspPlanMbps)
        $v = 0.0
        if ([double]::TryParse($in.Trim(), [System.Globalization.NumberStyles]::Float, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$v) -and $v -ge 1) {
            $script:Config.IspPlanMbps = $v
            Save-Config
        }
    } catch { }
})
$menuIspPlan.Items.Add((New-Object System.Windows.Controls.Separator)) | Out-Null
$menuIspPlan.Items.Add($itemIspCustom) | Out-Null
$menuIspPlan.Add_SubmenuOpened({
    $cur = [double]$script:Config.IspPlanMbps
    $matched = $false
    foreach ($sub in $menuIspPlan.Items) {
        if ($sub -is [System.Windows.Controls.MenuItem] -and $sub.Tag -is [double]) {
            $isEq = ([Math]::Abs([double]$sub.Tag - $cur) -lt 0.1)
            $sub.IsChecked = $isEq
            if ($isEq) { $matched = $true }
        }
    }
    $itemIspCustom.IsChecked = (-not $matched)
})

$catAppear.Items.Add($menuSpeedBar)     | Out-Null
$catAppear.Items.Add($menuIspPlan)      | Out-Null
$catAppear.Items.Add((New-Object System.Windows.Controls.Separator)) | Out-Null
$catAppear.Items.Add($menuLock)         | Out-Null

$menuAutoDock = New-Object System.Windows.Controls.MenuItem
$menuAutoDock.Header      = 'Auto-Dock Next to System Tray'
$menuAutoDock.IsCheckable = $true
$menuAutoDock.IsChecked   = [bool]$script:Config.AutoDockToTray
$menuAutoDock.ToolTip     = 'Tracks Shell_TrayWnd & TrayNotifyWnd bounds and automatically nudges beside the system tray'
$menuAutoDock.Add_Click({
    $script:Config.AutoDockToTray = $menuAutoDock.IsChecked
    Save-Config
    if ($script:Config.AutoDockToTray) {
        Update-SmartAutoDock $true
    }
})
$catAppear.Items.Add($menuAutoDock)     | Out-Null
$catAppear.Items.Add($menuSnap)         | Out-Null
$catAppear.Items.Add($menuPinMonitor)   | Out-Null
$catAppear.Items.Add((New-Object System.Windows.Controls.Separator)) | Out-Null
$catAppear.Items.Add($menuAutoHideFs)   | Out-Null
$catAppear.Items.Add($menuClickThrough) | Out-Null
$catAppear.Items.Add($menuTrayIcon)     | Out-Null
$catAppear.Items.Add($menuShowWidget)   | Out-Null
$menu.Items.Add($catAppear) | Out-Null

$menu.Items.Add((New-Object System.Windows.Controls.Separator)) | Out-Null

# --- 9. APPLICATION ---
$catApp = New-Object System.Windows.Controls.MenuItem
$catApp.Header = 'Application'

$appSettingsSub = New-Object System.Windows.Controls.MenuItem
$appSettingsSub.Header = 'Settings'
$itemOpenSettingsPage = New-Object System.Windows.Controls.MenuItem
$itemOpenSettingsPage.Header = 'Open Settings Page...'
$itemOpenSettingsPage.Add_Click({ Show-UnifiedDashboardWindow -Page 'Settings' })
$appSettingsSub.Items.Add($itemOpenSettingsPage) | Out-Null
$appSettingsSub.Items.Add((New-Object System.Windows.Controls.Separator)) | Out-Null
$appSettingsSub.Items.Add($menuRate)    | Out-Null
$appSettingsSub.Items.Add($menuActions) | Out-Null
# Global Hotkeys (Ctrl+Alt+N Dashboard, Ctrl+Alt+M Mini Dashboard, Ctrl+Alt+D Diagnostics, Ctrl+Alt+W Toggle Widget)
function Update-GlobalHotkeys([bool]$enabled) {
    if ($script:hwnd -eq [IntPtr]::Zero) { return }
    # Always unregister first to avoid duplicate registrations
    foreach ($hkId in @(9001, 9002, 9003, 9004)) {
        try { [Win32]::UnregisterHotKey($script:hwnd, $hkId) | Out-Null } catch { }
    }
    if ($enabled) {
        $mods = [Win32]::MOD_CONTROL -bor [Win32]::MOD_ALT -bor [Win32]::MOD_NOREPEAT
        try { [Win32]::RegisterHotKey($script:hwnd, 9001, $mods, 0x4E) | Out-Null } catch { } # Ctrl+Alt+N -> Dashboard
        try { [Win32]::RegisterHotKey($script:hwnd, 9002, $mods, 0x4D) | Out-Null } catch { } # Ctrl+Alt+M -> Mini Dashboard
        try { [Win32]::RegisterHotKey($script:hwnd, 9003, $mods, 0x44) | Out-Null } catch { } # Ctrl+Alt+D -> Diagnostics
        try { [Win32]::RegisterHotKey($script:hwnd, 9004, $mods, 0x57) | Out-Null } catch { } # Ctrl+Alt+W -> Toggle Widget
    }
}

function Invoke-IpcCommand([string]$cmd) {
    if ([string]::IsNullOrWhiteSpace($cmd)) { return }
    switch ($cmd.Trim().ToLower()) {
        '--toggle-widget'         { Set-TaskbarWidgetVisible (-not [bool]$script:Config.ShowTaskbarWidget) $true }
        '--toggle-mini-dashboard' { Set-MiniDashboardVisible (-not [bool]$script:Config.ShowMiniDashboard) $true }
        '--open-dashboard'        { Show-UnifiedDashboardWindow }
        '--dashboard'             { Show-UnifiedDashboardWindow }
        '--run-diagnostics'       { Show-UnifiedDashboardWindow -Page 'Diagnostics' -DiagTest 'Full' }
        '--flush-dns'             { Invoke-FlushDnsCache }
        '--check-health'          { Start-HealthMonitorSample $true }
        '--snap'                  { Snap-ToPrimaryTaskbar }
        '--devices'               { Show-UnifiedDashboardWindow -Page 'Devices' }
    }
}

$script:ipcListenTask = $null
function Poll-IpcPipeServer {
    try {
        if ($null -eq $script:ipcListenTask) {
            $script:ipcListenTask = [Win32]::WaitForPipeCommandAsync($script:IpcPipeName)
            return
        }
        if ($script:ipcListenTask.IsCompleted) {
            $cmd = ''
            try {
                if (-not $script:ipcListenTask.IsFaulted -and -not $script:ipcListenTask.IsCanceled) {
                    $cmd = [string]$script:ipcListenTask.Result
                }
            } catch { }
            $script:ipcListenTask = [Win32]::WaitForPipeCommandAsync($script:IpcPipeName)
            if (-not [string]::IsNullOrWhiteSpace($cmd)) {
                Invoke-IpcCommand $cmd
            }
        }
    } catch { }
}

$menuGlobalHotkeys = New-Object System.Windows.Controls.MenuItem
$menuGlobalHotkeys.Header      = 'Enable Global Hotkeys (Ctrl+Alt+N/M/D/W)'
$menuGlobalHotkeys.IsCheckable = $true
$menuGlobalHotkeys.IsChecked   = [bool]$script:Config.GlobalHotkeysEnabled
$menuGlobalHotkeys.ToolTip     = 'Ctrl+Alt+N: Dashboard | Ctrl+Alt+M: Mini Dashboard | Ctrl+Alt+D: Diagnostics | Ctrl+Alt+W: Toggle Widget'
$menuGlobalHotkeys.Add_Click({
    $script:Config.GlobalHotkeysEnabled = $menuGlobalHotkeys.IsChecked
    Update-GlobalHotkeys $script:Config.GlobalHotkeysEnabled
    Save-Config
})

$appSettingsSub.Items.Add($menuGlobalHotkeys) | Out-Null
$appSettingsSub.Items.Add((New-Object System.Windows.Controls.Separator)) | Out-Null
$appSettingsSub.Items.Add($menuReset)   | Out-Null

$itemAbout = New-Object System.Windows.Controls.MenuItem
$itemAbout.Header = 'About NetSpeedTaskbar'
$itemAbout.Add_Click({ Show-AboutWindow })

$catApp.Items.Add($appSettingsSub) | Out-Null
$catApp.Items.Add($menuStartup)    | Out-Null
$catApp.Items.Add($itemAbout)      | Out-Null
$catApp.Items.Add((New-Object System.Windows.Controls.Separator)) | Out-Null
$catApp.Items.Add($menuExit)       | Out-Null
$menu.Items.Add($catApp) | Out-Null

# Clean up mutex, runspaces, hooks, and ping resources when window closes
$win.Add_Closed({
    try {
        Save-Config
        Stop-RunningDiagnostics
        if ($script:publicIpPs) {
            try { $script:publicIpPs.Dispose() } catch { }
            $script:publicIpPs = $null
        }
        if ($script:diagWindow -and $script:diagWindow.IsLoaded) {
            try { $script:diagWindow.Close() } catch { }
        }
        Stop-UnifiedDiagnostics
        if ($script:dashWindow -and $script:dashWindow.IsLoaded) {
            try { $script:dashWindow.Close() } catch { }
        }
        if ($script:tcpConnPs) {
            try { $script:tcpConnPs.Dispose() } catch { }
            $script:tcpConnPs = $null
        }
        if ($script:appUsageDirty) { Save-AppUsage }
        if ($script:appHistoryWindow -and $script:appHistoryWindow.IsLoaded) {
            try { $script:appHistoryWindow.Close() } catch { }
        }
        if ($script:smartAlertWindow -and $script:smartAlertWindow.IsLoaded) {
            try { $script:smartAlertWindow.Close() } catch { }
        }
        if ($script:miniDashWindow -and $script:miniDashWindow.IsLoaded) {
            try { $script:miniDashWindow.Close() } catch { }
        }
        if ($script:analyticsWindow -and $script:analyticsWindow.IsLoaded) {
            try { $script:analyticsWindow.Close() } catch { }
        }
        if ($script:topConsumerPs) {
            $script:topConsumerPs.Dispose()
            $script:topConsumerPs = $null
        }
        if ($script:healthPs) {
            $script:healthPs.Dispose()
            $script:healthPs = $null
        }
        if ($script:appMutex) {
            $script:appMutex.ReleaseMutex()
            $script:appMutex.Dispose()
        }
        if ($script:pingObj) {
            $script:pingObj.Dispose()
        }
        if ($script:capNotifyTimer) {
            $script:capNotifyTimer.Stop()
            $script:capNotifyTimer = $null
        }
        if ($script:capNotifyIcon) {
            $script:capNotifyIcon.Visible = $false
            $script:capNotifyIcon.Dispose()
            $script:capNotifyIcon = $null
        }
        if ($script:trayIcon) {
            $script:trayIcon.Visible = $false
            $script:trayIcon.Dispose()
            $script:trayIcon = $null
        }
        if ($script:hWinEventHook -and $script:hWinEventHook -ne [IntPtr]::Zero) {
            [Win32]::UnhookWinEvent($script:hWinEventHook) | Out-Null
            $script:hWinEventHook = [IntPtr]::Zero
        }
        if ($script:displayReconcileTimer) {
            $script:displayReconcileTimer.Stop()
            $script:displayReconcileTimer = $null
        }
        if ($script:displaySettingsHandler) {
            try { [Microsoft.Win32.SystemEvents]::remove_DisplaySettingsChanged($script:displaySettingsHandler) } catch { }
            $script:displaySettingsHandler = $null
        }
        if ($script:powerModeHandler) {
            try { [Microsoft.Win32.SystemEvents]::remove_PowerModeChanged($script:powerModeHandler) } catch { }
            $script:powerModeHandler = $null
        }
        Stop-LanDeviceWork
        if ($script:hwndSource -and $script:wndProcHook) {
            try { $script:hwndSource.RemoveHook($script:wndProcHook) } catch { }
        }
        Update-GlobalHotkeys $false
    } catch { }
})

$container.ContextMenu = $menu

# ------------------------------------------------------------------------------
# 9. Taskbar Attachment, Display Change Hooks & Anti-Minimization (Win32 Hooking)
# ------------------------------------------------------------------------------
$script:hwnd = [IntPtr]::Zero
$script:hWinEventHook = [IntPtr]::Zero
$script:winEventDelegate = $null
$script:hwndSource = $null
$script:wndProcHook = $null

$win.Add_SourceInitialized({
    $helper = New-Object System.Windows.Interop.WindowInteropHelper($win)
    $script:hwnd = $helper.Handle

    # Apply WS_EX_TOOLWINDOW (immune to Win+D show desktop) + WS_EX_NOACTIVATE (no focus steal) + WS_EX_TOPMOST
    $exStyle = [Win32]::GetWindowLong($script:hwnd, [Win32]::GWL_EXSTYLE)
    $newExStyle = [IntPtr]($exStyle.ToInt64() -bor [Win32]::WS_EX_TOOLWINDOW -bor [Win32]::WS_EX_NOACTIVATE -bor [Win32]::WS_EX_TOPMOST)
    [Win32]::SetWindowLong($script:hwnd, [Win32]::GWL_EXSTYLE, $newExStyle) | Out-Null

    # Apply saved Click-Through, System Tray Icon, and Taskbar Widget visibility settings
    if ($script:Config.ClickThrough) {
        Apply-ClickThroughStyle $true
    }
    if ($script:Config.ShowTrayIcon) {
        Set-TrayIconVisible $true $false
    }
    if (-not $script:Config.ShowTaskbarWidget) {
        $win.Visibility = [System.Windows.Visibility]::Hidden
    }
    if ($script:Config.ShowMiniDashboard) {
        Show-MiniDashboardWindow
    }

    # Hook WM_DISPLAYCHANGE (0x007E), WM_DPICHANGED (0x02E0) & WM_HOTKEY (0x0312)
    try {
        $script:hwndSource = [System.Windows.Interop.HwndSource]::FromHwnd($script:hwnd)
        if ($script:hwndSource) {
            $script:wndProcHook = [System.Windows.Interop.HwndSourceHook]{
                param([IntPtr]$hwnd, [int]$msg, [IntPtr]$wParam, [IntPtr]$lParam, [ref]$handled)
                if ($msg -eq 0x007E -or $msg -eq 0x02E0) {
                    Schedule-MonitorReconcile
                } elseif ($msg -eq [Win32]::WM_HOTKEY) {
                    switch ($wParam.ToInt32()) {
                        9001 { Show-UnifiedDashboardWindow }
                        9002 { Set-MiniDashboardVisible (-not [bool]$script:Config.ShowMiniDashboard) $true }
                        9003 { Show-UnifiedDashboardWindow -Page 'Diagnostics' -DiagTest 'Full' }
                        9004 { Set-TaskbarWidgetVisible (-not [bool]$script:Config.ShowTaskbarWidget) $true }
                    }
                    $handled.Value = $true
                }
                return [IntPtr]::Zero
            }
            $script:hwndSource.AddHook($script:wndProcHook)
        }
    } catch { }

    if ($script:Config.GlobalHotkeysEnabled) {
        Update-GlobalHotkeys $true
    }
    Poll-IpcPipeServer
    if ($script:StartupCliCommand) {
        $win.Dispatcher.BeginInvoke([Action]{ Invoke-IpcCommand $script:StartupCliCommand }) | Out-Null
    }

    # Reassert HWND_TOPMOST over taskbar
    if (-not $script:isAutoHidden -and $script:Config.ShowTaskbarWidget) {
        [Win32]::ForceTopmost($script:hwnd)
    }

    # Global Foreground Event Hook:
    # Check fullscreen auto-hide and maintain topmost when not auto-hidden
    try {
        $script:winEventDelegate = [Win32+WinEventDelegate]{
            param($hHook, $eventType, $hwnd, $idObject, $idChild, $dwEventThread, $dwmsEventTime)
            try {
                Update-FullscreenAutoHide
                if ($script:hwnd -and $script:hwnd -ne [IntPtr]::Zero -and -not $script:isAutoHidden -and $script:Config.ShowTaskbarWidget) {
                    [Win32]::ForceTopmost($script:hwnd)
                }
            } catch { }
        }
        $script:hWinEventHook = [Win32]::SetWinEventHook(
            [Win32]::EVENT_SYSTEM_FOREGROUND,
            [Win32]::EVENT_SYSTEM_FOREGROUND,
            [IntPtr]::Zero,
            $script:winEventDelegate,
            0,
            0,
            [Win32]::WINEVENT_OUTOFCONTEXT
        )
    } catch { }
})

$win.Add_Deactivated({
    try {
        if ($script:hwnd -and $script:hwnd -ne [IntPtr]::Zero -and -not $script:isAutoHidden -and $script:Config.ShowTaskbarWidget) {
            [Win32]::ForceTopmost($script:hwnd)
        }
    } catch { }
})

# ------------------------------------------------------------------------------
# 10. Live Network Speed Measurement & Updates
# ------------------------------------------------------------------------------
function Get-TargetInterfaces {
    $all = [Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces()

    # 1. 'All' mode: sum across active physical adapters only (prevents VPN/vSwitch double-counting)
    if ($script:Config.Adapter -eq 'All') {
        $phys = @($all | Where-Object {
            $_.OperationalStatus -eq 'Up' -and
            $_.NetworkInterfaceType -ne 'Loopback' -and
            (Get-AdapterCategory $_) -eq 'Physical'
        })
        if ($phys.Count -gt 0) { return $phys }
        return @($all | Where-Object {
            $_.OperationalStatus -eq 'Up' -and
            $_.NetworkInterfaceType -ne 'Loopback' -and
            (Get-AdapterCategory $_) -eq 'VPN'
        })
    }

    # 2. Specific adapter selected by name or ID
    if ($script:Config.Adapter -and $script:Config.Adapter -ne 'Auto') {
        $matched = @($all | Where-Object { ($_.Name -eq $script:Config.Adapter -or $_.Id -eq $script:Config.Adapter) -and $_.OperationalStatus -eq 'Up' })
        if ($matched.Count -gt 0) { return $matched }
        return @()
    }

    # 3. 'Auto' mode: intelligent active internet adapter discovery
    # Priority: Physical+Gateway (3) > VPN+Gateway (2) > Physical (1) > Virtual (0)
    $candidates = @()
    foreach ($n in $all) {
        if ($n.OperationalStatus -eq 'Up' -and $n.NetworkInterfaceType -ne 'Loopback') {
            $cat = Get-AdapterCategory $n
            try {
                $gw = $n.GetIPProperties().GatewayAddresses | Where-Object {
                    $_.Address.ToString() -ne '0.0.0.0' -and $_.Address.ToString() -ne '::'
                }
                if ($gw -and $cat -eq 'Physical') {
                    # Optimal: active physical adapter with an active gateway (avoids VPN double-counting)
                    return @($n)
                }
                if ($gw -and $cat -eq 'VPN') {
                    $candidates += @{ Iface = $n; Priority = 2 }
                } elseif ($cat -eq 'Physical') {
                    $candidates += @{ Iface = $n; Priority = 1 }
                } else {
                    $candidates += @{ Iface = $n; Priority = 0 }
                }
            } catch {
                $candidates += @{ Iface = $n; Priority = 0 }
            }
        }
    }

    if ($candidates.Count -gt 0) {
        $best = ($candidates | Sort-Object Priority -Descending)[0]
        return @($best.Iface)
    }

    return @()
}

function Get-NetworkTotals {
    $rx = 0L; $tx = 0L
    $interfaces = Get-TargetInterfaces
    $idList = New-Object 'System.Collections.Generic.List[string]'
    foreach ($n in $interfaces) {
        $idList.Add([string]$n.Id)
        try {
            # GetIPStatistics() combines IPv4 + IPv6 interface byte counters
            $s = $n.GetIPStatistics()
            $rx += [long]$s.BytesReceived
            $tx += [long]$s.BytesSent
        } catch {
            try {
                $s = $n.GetIPv4Statistics()
                $rx += [long]$s.BytesReceived
                $tx += [long]$s.BytesSent
            } catch { }
        }
    }
    $idList.Sort()
    $ifaceKey = $idList -join ';'
    return @($rx, $tx, $ifaceKey)
}

function Format-DataSize([long]$bytes) {
    if ($bytes -ge 1TB) {
        return ('{0:N2} TB' -f ($bytes / 1TB))
    } elseif ($bytes -ge 1GB) {
        return ('{0:N2} GB' -f ($bytes / 1GB))
    } elseif ($bytes -ge 1MB) {
        return ('{0:N1} MB' -f ($bytes / 1MB))
    } elseif ($bytes -ge 1KB) {
        return ('{0:N0} KB' -f ($bytes / 1KB))
    } else {
        return ('{0:N0} B' -f $bytes)
    }
}

function Format-Speed([double]$bytesPerSec) {
    if ($script:Config.SpeedUnit -eq 'Bits') {
        $bps = $bytesPerSec * 8
        if ($bps -ge 1000000000) {
            return @{ Val = ('{0:N2}' -f ($bps / 1000000000)); Unit = ' Gbps' }
        } elseif ($bps -ge 100000000) {
            return @{ Val = ('{0:N0}' -f ($bps / 1000000)); Unit = ' Mbps' }
        } elseif ($bps -ge 10000000) {
            return @{ Val = ('{0:N1}' -f ($bps / 1000000)); Unit = ' Mbps' }
        } elseif ($bps -ge 1000000) {
            return @{ Val = ('{0:N2}' -f ($bps / 1000000)); Unit = ' Mbps' }
        } elseif ($bps -ge 100000) {
            return @{ Val = ('{0:N0}' -f ($bps / 1000)); Unit = ' Kbps' }
        } elseif ($bps -ge 1000) {
            return @{ Val = ('{0:N1}' -f ($bps / 1000)); Unit = ' Kbps' }
        } else {
            return @{ Val = '0.0'; Unit = ' Kbps' }
        }
    } else {
        if ($bytesPerSec -ge 1GB) {
            return @{ Val = ('{0:N2}' -f ($bytesPerSec / 1GB)); Unit = ' GB/s' }
        } elseif ($bytesPerSec -ge 10MB) {
            return @{ Val = ('{0:N1}' -f ($bytesPerSec / 1MB)); Unit = ' MB/s' }
        } elseif ($bytesPerSec -ge 1MB) {
            return @{ Val = ('{0:N2}' -f ($bytesPerSec / 1MB)); Unit = ' MB/s' }
        } elseif ($bytesPerSec -ge 100KB) {
            return @{ Val = ('{0:N0}' -f ($bytesPerSec / 1KB)); Unit = ' KB/s' }
        } elseif ($bytesPerSec -ge 1KB) {
            return @{ Val = ('{0:N1}' -f ($bytesPerSec / 1KB)); Unit = ' KB/s' }
        } else {
            return @{ Val = '0.0'; Unit = ' KB/s' }
        }
    }
}

$script:sessionRxBytes = 0L
$script:sessionTxBytes = 0L
$script:prevTotals     = Get-NetworkTotals
$script:prevIfaceKey   = [string]$script:prevTotals[2]
$script:justResumed    = $false
$script:stopwatch      = [System.Diagnostics.Stopwatch]::StartNew()
$script:tickCounter    = 0

$script:alertWarnTriggered     = $false
$script:alertExceededTriggered = $false

# Initialize Daily & Monthly dates on startup
$todayStr = [DateTime]::Now.ToString('yyyy-MM-dd')
$monthStr = [DateTime]::Now.ToString('yyyy-MM')

if ($script:Config.DailyUsageDate -ne $todayStr) {
    $script:Config.DailyUsageDate = $todayStr
    $script:Config.DailyRxBytes   = 0L
    $script:Config.DailyTxBytes   = 0L
}

if ($script:Config.MonthlyUsageMonth -ne $monthStr) {
    $script:Config.MonthlyUsageMonth = $monthStr
    $script:Config.MonthlyRxBytes    = 0L
    $script:Config.MonthlyTxBytes    = 0L
}

$script:capNotifyIcon  = $null
$script:capNotifyTimer = $null

function Show-CapNotification([string]$title, [string]$msg, [string]$icon = 'Warning') {
    try {
        $tipIcon = if ($icon -eq 'Error') {
            [System.Windows.Forms.ToolTipIcon]::Error
        } elseif ($icon -eq 'Info') {
            [System.Windows.Forms.ToolTipIcon]::Info
        } else {
            [System.Windows.Forms.ToolTipIcon]::Warning
        }
        # Reuse persistent System Tray Icon when visible to avoid duplicate tray icons
        if ($script:trayIcon -and $script:trayIcon.Visible) {
            $script:trayIcon.ShowBalloonTip(7000, $title, $msg, $tipIcon)
            return
        }
        if ($null -eq $script:capNotifyIcon) {
            $script:capNotifyIcon = New-Object System.Windows.Forms.NotifyIcon
            $script:capNotifyIcon.Icon = [System.Drawing.SystemIcons]::Warning
        }
        $script:capNotifyIcon.Visible = $true
        $script:capNotifyIcon.ShowBalloonTip(7000, $title, $msg, $tipIcon)

        if ($null -eq $script:capNotifyTimer) {
            $script:capNotifyTimer = New-Object System.Windows.Threading.DispatcherTimer
            $script:capNotifyTimer.Interval = [TimeSpan]::FromSeconds(8)
            $script:capNotifyTimer.Add_Tick({
                try {
                    if ($null -ne $script:capNotifyTimer) {
                        $script:capNotifyTimer.Stop()
                    }
                    if ($null -ne $script:capNotifyIcon) {
                        $script:capNotifyIcon.Visible = $false
                    }
                } catch { }
            })
        } else {
            $script:capNotifyTimer.Stop()
        }
        $script:capNotifyTimer.Start()
    } catch { }
}

function Check-DataCapAlert {
    $capBytes = Get-DataCapBytes
    if ($capBytes -le 0) {
        $script:alertWarnTriggered     = $false
        $script:alertExceededTriggered = $false
        return
    }

    $usedBytes = if ($script:Config.DataCapPeriod -eq 'Daily') {
        $script:Config.DailyRxBytes + $script:Config.DailyTxBytes
    } else {
        $script:Config.MonthlyRxBytes + $script:Config.MonthlyTxBytes
    }

    $pct = ($usedBytes / $capBytes) * 100
    $capDisplay = Get-DataCapDisplay
    $periodName = if ($script:Config.DataCapPeriod -eq 'Daily') { 'daily' } else { 'monthly' }

    if ($pct -ge 100.0 -and -not $script:alertExceededTriggered) {
        $script:alertExceededTriggered = $true
        $script:alertWarnTriggered     = $true
        $usedFmt = Format-DataSize $usedBytes
        Show-CapNotification "NetSpeedTaskbar - Data Cap Exceeded!" "You have reached 100% of your $capDisplay $periodName data cap ($usedFmt used)." 'Error'
    } elseif (($pct -ge 90.0 -or $usedBytes -gt ($capBytes * 0.9)) -and -not $script:alertWarnTriggered) {
        $script:alertWarnTriggered = $true
        $usedFmt = Format-DataSize $usedBytes
        Show-CapNotification "NetSpeedTaskbar - Data Cap Alarm (90%)" "Warning: You have reached 90% of your $capDisplay $periodName cap ($usedFmt used). Speed display turned RED." 'Warning'
    }
}

function Update-DataUsage([long]$deltaRx, [long]$deltaTx) {
    $todayNow   = [DateTime]::Now.ToString('yyyy-MM-dd')
    $monthNow   = [DateTime]::Now.ToString('yyyy-MM')
    $rolledOver = $false

    # Rollover Daily even when idle (0 bytes transferred across midnight)
    if ($script:Config.DailyUsageDate -ne $todayNow) {
        $script:Config.DailyUsageDate  = $todayNow
        $script:Config.DailyRxBytes    = 0L
        $script:Config.DailyTxBytes    = 0L
        $rolledOver = $true
        if ($script:Config.DataCapPeriod -eq 'Daily') {
            $script:alertWarnTriggered     = $false
            $script:alertExceededTriggered = $false
        }
    }

    # Rollover Monthly even when idle (0 bytes transferred across month boundary)
    if ($script:Config.MonthlyUsageMonth -ne $monthNow) {
        $script:Config.MonthlyUsageMonth = $monthNow
        $script:Config.MonthlyRxBytes    = 0L
        $script:Config.MonthlyTxBytes    = 0L
        $rolledOver = $true
        if ($script:Config.DataCapPeriod -ne 'Daily') {
            $script:alertWarnTriggered     = $false
            $script:alertExceededTriggered = $false
        }
    }

    if ($rolledOver) {
        Ensure-AppUsageRollover
        Save-Config
        Check-DataCapAlert
    }

    if ($deltaRx -le 0 -and $deltaTx -le 0) { return }

    $script:Config.DailyRxBytes   += $deltaRx
    $script:Config.DailyTxBytes   += $deltaTx
    $script:Config.MonthlyRxBytes += $deltaRx
    $script:Config.MonthlyTxBytes += $deltaTx

    # Periodic auto-save every ~20 seconds
    if ($script:tickCounter % 20 -eq 0) {
        Save-Config
    }

    Check-DataCapAlert
}

$script:pingObj        = [System.Net.NetworkInformation.Ping]::new()
$script:pingTask       = $null
$script:currentPing    = $null
$script:currentGateway = $null

function Get-ActivePingTarget {
    $target = if ($script:Config.PingTarget) { $script:Config.PingTarget } else { 'Gateway' }
    if ($target -eq 'Off' -or $target -eq 'Disabled') {
        return $null
    }
    if ($target -eq 'Gateway') {
        if ($script:currentGateway -and $script:currentGateway -ne '--') {
            return $script:currentGateway
        }
        try {
            $activeIfaces = Get-TargetInterfaces
            if ($activeIfaces.Count -gt 0) {
                $g = $activeIfaces[0].GetIPProperties().GatewayAddresses | 
                    Where-Object { $_.Address.ToString() -ne '0.0.0.0' -and $_.Address.ToString() -ne '::' }
                if ($g) {
                    $script:currentGateway = $g[0].Address.ToString()
                    return $script:currentGateway
                }
            }
        } catch { }
        return $null
    }
    return $target
}

$script:cachedSsid         = $null
$script:lastSsidCheck      = [DateTime]::MinValue
$script:cachedWifiDetails  = $null
$script:cachedWifiIfaceId  = $null
$script:lastWifiCheck      = [DateTime]::MinValue

function Get-CachedWifiDetails([string]$ifaceId = '') {
    if ($script:cachedWifiIfaceId -eq $ifaceId -and [DateTime]::Now.Subtract($script:lastWifiCheck).TotalSeconds -lt 3) {
        return $script:cachedWifiDetails
    }
    $script:lastWifiCheck     = [DateTime]::Now
    $script:cachedWifiIfaceId = $ifaceId
    try {
        $details = [Win32]::GetWifiDetails($ifaceId)
        $script:cachedWifiDetails = $details
        if ($details -and $details.Ssid) {
            $script:cachedSsid    = $details.Ssid
            $script:lastSsidCheck = [DateTime]::Now
        }
        return $details
    } catch {
        $script:cachedWifiDetails = $null
        return $null
    }
}

function Get-WifiSsid {
    if ($script:cachedWifiDetails -and $script:cachedWifiDetails.Connected -and $script:cachedWifiDetails.Ssid) {
        return $script:cachedWifiDetails.Ssid
    }
    if ([DateTime]::Now.Subtract($script:lastSsidCheck).TotalSeconds -lt 10 -and $null -ne $script:cachedSsid) {
        return $script:cachedSsid
    }
    $script:lastSsidCheck = [DateTime]::Now
    try {
        $details = [Win32]::GetWifiDetails('')
        if ($details -and $details.Ssid) {
            $script:cachedSsid = $details.Ssid
            return $script:cachedSsid
        }
    } catch { }
    try {
        $lines = (netsh wlan show interfaces) | Where-Object { $_ -match '^\s*SSID\s*:' }
        if ($lines) {
            $script:cachedSsid = ($lines[0] -split ':', 2)[1].Trim()
            return $script:cachedSsid
        }
    } catch { }
    $script:cachedSsid = ''
    return ''
}

$script:historyDown = New-Object 'System.Collections.Generic.List[double]'
$script:historyUp   = New-Object 'System.Collections.Generic.List[double]'

function Update-Sparkline([double]$rx, [double]$tx) {
    $script:historyDown.Add($rx)
    $script:historyUp.Add($tx)
    if ($script:historyDown.Count -gt 30) { $script:historyDown.RemoveAt(0) }
    if ($script:historyUp.Count -gt 30)   { $script:historyUp.RemoveAt(0) }

    if (-not $tipGraphDown -or -not $tipGraphUp) { return }

    $maxVal = 10240.0 # Min 10 KB/s scale
    foreach ($v in $script:historyDown) { if ($v -gt $maxVal) { $maxVal = $v } }
    foreach ($v in $script:historyUp)   { if ($v -gt $maxVal) { $maxVal = $v } }

    $w = 232.0
    $h = 34.0
    $n = $script:historyDown.Count
    if ($n -lt 2) { return }

    $ptsDown = New-Object System.Windows.Media.PointCollection
    $ptsUp   = New-Object System.Windows.Media.PointCollection

    for ($i = 0; $i -lt $n; $i++) {
        $x = ($i / [Math]::Max(1, $n - 1)) * $w
        $yD = $h - (($script:historyDown[$i] / $maxVal) * ($h - 4)) - 2
        $yU = $h - (($script:historyUp[$i] / $maxVal) * ($h - 4)) - 2
        $ptsDown.Add((New-Object System.Windows.Point($x, [Math]::Max(2, $yD))))
        $ptsUp.Add((New-Object System.Windows.Point($x, [Math]::Max(2, $yU))))
    }

    $tipGraphDown.Points = $ptsDown
    $tipGraphUp.Points   = $ptsUp

    if ($tipGraphPeak) {
        $fmtPeak = Format-Speed $maxVal
        $tipGraphPeak.Text = "Peak: $($fmtPeak.Val)$($fmtPeak.Unit)"
    }
}

# Sleep / Hibernate / Resume Recovery Handler
$script:powerModeHandler = [Microsoft.Win32.PowerModeChangedEventHandler]{
    param($s, $e)
    try {
        if ($e.Mode -eq [Microsoft.Win32.PowerModes]::Suspend) {
            Save-Config
            if ($script:appUsageDirty) { Save-AppUsage }
        } elseif ($e.Mode -eq [Microsoft.Win32.PowerModes]::Resume) {
            $win.Dispatcher.BeginInvoke([Action]{
                try {
                    $script:justResumed = $true
                    $script:stopwatch.Restart()
                    if ($script:prevProcIo) { $script:prevProcIo.Clear() }
                    $script:procIoSeeded = $false
                    if ($script:smartAlertState) { $script:smartAlertState.DisconnectStart = $null }
                    $script:cachedWifiDetails = $null
                    $script:cachedSsid = $null
                    Add-NetworkEvent 'Info' 'Power' 'System resumed from sleep/hibernate - re-baselining network counters'
                    Schedule-MonitorReconcile
                    Start-HealthMonitorSample $true
                } catch { }
            }) | Out-Null
        }
    } catch { }
}
try { [Microsoft.Win32.SystemEvents]::add_PowerModeChanged($script:powerModeHandler) } catch { }

$timer = New-Object System.Windows.Threading.DispatcherTimer
$timer.Interval = [TimeSpan]::FromMilliseconds($script:Config.IntervalMs)

$timer.Add_Tick({
    $now = Get-NetworkTotals
    $nowRx    = [long]$now[0]
    $nowTx    = [long]$now[1]
    $ifaceKey = [string]$now[2]

    $elapsedSec = $script:stopwatch.Elapsed.TotalSeconds
    $script:stopwatch.Restart()
    if ($elapsedSec -le 0) { $elapsedSec = 1.0 }

    # Detect sleep/resume, clock stall (>10s), or active interface switch -> re-baseline cleanly with zero spike
    $ifaceChanged = ($ifaceKey -ne $script:prevIfaceKey)
    if ($script:justResumed -or $elapsedSec -gt 10.0 -or $ifaceChanged) {
        if ($ifaceChanged -and $script:prevIfaceKey -and -not $script:justResumed) {
            Add-NetworkEvent 'Info' 'Adapter' 'Active network interface changed - counters re-baselined'
        }
        $deltaRx = 0L
        $deltaTx = 0L
        $script:justResumed  = $false
        $script:prevIfaceKey = $ifaceKey
    } else {
        # Guard individual counter resets/wraps (e.g., driver reset or NIC bounce)
        $deltaRx = if ($nowRx -ge [long]$script:prevTotals[0]) { $nowRx - [long]$script:prevTotals[0] } else { 0L }
        $deltaTx = if ($nowTx -ge [long]$script:prevTotals[1]) { $nowTx - [long]$script:prevTotals[1] } else { 0L }

        # Guard impossible single-tick spike ceiling (> 2.5 GB/s = 20 Gbps)
        if (($deltaRx / $elapsedSec) -gt 2500000000.0 -or ($deltaTx / $elapsedSec) -gt 2500000000.0) {
            $deltaRx = 0L
            $deltaTx = 0L
        }
    }

    $script:sessionRxBytes += $deltaRx
    $script:sessionTxBytes += $deltaTx
    $script:appWindowRx    += $deltaRx
    $script:appWindowTx    += $deltaTx

    Update-DataUsage $deltaRx $deltaTx

    $dRx = [Math]::Max(0.0, $deltaRx / $elapsedSec)
    $dTx = [Math]::Max(0.0, $deltaTx / $elapsedSec)
    $script:prevTotals = $now

    $fmtDown = Format-Speed $dRx
    $fmtUp   = Format-Speed $dTx

    # Update Stacked Elements
    $valDownStacked.Text  = $fmtDown.Val
    $unitDownStacked.Text = $fmtDown.Unit
    $valUpStacked.Text    = $fmtUp.Val
    $unitUpStacked.Text   = $fmtUp.Unit

    # Update Inline Elements
    $valDownInline.Text   = $fmtDown.Val
    $unitDownInline.Text  = $fmtDown.Unit
    $valUpInline.Text     = $fmtUp.Val
    $unitUpInline.Text    = $fmtUp.Unit

    # Data Cap Alarm: Change text color to red at 90% if ($usedTotal -gt $cap*0.9)
    $usedTotal = if ($script:Config.DataCapPeriod -eq 'Daily') {
        [double]($script:Config.DailyRxBytes + $script:Config.DailyTxBytes)
    } else {
        [double]($script:Config.MonthlyRxBytes + $script:Config.MonthlyTxBytes)
    }
    $cap = Get-DataCapBytes
    $isCapAlarmRed = ($cap -gt 0 -and $usedTotal -gt ($cap * 0.9))

    if ($isCapAlarmRed) {
        $alarmRedBrush = $brushConverter.ConvertFromString('#FF4365')
        $valDownStacked.Foreground = $alarmRedBrush
        $valUpStacked.Foreground   = $alarmRedBrush
        $valDownInline.Foreground  = $alarmRedBrush
        $valUpInline.Foreground    = $alarmRedBrush
    } else {
        $effTheme = $script:Config.Theme
        if ($effTheme -eq 'Auto') {
            $effTheme = if (Get-TaskbarIsLight) { 'FluentLight' } else { 'Fluent' }
        }
        if (-not $Themes.ContainsKey($effTheme)) { $effTheme = 'Fluent' }
        $normalValBrush = $brushConverter.ConvertFromString($Themes[$effTheme].ValColor)
        $valDownStacked.Foreground = $normalValBrush
        $valUpStacked.Foreground   = $normalValBrush
        $valDownInline.Foreground  = $normalValBrush
        $valUpInline.Foreground    = $normalValBrush
    }

    # Update 30-Second Sparkline History
    Update-Sparkline $dRx $dTx

    # Update Optional Taskbar Speed Bar (scaled to ISP Plan Mbps)
    if ($speedBarTrack) {
        if ($script:Config.ShowSpeedBar) {
            $speedBarTrack.Visibility = [System.Windows.Visibility]::Visible
            $planMbps = if ($script:Config.IspPlanMbps -gt 0) { [double]$script:Config.IspPlanMbps } else { 100.0 }
            $planBps  = ($planMbps * 1000000.0) / 8.0
            $trackW   = [Math]::Max(40.0, ($win.Width - 14.0))
            $dRatio   = [Math]::Min(1.0, [Math]::Max(0.0, ($dRx / $planBps)))
            $uRatio   = [Math]::Min([Math]::Max(0.0, 1.0 - $dRatio), [Math]::Max(0.0, ($dTx / $planBps)))
            $speedBarDown.Width = if ($dRx -gt 1024) { [Math]::Max(2.0, $dRatio * $trackW) } else { 0.0 }
            $speedBarUp.Width   = if ($dTx -gt 1024) { [Math]::Max(1.5, $uRatio * $trackW) } else { 0.0 }
        } else {
            $speedBarTrack.Visibility = [System.Windows.Visibility]::Collapsed
        }
    }

    # Check Top Consumer, Internet Health, Per-App Usage & CLI IPC Pipe commands
    Check-TopConsumerSample
    Check-HealthMonitorSample
    Check-AppUsageSnapshot
    Poll-IpcPipeServer

    # Asynchronous Non-Blocking Ping, Auto-Dock & Auto-Theme Taskbar Check (every ~2 seconds)
    $script:tickCounter++
    if ($script:tickCounter % 2 -eq 0) {
        if ($script:Config.AutoDockToTray) {
            Update-SmartAutoDock $false
        }
        if ($script:Config.Theme -eq 'Auto') {
            $curLight = Get-TaskbarIsLight
            if ($curLight -ne $script:lastTaskbarIsLight) {
                $script:lastTaskbarIsLight = $curLight
                Set-ThemeColors 'Auto'
            }
        }
        $targetIp = Get-ActivePingTarget
        if ($targetIp) {
            if ($null -eq $script:pingTask -or $script:pingTask.IsCompleted) {
                if ($null -ne $script:pingTask -and $script:pingTask.IsCompleted -and -not $script:pingTask.IsFaulted) {
                    try {
                        $reply = $script:pingTask.Result
                        if ($reply.Status -eq [System.Net.NetworkInformation.IPStatus]::Success) {
                            $script:currentPing = [int]$reply.RoundtripTime
                            if (-not $script:Config.HealthMonitorEnabled) {
                                Record-QualityPingSample $script:currentPing
                            }
                        } else {
                            $script:currentPing = -1
                            if (-not $script:Config.HealthMonitorEnabled) {
                                Record-QualityPingSample -1
                            }
                        }
                    } catch {
                        $script:currentPing = -1
                    }
                }
                try {
                    $script:pingTask = $script:pingObj.SendPingAsync($targetIp, 800)
                } catch { }
            }
        } else {
            if ($script:Config.PingTarget -eq 'Off' -or $script:Config.PingTarget -eq 'Disabled') {
                $script:currentPing = -2
            } else {
                $script:currentPing = -1
            }
        }
    }

    # Periodic Per-App Usage Attribution Snapshot (every ~3 seconds)
    if ($script:tickCounter % 3 -eq 0) {
        Start-AppUsageSnapshot
    }

    # Periodic Internet Health Monitor 3-Layer Sample (every ~5 seconds)
    if ($script:tickCounter % 5 -eq 0) {
        Start-HealthMonitorSample $false
        if ($script:appHistoryWindow -and $script:appHistoryWindow.IsLoaded -and $script:appHistoryRefreshAction) {
            try { & $script:appHistoryRefreshAction } catch { }
        }
    }

    # Periodic Per-App Usage Auto-Save (every ~30 seconds when dirty)
    if ($script:tickCounter % 30 -eq 0 -and $script:appUsageDirty) {
        Save-AppUsage
    }

    # Periodic Top Consumer Background Sample (every ~10 seconds)
    if ($script:tickCounter % 10 -eq 0) {
        Start-TopConsumerSample $false
    }

    # Update Tooltip Card
    if ($tipSessionDown) {
        $tipSessionDown.Text = Format-DataSize $script:sessionRxBytes
        $tipSessionUp.Text   = Format-DataSize $script:sessionTxBytes
        $tipLiveSpeed.Text   = ('{0}{1} ' + [char]0x2193 + '  {2}{3} ' + [char]0x2191) -f $fmtDown.Val, $fmtDown.Unit, $fmtUp.Val, $fmtUp.Unit

        # Update Top Consumer in ToolTip
        if ($tipTopConsumer) {
            if ($script:topConsumersData -and $script:topConsumersData.Count -gt 0) {
                $tipTopConsumer.Text = $script:topConsumersData[0].Display
            } elseif ($script:topConsumerPs) {
                $tipTopConsumer.Text = "Scanning..."
            } else {
                $tipTopConsumer.Text = "Idle"
            }
        }

        # Update Top App This Month in ToolTip
        if ($tipTopMonthApp) {
            $topMonthRow = $null
            if ($script:AppUsage -and $script:AppUsage.Monthly.Count -gt 0) {
                $maxM = 0L
                foreach ($kv in $script:AppUsage.Monthly.GetEnumerator()) {
                    $t = [long]$kv.Value.Rx + [long]$kv.Value.Tx
                    if ($t -gt $maxM) {
                        $maxM = $t
                        $topMonthRow = @{ Name = $kv.Value.Name; Total = $t }
                    }
                }
            }
            if ($topMonthRow) {
                $tipTopMonthApp.Text = "$($topMonthRow.Name) ($(Format-DataSize $topMonthRow.Total))"
            } else {
                $tipTopMonthApp.Text = "Collecting..."
            }
        }

        # Update Today and Monthly Usage in ToolTip
        $arrowDown = [char]0x2193
        $arrowUp   = [char]0x2191
        if ($tipTodayUsage) {
            $tToday = $script:Config.DailyRxBytes + $script:Config.DailyTxBytes
            $tipTodayUsage.Text = ('{0} ({1} {2} / {3} {4})' -f (Format-DataSize $tToday), $arrowDown, (Format-DataSize $script:Config.DailyRxBytes), $arrowUp, (Format-DataSize $script:Config.DailyTxBytes))
        }
        if ($tipMonthUsage) {
            $tMonth = $script:Config.MonthlyRxBytes + $script:Config.MonthlyTxBytes
            $tipMonthUsage.Text = ('{0} ({1} {2} / {3} {4})' -f (Format-DataSize $tMonth), $arrowDown, (Format-DataSize $script:Config.MonthlyRxBytes), $arrowUp, (Format-DataSize $script:Config.MonthlyTxBytes))
        }

        # Update Cap Warning / Progress Section & Dot
        if ($tipCapSection) {
            $capBytes = Get-DataCapBytes
            if ($capBytes -gt 0) {
                $tipCapSection.Visibility = [System.Windows.Visibility]::Visible
                $capDisplay = Get-DataCapDisplay
                $usedBytes = if ($script:Config.DataCapPeriod -eq 'Daily') {
                    $script:Config.DailyRxBytes + $script:Config.DailyTxBytes
                } else {
                    $script:Config.MonthlyRxBytes + $script:Config.MonthlyTxBytes
                }
                $rawPct = ($usedBytes / $capBytes) * 100
                $barPct = [Math]::Min(100.0, [Math]::Max(0.0, $rawPct))

                if ($tipCapLabel) {
                    $tipCapLabel.Text = "$($script:Config.DataCapPeriod) Cap ($capDisplay):"
                }
                if ($tipCapPercent) {
                    $tipCapPercent.Text = '{0:N1}%' -f $rawPct
                }
                if ($tipCapFill) {
                    $tipCapFill.Width = [Math]::Max(2.0, ($barPct / 100.0) * 232.0)
                }

                if ($usedBytes -gt ($capBytes * 0.9) -or $rawPct -ge 90.0) {
                    # RED ALARM at >90% ($monthTotal -gt $cap*0.9)
                    $cRed = $brushConverter.ConvertFromString('#FF4365')
                    if ($tipCapPercent) { $tipCapPercent.Foreground = $cRed }
                    if ($tipCapFill)    { $tipCapFill.Background = $cRed }
                    if ($tipMonthUsage) { $tipMonthUsage.Foreground = $cRed }
                    if ($tipCapStatus) {
                        if ($usedBytes -ge $capBytes) {
                            $tipCapStatus.Text = ('[!] DATA CAP EXCEEDED! ({0} / {1} used)' -f (Format-DataSize $usedBytes), $capDisplay)
                        } else {
                            $tipCapStatus.Text = ('[!] CAP ALARM: >90% reached! ({0} / {1} used)' -f (Format-DataSize $usedBytes), $capDisplay)
                        }
                        $tipCapStatus.Foreground = $cRed
                        $tipCapStatus.Visibility = [System.Windows.Visibility]::Visible
                    }
                    if ($capWarningDot) {
                        $capWarningDot.Fill = $cRed
                        $capWarningDot.Visibility = [System.Windows.Visibility]::Visible
                    }
                } elseif ($rawPct -ge 80.0) {
                    $cAmber = $brushConverter.ConvertFromString('#FFA447')
                    if ($tipCapPercent) { $tipCapPercent.Foreground = $cAmber }
                    if ($tipCapFill)    { $tipCapFill.Background = $cAmber }
                    if ($tipMonthUsage) { $tipMonthUsage.Foreground = $brushConverter.ConvertFromString('#FFFFFF') }
                    if ($tipCapStatus) {
                        $tipCapStatus.Text = ('[!] Warning: 80% threshold reached ({0} used)' -f (Format-DataSize $usedBytes))
                        $tipCapStatus.Foreground = $cAmber
                        $tipCapStatus.Visibility = [System.Windows.Visibility]::Visible
                    }
                    if ($capWarningDot) {
                        $capWarningDot.Fill = $cAmber
                        $capWarningDot.Visibility = [System.Windows.Visibility]::Visible
                    }
                } else {
                    $cMint = $brushConverter.ConvertFromString('#38E1B0')
                    if ($tipCapPercent) { $tipCapPercent.Foreground = $cMint }
                    if ($tipCapFill)    { $tipCapFill.Background = $cMint }
                    if ($tipMonthUsage) { $tipMonthUsage.Foreground = $brushConverter.ConvertFromString('#FFFFFF') }
                    if ($tipCapStatus)  { $tipCapStatus.Visibility = [System.Windows.Visibility]::Collapsed }
                    if ($capWarningDot) { $capWarningDot.Visibility = [System.Windows.Visibility]::Collapsed }
                }
            } else {
                $tipCapSection.Visibility = [System.Windows.Visibility]::Collapsed
                if ($capWarningDot) { $capWarningDot.Visibility = [System.Windows.Visibility]::Collapsed }
                if ($tipMonthUsage) { $tipMonthUsage.Foreground = $brushConverter.ConvertFromString('#FFFFFF') }
            }
        }

        $activeIfaces = Get-TargetInterfaces
        if ($activeIfaces.Count -gt 0) {
            $iface = $activeIfaces[0]
            if ($iface.NetworkInterfaceType -eq 'Wireless80211') {
                $wifi = Get-CachedWifiDetails $iface.Id
                $ssid = if ($wifi -and $wifi.Ssid) { $wifi.Ssid } else { Get-WifiSsid }
                if ($ssid) {
                    $tipAdapterName.Text = "Wi-Fi ($ssid)"
                } else {
                    $tipAdapterName.Text = "Wi-Fi ($($iface.Name))"
                }

                # Update Wi-Fi Details in Hover Card (Signal, Link Speed, Band & Channel)
                if ($tipWifiSection) {
                    if ($wifi -and $wifi.Connected) {
                        $tipWifiSection.Visibility = [System.Windows.Visibility]::Visible
                        $q    = [int]$wifi.SignalQuality
                        $rssi = [int]$wifi.RssiDbm

                        if ($q -ge 70) {
                            $tipWifiSignalDot.Fill   = $brushConverter.ConvertFromString('#38E1B0')
                            $tipWifiSignal.Foreground = $brushConverter.ConvertFromString('#38E1B0')
                            $tipWifiSignal.Text      = "$q% ($rssi dBm)"
                        } elseif ($q -ge 40) {
                            $tipWifiSignalDot.Fill   = $brushConverter.ConvertFromString('#FFA447')
                            $tipWifiSignal.Foreground = $brushConverter.ConvertFromString('#FFA447')
                            $tipWifiSignal.Text      = "$q% ($rssi dBm)"
                        } else {
                            $tipWifiSignalDot.Fill   = $brushConverter.ConvertFromString('#FF4D4D')
                            $tipWifiSignal.Foreground = $brushConverter.ConvertFromString('#FF6B7A')
                            $tipWifiSignal.Text      = "$q% ($rssi dBm) Weak"
                        }

                        $rxMbps = [int]$wifi.RxMbps
                        $txMbps = [int]$wifi.TxMbps
                        if ($rxMbps -gt 0) {
                            $script:currentLinkMbps = [double]$rxMbps
                        } elseif ($iface.Speed -gt 0) {
                            $script:currentLinkMbps = [double]$iface.Speed / 1000000.0
                        }
                        if ($rxMbps -gt 0 -and $txMbps -gt 0) {
                            $tipWifiLinkSpeed.Text = ('{0}{1} / {2}{3} Mbps' -f $arrowDown, $rxMbps, $arrowUp, $txMbps)
                        } elseif ($rxMbps -gt 0) {
                            $tipWifiLinkSpeed.Text = "$rxMbps Mbps"
                        } elseif ($txMbps -gt 0) {
                            $tipWifiLinkSpeed.Text = "$txMbps Mbps"
                        } else {
                            $tipWifiLinkSpeed.Text = '-- Mbps'
                        }
                        if ($rxMbps -gt 0 -and $rxMbps -lt 100) {
                            $tipWifiLinkSpeed.Foreground = $brushConverter.ConvertFromString('#FFA447')
                        } else {
                            $tipWifiLinkSpeed.Foreground = $brushConverter.ConvertFromString('#D0E0F0')
                        }

                        $midDot  = [char]0x00B7
                        $parts   = @()
                        if ($wifi.Band -and $wifi.Band -ne '--') { $parts += $wifi.Band }
                        if ($wifi.Channel -gt 0) { $parts += "Ch $($wifi.Channel)" }
                        $bandCh  = if ($parts.Count -gt 0) { $parts -join " $midDot " } else { '--' }
                        if ($wifi.PhyLabel) { $bandCh = "$bandCh ($($wifi.PhyLabel))" }
                        $tipWifiBandChannel.Text = $bandCh
                    } else {
                        $tipWifiSection.Visibility = [System.Windows.Visibility]::Collapsed
                    }
                }
            } else {
                $tipAdapterName.Text = "$($iface.Name) (Ethernet)"
                if ($iface.Speed -gt 0) {
                    $script:currentLinkMbps = [double]$iface.Speed / 1000000.0
                } else {
                    $script:currentLinkMbps = 0.0
                }
                if ($tipWifiSection) { $tipWifiSection.Visibility = [System.Windows.Visibility]::Collapsed }
            }

            # Retrieve Local IP and Gateway
            try {
                $u = $iface.GetIPProperties().UnicastAddresses | 
                    Where-Object { $_.Address.AddressFamily -eq [System.Net.Sockets.AddressFamily]::InterNetwork }
                $ipStr = if ($u) { $u[0].Address.ToString() } else { '--' }

                $g = $iface.GetIPProperties().GatewayAddresses | 
                    Where-Object { $_.Address.ToString() -ne '0.0.0.0' -and $_.Address.ToString() -ne '::' }
                $gwStr = if ($g) { $g[0].Address.ToString() } else { '--' }
                if ($gwStr -ne '--') { $script:currentGateway = $gwStr } else { $script:currentGateway = $null }

                if ($tipIpGateway) {
                    $tipIpGateway.Text = "$ipStr / $gwStr"
                }
            } catch { }
        } else {
            $script:currentGateway  = $null
            $script:currentLinkMbps = 0.0
            $tipAdapterName.Text = 'Disconnected'
            if ($tipIpGateway) { $tipIpGateway.Text = '-- / --' }
            if ($tipWifiSection) { $tipWifiSection.Visibility = [System.Windows.Visibility]::Collapsed }
        }

        # Compute & Update Connection Quality Score (0-100 Colored Badge)
        $hasActiveNet = ($activeIfaces.Count -gt 0)
        $qScore = Compute-ConnectionQualityScore -hasActiveAdapter $hasActiveNet
        $script:currentQuality = $qScore

        # Evaluate user-defined Smart Alert rules (Ping, Packet Loss, Low Speed, Disconnect)
        Evaluate-SmartAlerts -elapsedSec $elapsedSec -downBytesPerSec $dRx -hasActiveAdapter $hasActiveNet -qualityObj $qScore

        # Record rolling telemetry for Advanced Analytics graphs
        Record-AnalyticsSample -downBps $dRx -upBps $dTx -latencyMs $qScore.LatencyMs -lossPct $qScore.LossPct -qualityScore $qScore.Score

        # Log adapter & health state transitions to Network Events timeline
        $curAdapterLbl = if ($tipAdapterName) { [string]$tipAdapterName.Text } else { '' }
        if ($curAdapterLbl -and $curAdapterLbl -ne 'Checking...' -and $curAdapterLbl -ne $script:lastLoggedAdapter) {
            if ($script:lastLoggedAdapter) {
                $lvl = if ($curAdapterLbl -eq 'Disconnected') { 'Error' } else { 'Info' }
                Add-NetworkEvent $lvl 'Adapter' "Connection changed: $curAdapterLbl"
            }
            $script:lastLoggedAdapter = $curAdapterLbl
        }
        if ($script:Config.HealthMonitorEnabled -and $script:healthData) {
            $hKey = "$($script:healthData.OverallState):$($script:healthData.DetailStatus)"
            if ($hKey -ne $script:lastLoggedHealth) {
                if ($script:lastLoggedHealth) {
                    $hLvl = if ($script:healthData.OverallState -eq 'Fail') { 'Error' } elseif ($script:healthData.OverallState -eq 'Warn') { 'Warning' } else { 'Info' }
                    Add-NetworkEvent $hLvl 'Health' $script:healthData.DetailStatus
                }
                $script:lastLoggedHealth = $hKey
            }
        }

        # Live update Floating Mini Dashboard & Unified Application Window if open
        if ($script:miniDashUpdateAct) {
            try { & $script:miniDashUpdateAct $fmtDown $fmtUp $qScore } catch { }
        }
        if ($script:dashRefreshAct) {
            try { & $script:dashRefreshAct $false } catch { }
        }
        if ($script:analyticsRefreshAct) {
            try { & $script:analyticsRefreshAct } catch { }
        }
        if ($tipQualityBadge -and $tipQualityText) {
            $midDot = [char]0x00B7
            $tipQualityText.Text = "$($qScore.Score) $midDot $($qScore.Label)"
            switch ($qScore.Tier) {
                'Excellent' {
                    $tipQualityBadge.Background  = $brushConverter.ConvertFromString('#2638E1B0')
                    $tipQualityBadge.BorderBrush = $brushConverter.ConvertFromString('#8038E1B0')
                    $tipQualityText.Foreground   = $brushConverter.ConvertFromString('#38E1B0')
                }
                'Good' {
                    $tipQualityBadge.Background  = $brushConverter.ConvertFromString('#2660CDFF')
                    $tipQualityBadge.BorderBrush = $brushConverter.ConvertFromString('#8060CDFF')
                    $tipQualityText.Foreground   = $brushConverter.ConvertFromString('#60CDFF')
                }
                'Fair' {
                    $tipQualityBadge.Background  = $brushConverter.ConvertFromString('#26FFA447')
                    $tipQualityBadge.BorderBrush = $brushConverter.ConvertFromString('#80FFA447')
                    $tipQualityText.Foreground   = $brushConverter.ConvertFromString('#FFA447')
                }
                default {
                    $tipQualityBadge.Background  = $brushConverter.ConvertFromString('#26FF4D4D')
                    $tipQualityBadge.BorderBrush = $brushConverter.ConvertFromString('#80FF4D4D')
                    $tipQualityText.Foreground   = $brushConverter.ConvertFromString('#FF6B7A')
                }
            }
            if ($tipQualityMeta) {
                $jitTxt  = if ($qScore.JitterMs -ge 0) { "$($qScore.JitterMs) ms" } else { '--' }
                $linkTxt = if ($qScore.LinkMbps -gt 0) { " $midDot $($qScore.LinkMbps) Mbps" } else { '' }
                $tipQualityMeta.Text = ("Jitter: {0} {1} Loss: {2:0.#}%{3}" -f $jitTxt, $midDot, $qScore.LossPct, $linkTxt)
            }
        }

        # Update 3-Layer Internet Health Monitor Section & Taskbar Indicator Dot
        if ($tipHealthSection) {
            if ($script:Config.HealthMonitorEnabled) {
                $tipHealthSection.Visibility = [System.Windows.Visibility]::Visible
                $cHealthOk   = $brushConverter.ConvertFromString('#38E1B0')
                $cHealthWarn = $brushConverter.ConvertFromString('#FFA447')
                $cHealthFail = $brushConverter.ConvertFromString('#FF4D4D')
                $cHealthErrT = $brushConverter.ConvertFromString('#FF6B7A')
                $cHealthNorm = $brushConverter.ConvertFromString('#D0E0F0')
                $cHealthWait = $brushConverter.ConvertFromString('#808080')

                if ($script:healthData) {
                    $h = $script:healthData
                    $tipHealthSummary.Text = $h.DetailStatus
                    if ($h.OverallState -eq 'Healthy') {
                        $tipHealthSummary.Foreground = $cHealthOk
                        if ($healthStatusDot) { $healthStatusDot.Visibility = [System.Windows.Visibility]::Collapsed }
                    } elseif ($h.OverallState -eq 'Warn') {
                        $tipHealthSummary.Foreground = $cHealthWarn
                        if ($healthStatusDot) {
                            $healthStatusDot.Fill = $cHealthWarn
                            $healthStatusDot.Visibility = [System.Windows.Visibility]::Visible
                        }
                    } else {
                        $tipHealthSummary.Foreground = $cHealthErrT
                        if ($healthStatusDot) {
                            $healthStatusDot.Fill = $cHealthFail
                            $healthStatusDot.Visibility = [System.Windows.Visibility]::Visible
                        }
                    }

                    # Layer 1: Gateway
                    $tipHealthGwText.Text = $h.Gateway.Text
                    if ($h.Gateway.State -eq 'Ok') {
                        $tipHealthGwDot.Fill = $cHealthOk; $tipHealthGwText.Foreground = $cHealthNorm
                    } elseif ($h.Gateway.State -eq 'Warn') {
                        $tipHealthGwDot.Fill = $cHealthWarn; $tipHealthGwText.Foreground = $cHealthWarn
                    } else {
                        $tipHealthGwDot.Fill = $cHealthFail; $tipHealthGwText.Foreground = $cHealthErrT
                    }

                    # Layer 2: Internet
                    $tipHealthNetText.Text = $h.Internet.Text
                    if ($h.Internet.State -eq 'Ok') {
                        $tipHealthNetDot.Fill = $cHealthOk; $tipHealthNetText.Foreground = $cHealthNorm
                    } elseif ($h.Internet.State -eq 'Warn') {
                        $tipHealthNetDot.Fill = $cHealthWarn; $tipHealthNetText.Foreground = $cHealthWarn
                    } else {
                        $tipHealthNetDot.Fill = $cHealthFail; $tipHealthNetText.Foreground = $cHealthErrT
                    }

                    # Layer 3: DNS
                    $tipHealthDnsText.Text = $h.Dns.Text
                    if ($h.Dns.State -eq 'Ok') {
                        $tipHealthDnsDot.Fill = $cHealthOk; $tipHealthDnsText.Foreground = $cHealthNorm
                    } elseif ($h.Dns.State -eq 'Warn') {
                        $tipHealthDnsDot.Fill = $cHealthWarn; $tipHealthDnsText.Foreground = $cHealthWarn
                    } else {
                        $tipHealthDnsDot.Fill = $cHealthFail; $tipHealthDnsText.Foreground = $cHealthErrT
                    }
                } else {
                    $tipHealthSummary.Text       = 'Checking...'
                    $tipHealthSummary.Foreground = $cHealthWait
                    $tipHealthGwDot.Fill         = $cHealthWait
                    $tipHealthGwText.Text        = 'Checking...'
                    $tipHealthGwText.Foreground  = $cHealthNorm
                    $tipHealthNetDot.Fill        = $cHealthWait
                    $tipHealthNetText.Text       = 'Checking...'
                    $tipHealthNetText.Foreground = $cHealthNorm
                    $tipHealthDnsDot.Fill        = $cHealthWait
                    $tipHealthDnsText.Text       = 'Checking...'
                    $tipHealthDnsText.Foreground = $cHealthNorm
                    if ($healthStatusDot) { $healthStatusDot.Visibility = [System.Windows.Visibility]::Collapsed }
                }
            } else {
                $tipHealthSection.Visibility = [System.Windows.Visibility]::Collapsed
                if ($healthStatusDot) { $healthStatusDot.Visibility = [System.Windows.Visibility]::Collapsed }
            }
        }

        # Header Ping / Exact Failure Badge (replaces generic "Offline" with exact failing layer)
        $cTipMuted = $brushConverter.ConvertFromString('#A0B4C8')
        if ($script:Config.HealthMonitorEnabled -and $script:healthData -and $script:healthData.OverallState -eq 'Fail') {
            $tipPingText.Text       = $script:healthData.ShortStatus
            $tipPingText.Foreground = $brushConverter.ConvertFromString('#FF6B7A')
            $tipPingDot.Fill        = $brushConverter.ConvertFromString('#FF4D4D')
        } elseif ($script:Config.PingTarget -eq 'Off' -or $script:Config.PingTarget -eq 'Disabled' -or $script:currentPing -eq -2) {
            if ($script:Config.HealthMonitorEnabled -and $script:healthData) {
                $tipPingText.Text = $script:healthData.ShortStatus
                if ($script:healthData.OverallState -eq 'Healthy') {
                    $tipPingText.Foreground = $brushConverter.ConvertFromString('#38E1B0')
                    $tipPingDot.Fill        = $brushConverter.ConvertFromString('#38E1B0')
                } else {
                    $tipPingText.Foreground = $brushConverter.ConvertFromString('#FFA447')
                    $tipPingDot.Fill        = $brushConverter.ConvertFromString('#FFA447')
                }
            } else {
                $tipPingText.Text       = 'Off'
                $tipPingText.Foreground = $cTipMuted
                $tipPingDot.Fill        = $brushConverter.ConvertFromString('#555555')
            }
        } elseif ($null -eq $script:currentPing) {
            $tipPingText.Text       = 'Checking...'
            $tipPingText.Foreground = $cTipMuted
            $tipPingDot.Fill        = $brushConverter.ConvertFromString('#808080')
        } elseif ($script:currentPing -lt 0) {
            $failBadge = if ($activeIfaces.Count -eq 0) {
                'No Adapter'
            } elseif (($script:Config.PingTarget -eq 'Gateway' -or -not $script:Config.PingTarget) -and -not $script:currentGateway) {
                'No Gateway'
            } elseif ($script:Config.PingTarget -eq 'Gateway' -or -not $script:Config.PingTarget) {
                'Gateway Down'
            } else {
                'Ping Timeout'
            }
            $tipPingText.Text       = $failBadge
            $tipPingText.Foreground = $brushConverter.ConvertFromString('#FF6B7A')
            $tipPingDot.Fill        = $brushConverter.ConvertFromString('#FF4D4D')
        } else {
            $targetLabel = if ($script:Config.PingTarget -eq 'Gateway' -or -not $script:Config.PingTarget) { ' (Router)' }
                           elseif ($script:Config.PingTarget -eq '8.8.8.8') { ' (Google)' }
                           elseif ($script:Config.PingTarget -eq '1.1.1.1') { ' (Cloudflare)' }
                           else { '' }
            $tipPingText.Text       = "$($script:currentPing) ms$targetLabel"
            $tipPingText.Foreground = $cTipMuted
            if ($script:currentPing -lt 80) {
                $tipPingDot.Fill = $brushConverter.ConvertFromString('#38E1B0')
            } elseif ($script:currentPing -lt 150) {
                $tipPingDot.Fill = $brushConverter.ConvertFromString('#FFA447')
            } else {
                $tipPingDot.Fill = $brushConverter.ConvertFromString('#FF6060')
            }
        }
    }

    # Update System Tray Icon live hover tooltip (max 63 chars in WinForms)
    if ($script:trayIcon -and $script:trayIcon.Visible) {
        try {
            $qStr = if ($script:currentQuality) { " | Q:$($script:currentQuality.Score)" } else { '' }
            $trayTip = ("NetSpeed {0}{1}{2} {3}{4}{5}{6}" -f [char]0x2193, $fmtDown.Val, $fmtDown.Unit, [char]0x2191, $fmtUp.Val, $fmtUp.Unit, $qStr)
            if ($trayTip.Length -gt 63) { $trayTip = $trayTip.Substring(0, 63) }
            $script:trayIcon.Text = $trayTip
        } catch { }
    }

    # Check Fullscreen / Game Auto-Hide & maintain Z-Order on top of taskbar
    Update-FullscreenAutoHide
    if ($script:hwnd -ne [IntPtr]::Zero -and -not $script:isAutoHidden -and $script:Config.ShowTaskbarWidget) {
        [Win32]::ForceTopmost($script:hwnd)
    }
})

# Kick off initial background top consumers, per-app baseline & 3-layer internet health probes
Start-TopConsumerSample $true
Start-HealthMonitorSample $true
Start-AppUsageSnapshot

$timer.Start()

# Run the WPF Application
[System.Windows.Application]::new().Run($win) | Out-Null
