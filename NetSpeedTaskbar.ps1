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

# Single-Instance Enforcement (Mutex per user session)
$mutexName = "Local\NetSpeedTaskbar_" + [System.Environment]::UserName
$script:appMutex = New-Object System.Threading.Mutex($false, $mutexName)
if (-not $script:appMutex.WaitOne(0, $false)) {
    # Another instance is already running
    exit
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
    DashboardTheme     = 'Dark'            # Unified Window theme: Dark, Light
    LastDashboardPage  = 'Overview'        # Preserves last selected page in Unified Window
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
            if (-not $cfg.DashboardTheme)          { $cfg.DashboardTheme     = 'Dark' }
            if (-not $cfg.LastDashboardPage)       { $cfg.LastDashboardPage  = 'Overview' }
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
            $csvLines.Add("Period,DateOrMonth,Application,Executable,DownloadBytes,UploadBytes,TotalBytes,Download,Upload,Total,SharePercent")
            foreach ($r in $rows) {
                $safeName = '"' + ($r.Name -replace '"', '""') + '"'
                $safeExe  = '"' + ($r.Exe  -replace '"', '""') + '"'
                $csvLines.Add(("{0},{1},{2},{3},{4},{5},{6},{7},{8},{9},{10:0.0}%" -f `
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
                                <TextBlock Name="TipQualityText" Text="-- · Checking" FontSize="9.5" FontWeight="SemiBold" Foreground="#A0B4C8" Typography.NumeralAlignment="Tabular"/>
                            </Border>
                        </Grid>
                        <TextBlock Name="TipQualityMeta" Text="Jitter: -- · Loss: --" FontSize="9" Foreground="#6C7F94" HorizontalAlignment="Right" Margin="0,1,0,0"/>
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
    while ($script:analyticsHistory.Count -gt 180) {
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
        Save-Config
        Update-AdapterMenu
    })
    $menuAdapter.Items.Add($itemAll) | Out-Null

    $menuAdapter.Items.Add((New-Object System.Windows.Controls.Separator)) | Out-Null

    # Dynamically enumerate non-loopback adapters
    try {
        $ifaces = [Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces() |
            Where-Object { $_.NetworkInterfaceType -notin 'Loopback', 'Tunnel' } |
            Sort-Object -Property OperationalStatus, Name -Descending

        foreach ($iface in $ifaces) {
            $statusStr = if ($iface.OperationalStatus -eq 'Up') { '' } else { ' (Offline)' }
            $item = New-Object System.Windows.Controls.MenuItem
            $item.Header = "$($iface.Name)$statusStr"
            $item.Tag    = $iface.Name
            $item.IsChecked = ($script:Config.Adapter -eq $iface.Name)
            $item.Add_Click({
                param($s, $e)
                $script:Config.Adapter = $s.Tag
                $script:prevTotals = Get-NetworkTotals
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
function Show-SmartAlertsWindow {
    if ($script:smartAlertWindow -and $script:smartAlertWindow.IsLoaded) {
        try {
            $script:smartAlertWindow.Activate() | Out-Null
            if ($script:smartAlertLogRefreshAction) { & $script:smartAlertLogRefreshAction }
            return
        } catch {
            $script:smartAlertWindow = $null
        }
    }

    $alertXaml = @"
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="NetSpeedTaskbar - Smart Alerts"
        Width="490" Height="525"
        MinWidth="440" MinHeight="460"
        WindowStartupLocation="CenterScreen"
        Background="#181818"
        Foreground="#F2F2F2"
        FontFamily="Segoe UI Variable Text, Segoe UI"
        SnapsToDevicePixels="True">
    <Window.Resources>
        <Style x:Key="DarkBtn" TargetType="Button">
            <Setter Property="Background" Value="#252525"/>
            <Setter Property="Foreground" Value="#F2F2F2"/>
            <Setter Property="BorderBrush" Value="#2EFFFFFF"/>
            <Setter Property="BorderThickness" Value="1"/>
            <Setter Property="Padding" Value="12,6"/>
            <Setter Property="FontSize" Value="12"/>
            <Setter Property="Cursor" Value="Hand"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="Button">
                        <Border Name="Bd" Background="{TemplateBinding Background}"
                                BorderBrush="{TemplateBinding BorderBrush}"
                                BorderThickness="{TemplateBinding BorderThickness}"
                                CornerRadius="6" Padding="{TemplateBinding Padding}">
                            <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
                        </Border>
                        <ControlTemplate.Triggers>
                            <Trigger Property="IsMouseOver" Value="True">
                                <Setter TargetName="Bd" Property="Background" Value="#343434"/>
                            </Trigger>
                        </ControlTemplate.Triggers>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>
        <Style x:Key="AccentBtn" TargetType="Button" BasedOn="{StaticResource DarkBtn}">
            <Setter Property="Background" Value="#2B4C7E"/>
            <Setter Property="BorderBrush" Value="#60CDFF"/>
        </Style>
        <Style x:Key="NumBox" TargetType="TextBox">
            <Setter Property="Background" Value="#141414"/>
            <Setter Property="Foreground" Value="#FFFFFF"/>
            <Setter Property="CaretBrush" Value="#FFFFFF"/>
            <Setter Property="BorderBrush" Value="#33FFFFFF"/>
            <Setter Property="BorderThickness" Value="1"/>
            <Setter Property="Padding" Value="6,3"/>
            <Setter Property="Width" Value="64"/>
            <Setter Property="HorizontalContentAlignment" Value="Right"/>
            <Setter Property="FontSize" Value="12"/>
            <Setter Property="VerticalAlignment" Value="Center"/>
        </Style>
    </Window.Resources>

    <Grid Margin="18,16">
        <Grid.RowDefinitions>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="*"/>
            <RowDefinition Height="Auto"/>
        </Grid.RowDefinitions>

        <!-- Header -->
        <StackPanel Grid.Row="0" Margin="0,0,0,12">
            <TextBlock Text="Smart Alerts" FontSize="18" FontWeight="SemiBold" Foreground="#FFFFFF"/>
            <TextBlock Text="Trigger Windows notifications when network conditions cross your thresholds." FontSize="11" Foreground="#8FA3B8" Margin="0,2,0,0"/>
        </StackPanel>

        <!-- Rule Cards -->
        <StackPanel Grid.Row="1" Margin="0,0,0,10">
            <!-- Rule 1: High Ping -->
            <Border Background="#222222" BorderBrush="#20FFFFFF" BorderThickness="1" CornerRadius="7" Padding="11,8" Margin="0,0,0,6">
                <Grid>
                    <Grid.ColumnDefinitions>
                        <ColumnDefinition Width="*"/>
                        <ColumnDefinition Width="Auto"/>
                        <ColumnDefinition Width="38"/>
                    </Grid.ColumnDefinitions>
                    <CheckBox Name="ChkAlertPing" Grid.Column="0" Content="Ping exceeds" Foreground="#F2F2F2" FontSize="12" VerticalAlignment="Center"/>
                    <TextBox  Name="TxtAlertPing" Grid.Column="1" Style="{StaticResource NumBox}" Text="150"/>
                    <TextBlock Grid.Column="2" Text=" ms" FontSize="11.5" Foreground="#8FA3B8" VerticalAlignment="Center" Margin="4,0,0,0"/>
                </Grid>
            </Border>

            <!-- Rule 2: Packet Loss -->
            <Border Background="#222222" BorderBrush="#20FFFFFF" BorderThickness="1" CornerRadius="7" Padding="11,8" Margin="0,0,0,6">
                <Grid>
                    <Grid.ColumnDefinitions>
                        <ColumnDefinition Width="*"/>
                        <ColumnDefinition Width="Auto"/>
                        <ColumnDefinition Width="38"/>
                    </Grid.ColumnDefinitions>
                    <CheckBox Name="ChkAlertLoss" Grid.Column="0" Content="Packet loss exceeds" Foreground="#F2F2F2" FontSize="12" VerticalAlignment="Center"/>
                    <TextBox  Name="TxtAlertLoss" Grid.Column="1" Style="{StaticResource NumBox}" Text="5"/>
                    <TextBlock Grid.Column="2" Text=" %" FontSize="11.5" Foreground="#8FA3B8" VerticalAlignment="Center" Margin="4,0,0,0"/>
                </Grid>
            </Border>

            <!-- Rule 3: Low Download Speed -->
            <Border Background="#222222" BorderBrush="#20FFFFFF" BorderThickness="1" CornerRadius="7" Padding="11,8" Margin="0,0,0,6">
                <StackPanel>
                    <Grid>
                        <Grid.ColumnDefinitions>
                            <ColumnDefinition Width="*"/>
                            <ColumnDefinition Width="Auto"/>
                            <ColumnDefinition Width="38"/>
                        </Grid.ColumnDefinitions>
                        <CheckBox Name="ChkAlertSpeed" Grid.Column="0" Content="Download speed drops below" Foreground="#F2F2F2" FontSize="12" VerticalAlignment="Center"/>
                        <TextBox  Name="TxtAlertSpeed" Grid.Column="1" Style="{StaticResource NumBox}" Text="1.0"/>
                        <TextBlock Grid.Column="2" Text=" Mbps" FontSize="11.5" Foreground="#8FA3B8" VerticalAlignment="Center" Margin="4,0,0,0"/>
                    </Grid>
                    <CheckBox Name="ChkAlertSpeedActive" Content="Only while actively downloading (&gt; 50 KB/s) to avoid idle alerts" Foreground="#8FA3B8" FontSize="10.5" Margin="22,6,0,0"/>
                </StackPanel>
            </Border>

            <!-- Rule 4: Disconnect Duration -->
            <Border Background="#222222" BorderBrush="#20FFFFFF" BorderThickness="1" CornerRadius="7" Padding="11,8" Margin="0,0,0,6">
                <Grid>
                    <Grid.ColumnDefinitions>
                        <ColumnDefinition Width="*"/>
                        <ColumnDefinition Width="Auto"/>
                        <ColumnDefinition Width="38"/>
                    </Grid.ColumnDefinitions>
                    <CheckBox Name="ChkAlertDisc" Grid.Column="0" Content="Internet disconnects for" Foreground="#F2F2F2" FontSize="12" VerticalAlignment="Center"/>
                    <TextBox  Name="TxtAlertDisc" Grid.Column="1" Style="{StaticResource NumBox}" Text="30"/>
                    <TextBlock Grid.Column="2" Text=" sec" FontSize="11.5" Foreground="#8FA3B8" VerticalAlignment="Center" Margin="4,0,0,0"/>
                </Grid>
            </Border>

            <!-- Cooldown Setting -->
            <Grid Margin="2,2,2,0">
                <Grid.ColumnDefinitions>
                    <ColumnDefinition Width="*"/>
                    <ColumnDefinition Width="Auto"/>
                    <ColumnDefinition Width="38"/>
                </Grid.ColumnDefinitions>
                <TextBlock Grid.Column="0" Text="Cooldown between repeated alerts (per rule):" FontSize="11" Foreground="#8FA3B8" VerticalAlignment="Center"/>
                <TextBox   Name="TxtAlertCooldown" Grid.Column="1" Style="{StaticResource NumBox}" Text="60"/>
                <TextBlock Grid.Column="2" Text=" sec" FontSize="11" Foreground="#8FA3B8" VerticalAlignment="Center" Margin="4,0,0,0"/>
            </Grid>
        </StackPanel>

        <!-- Recent Alerts Header -->
        <Grid Grid.Row="2" Margin="0,2,0,4">
            <Grid.ColumnDefinitions>
                <ColumnDefinition Width="*"/>
                <ColumnDefinition Width="Auto"/>
            </Grid.ColumnDefinitions>
            <TextBlock Text="Recent Triggered Alerts (Session)" FontSize="11" FontWeight="SemiBold" Foreground="#8FA3B8" VerticalAlignment="Center"/>
            <Button Name="BtnClearAlertLog" Grid.Column="1" Content="Clear Log" Style="{StaticResource DarkBtn}" Padding="8,2" FontSize="10.5"/>
        </Grid>

        <!-- Alert Log List -->
        <Border Grid.Row="3" Background="#1E1E1E" BorderBrush="#20FFFFFF" BorderThickness="1" CornerRadius="7" Padding="6">
            <ScrollViewer VerticalScrollBarVisibility="Auto">
                <StackPanel Name="AlertLogPanel"/>
            </ScrollViewer>
        </Border>

        <!-- Footer Buttons -->
        <Grid Grid.Row="4" Margin="0,12,0,0">
            <Grid.ColumnDefinitions>
                <ColumnDefinition Width="*"/>
                <ColumnDefinition Width="Auto"/>
            </Grid.ColumnDefinitions>
            <Button Name="BtnTestAlert" Grid.Column="0" Content="Test Notification" Style="{StaticResource DarkBtn}" HorizontalAlignment="Left"/>
            <StackPanel Grid.Column="1" Orientation="Horizontal">
                <Button Name="BtnSaveAlerts"  Content="Save"  Style="{StaticResource AccentBtn}" Padding="18,6" Margin="0,0,8,0"/>
                <Button Name="BtnCloseAlerts" Content="Close" Style="{StaticResource DarkBtn}"   Padding="14,6"/>
            </StackPanel>
        </Grid>
    </Grid>
</Window>
"@

    $aReader = [System.Xml.XmlReader]::Create([System.IO.StringReader]::new($alertXaml))
    $aWin = [System.Windows.Markup.XamlReader]::Load($aReader)
    $script:smartAlertWindow = $aWin

    $script:alertCtx = @{
        Win            = $aWin
        ChkPing        = $aWin.FindName('ChkAlertPing')
        TxtPing        = $aWin.FindName('TxtAlertPing')
        ChkLoss        = $aWin.FindName('ChkAlertLoss')
        TxtLoss        = $aWin.FindName('TxtAlertLoss')
        ChkSpeed       = $aWin.FindName('ChkAlertSpeed')
        TxtSpeed       = $aWin.FindName('TxtAlertSpeed')
        ChkSpeedActive = $aWin.FindName('ChkAlertSpeedActive')
        ChkDisc        = $aWin.FindName('ChkAlertDisc')
        TxtDisc        = $aWin.FindName('TxtAlertDisc')
        TxtCooldown    = $aWin.FindName('TxtAlertCooldown')
        AlertLogPanel  = $aWin.FindName('AlertLogPanel')
    }

    # Populate current config values
    $script:alertCtx.ChkPing.IsChecked        = [bool]$script:Config.AlertPingEnabled
    $script:alertCtx.TxtPing.Text             = [string]$script:Config.AlertPingThresholdMs
    $script:alertCtx.ChkLoss.IsChecked        = [bool]$script:Config.AlertLossEnabled
    $script:alertCtx.TxtLoss.Text             = [string]$script:Config.AlertLossThresholdPct
    $script:alertCtx.ChkSpeed.IsChecked       = [bool]$script:Config.AlertLowSpeedEnabled
    $script:alertCtx.TxtSpeed.Text            = [string]$script:Config.AlertLowSpeedThresholdMbps
    $script:alertCtx.ChkSpeedActive.IsChecked = [bool]$script:Config.AlertLowSpeedActiveOnly
    $script:alertCtx.ChkDisc.IsChecked        = [bool]$script:Config.AlertDisconnectEnabled
    $script:alertCtx.TxtDisc.Text             = [string]$script:Config.AlertDisconnectSeconds
    $script:alertCtx.TxtCooldown.Text         = [string]$script:Config.AlertCooldownSeconds

    $script:smartAlertLogRefreshAction = {
        $ctx = $script:alertCtx
        if (-not $ctx -or -not $ctx.AlertLogPanel) { return }
        $ctx.AlertLogPanel.Children.Clear()
        if ($script:smartAlertLog.Count -eq 0) {
            $tb = New-Object System.Windows.Controls.TextBlock
            $tb.Text = 'No Smart Alerts triggered in this session yet.'
            $tb.Foreground = $brushConverter.ConvertFromString('#6C7F94')
            $tb.FontSize = 11
            $tb.Margin = New-Object System.Windows.Thickness(6, 12, 6, 6)
            $ctx.AlertLogPanel.Children.Add($tb) | Out-Null
            return
        }
        foreach ($entry in $script:smartAlertLog) {
            $row = New-Object System.Windows.Controls.TextBlock
            $row.Text = "[$($entry.Time)] $($entry.Rule): $($entry.Message)"
            $row.FontSize = 10.5
            $row.TextWrapping = [System.Windows.TextWrapping]::Wrap
            $row.Margin = New-Object System.Windows.Thickness(4, 2, 4, 2)
            $row.Foreground = if ($entry.Level -eq 'Error') {
                $brushConverter.ConvertFromString('#FF6B7A')
            } elseif ($entry.Level -eq 'Info') {
                $brushConverter.ConvertFromString('#38E1B0')
            } else {
                $brushConverter.ConvertFromString('#FFA447')
            }
            $ctx.AlertLogPanel.Children.Add($row) | Out-Null
        }
    }
    & $script:smartAlertLogRefreshAction

    $aWin.FindName('BtnClearAlertLog').Add_Click({
        $script:smartAlertLog.Clear()
        if ($script:smartAlertLogRefreshAction) { & $script:smartAlertLogRefreshAction }
    })

    $aWin.FindName('BtnTestAlert').Add_Click({
        $script:smartAlertState.LastFired.Remove('TestAlert')
        [void](Invoke-SmartAlertFire 'TestAlert' 'Smart Alert Test' 'Notifications are working! Your configured alert rules will appear here.' 'Info')
    })

    $aWin.FindName('BtnSaveAlerts').Add_Click({
        $ctx = $script:alertCtx
        if (-not $ctx) { return }
        $pVal = 0; $lVal = 0.0; $sVal = 0.0; $dVal = 0; $cVal = 0
        if (-not [int]::TryParse($ctx.TxtPing.Text.Trim(), [ref]$pVal) -or $pVal -lt 10) {
            [System.Windows.MessageBox]::Show("Ping threshold must be an integer >= 10 ms.", "NetSpeedTaskbar", [System.Windows.MessageBoxButton]::OK, [System.Windows.MessageBoxImage]::Warning) | Out-Null; return
        }
        if (-not [double]::TryParse($ctx.TxtLoss.Text.Trim(), [System.Globalization.NumberStyles]::Float, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$lVal) -or $lVal -le 0 -or $lVal -gt 100) {
            [System.Windows.MessageBox]::Show("Packet loss threshold must be between 0.1 and 100%.", "NetSpeedTaskbar", [System.Windows.MessageBoxButton]::OK, [System.Windows.MessageBoxImage]::Warning) | Out-Null; return
        }
        if (-not [double]::TryParse($ctx.TxtSpeed.Text.Trim(), [System.Globalization.NumberStyles]::Float, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$sVal) -or $sVal -le 0) {
            [System.Windows.MessageBox]::Show("Download speed threshold must be > 0 Mbps.", "NetSpeedTaskbar", [System.Windows.MessageBoxButton]::OK, [System.Windows.MessageBoxImage]::Warning) | Out-Null; return
        }
        if (-not [int]::TryParse($ctx.TxtDisc.Text.Trim(), [ref]$dVal) -or $dVal -lt 5) {
            [System.Windows.MessageBox]::Show("Disconnect duration must be an integer >= 5 seconds.", "NetSpeedTaskbar", [System.Windows.MessageBoxButton]::OK, [System.Windows.MessageBoxImage]::Warning) | Out-Null; return
        }
        if (-not [int]::TryParse($ctx.TxtCooldown.Text.Trim(), [ref]$cVal) -or $cVal -lt 10) {
            [System.Windows.MessageBox]::Show("Cooldown must be an integer >= 10 seconds.", "NetSpeedTaskbar", [System.Windows.MessageBoxButton]::OK, [System.Windows.MessageBoxImage]::Warning) | Out-Null; return
        }

        $script:Config.AlertPingEnabled           = [bool]$ctx.ChkPing.IsChecked
        $script:Config.AlertPingThresholdMs       = $pVal
        $script:Config.AlertLossEnabled           = [bool]$ctx.ChkLoss.IsChecked
        $script:Config.AlertLossThresholdPct      = $lVal
        $script:Config.AlertLowSpeedEnabled       = [bool]$ctx.ChkSpeed.IsChecked
        $script:Config.AlertLowSpeedThresholdMbps = $sVal
        $script:Config.AlertLowSpeedActiveOnly    = [bool]$ctx.ChkSpeedActive.IsChecked
        $script:Config.AlertDisconnectEnabled     = [bool]$ctx.ChkDisc.IsChecked
        $script:Config.AlertDisconnectSeconds     = $dVal
        $script:Config.AlertCooldownSeconds       = $cVal
        Save-Config
        if ($script:updateSmartAlertsMenuAction) { & $script:updateSmartAlertsMenuAction }
        if ($ctx.Win) { $ctx.Win.Close() }
    })

    $aWin.FindName('BtnCloseAlerts').Add_Click({
        if ($script:alertCtx -and $script:alertCtx.Win) { $script:alertCtx.Win.Close() }
    })
    $aWin.Add_Closed({
        $script:smartAlertWindow = $null
        $script:smartAlertLogRefreshAction = $null
        $script:alertCtx = $null
    })
    $aWin.Show()
}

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
# 9d. Advanced Analytics Window (Bandwidth, Latency, App Usage & Network Events)
# ------------------------------------------------------------------------------
function Show-AdvancedAnalyticsWindow([string]$initialTab = 'Bandwidth') {
    if ($script:analyticsWindow -and $script:analyticsWindow.IsLoaded) {
        try {
            $script:analyticsWindow.Activate() | Out-Null
            if ($script:analyticsRefreshAct) { & $script:analyticsRefreshAct }
            return
        } catch {
            $script:analyticsWindow = $null
        }
    }

    $anaXaml = @"
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="NetSpeedTaskbar - Advanced Analytics"
        Width="780" Height="600"
        MinWidth="660" MinHeight="480"
        WindowStartupLocation="CenterScreen"
        Background="#181818"
        Foreground="#F2F2F2"
        FontFamily="Segoe UI Variable Text, Segoe UI"
        SnapsToDevicePixels="True">
    <Window.Resources>
        <Style x:Key="AnaTabBtn" TargetType="Button">
            <Setter Property="Background" Value="#242424"/>
            <Setter Property="Foreground" Value="#B2C4D4"/>
            <Setter Property="BorderBrush" Value="#2AFFFFFF"/>
            <Setter Property="BorderThickness" Value="1"/>
            <Setter Property="Padding" Value="13,6"/>
            <Setter Property="FontSize" Value="12"/>
            <Setter Property="Cursor" Value="Hand"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="Button">
                        <Border Name="Bd" Background="{TemplateBinding Background}"
                                BorderBrush="{TemplateBinding BorderBrush}"
                                BorderThickness="{TemplateBinding BorderThickness}"
                                CornerRadius="6" Padding="{TemplateBinding Padding}">
                            <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
                        </Border>
                        <ControlTemplate.Triggers>
                            <Trigger Property="IsMouseOver" Value="True">
                                <Setter TargetName="Bd" Property="Background" Value="#323232"/>
                            </Trigger>
                        </ControlTemplate.Triggers>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>
        <Style x:Key="AnaSmallBtn" TargetType="Button" BasedOn="{StaticResource AnaTabBtn}">
            <Setter Property="Padding" Value="9,4"/>
            <Setter Property="FontSize" Value="11"/>
        </Style>
    </Window.Resources>

    <Grid Margin="18,16">
        <Grid.RowDefinitions>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="*"/>
            <RowDefinition Height="Auto"/>
        </Grid.RowDefinitions>

        <!-- Header + Navigation Tabs -->
        <Grid Grid.Row="0" Margin="0,0,0,12">
            <Grid.ColumnDefinitions>
                <ColumnDefinition Width="*"/>
                <ColumnDefinition Width="Auto"/>
            </Grid.ColumnDefinitions>
            <StackPanel Grid.Column="0">
                <TextBlock Text="Advanced Network Analytics" FontSize="18" FontWeight="SemiBold" Foreground="#FFFFFF"/>
                <TextBlock Name="AnaSubtitle" Text="Live rolling telemetry (last 3 minutes)" FontSize="11" Foreground="#8FA3B8" Margin="0,2,0,0"/>
            </StackPanel>
            <StackPanel Grid.Column="1" Orientation="Horizontal" VerticalAlignment="Center">
                <Button Name="BtnAnaBw"     Content="Bandwidth"     Style="{StaticResource AnaTabBtn}" Margin="0,0,6,0"/>
                <Button Name="BtnAnaLat"    Content="Latency"       Style="{StaticResource AnaTabBtn}" Margin="0,0,6,0"/>
                <Button Name="BtnAnaApps"   Content="App Usage"     Style="{StaticResource AnaTabBtn}" Margin="0,0,6,0"/>
                <Button Name="BtnAnaEvents" Content="Network Events" Style="{StaticResource AnaTabBtn}"/>
            </StackPanel>
        </Grid>

        <!-- Dynamic KPI Strip (4 Cards) -->
        <Grid Grid.Row="1" Margin="0,0,0,12">
            <Grid.ColumnDefinitions>
                <ColumnDefinition Width="*"/>
                <ColumnDefinition Width="*"/>
                <ColumnDefinition Width="*"/>
                <ColumnDefinition Width="*"/>
            </Grid.ColumnDefinitions>
            <Border Grid.Column="0" Background="#222222" BorderBrush="#20FFFFFF" BorderThickness="1" CornerRadius="8" Padding="11,8" Margin="0,0,8,0">
                <StackPanel>
                    <TextBlock Name="AnaKpi1Title" Text="PEAK DOWNLOAD" FontSize="9.5" Foreground="#8FA3B8" FontWeight="SemiBold"/>
                    <TextBlock Name="AnaKpi1Val"   Text="0 KB/s"        FontSize="16"  Foreground="#38E1B0" FontWeight="SemiBold" Typography.NumeralAlignment="Tabular" Margin="0,2,0,0"/>
                    <TextBlock Name="AnaKpi1Sub"   Text="Avg: 0 KB/s"   FontSize="9.5" Foreground="#6C7F94"/>
                </StackPanel>
            </Border>
            <Border Grid.Column="1" Background="#222222" BorderBrush="#20FFFFFF" BorderThickness="1" CornerRadius="8" Padding="11,8" Margin="0,0,8,0">
                <StackPanel>
                    <TextBlock Name="AnaKpi2Title" Text="PEAK UPLOAD" FontSize="9.5" Foreground="#8FA3B8" FontWeight="SemiBold"/>
                    <TextBlock Name="AnaKpi2Val"   Text="0 KB/s"      FontSize="16"  Foreground="#FFA447" FontWeight="SemiBold" Typography.NumeralAlignment="Tabular" Margin="0,2,0,0"/>
                    <TextBlock Name="AnaKpi2Sub"   Text="Avg: 0 KB/s" FontSize="9.5" Foreground="#6C7F94"/>
                </StackPanel>
            </Border>
            <Border Grid.Column="2" Background="#222222" BorderBrush="#20FFFFFF" BorderThickness="1" CornerRadius="8" Padding="11,8" Margin="0,0,8,0">
                <StackPanel>
                    <TextBlock Name="AnaKpi3Title" Text="QUALITY SCORE" FontSize="9.5" Foreground="#8FA3B8" FontWeight="SemiBold"/>
                    <TextBlock Name="AnaKpi3Val"   Text="--/100"        FontSize="16"  Foreground="#60CDFF" FontWeight="SemiBold" Typography.NumeralAlignment="Tabular" Margin="0,2,0,0"/>
                    <TextBlock Name="AnaKpi3Sub"   Text="Checking..."   FontSize="9.5" Foreground="#6C7F94"/>
                </StackPanel>
            </Border>
            <Border Grid.Column="3" Background="#222222" BorderBrush="#20FFFFFF" BorderThickness="1" CornerRadius="8" Padding="11,8">
                <StackPanel>
                    <TextBlock Name="AnaKpi4Title" Text="SESSION TOTAL" FontSize="9.5" Foreground="#8FA3B8" FontWeight="SemiBold"/>
                    <TextBlock Name="AnaKpi4Val"   Text="0 B"           FontSize="16"  Foreground="#FFFFFF" FontWeight="SemiBold" Typography.NumeralAlignment="Tabular" Margin="0,2,0,0"/>
                    <TextBlock Name="AnaKpi4Sub"   Text="Today: 0 B"    FontSize="9.5" Foreground="#6C7F94"/>
                </StackPanel>
            </Border>
        </Grid>

        <!-- Main Content Host (Switched by Tab) -->
        <Grid Grid.Row="2">
            <!-- TAB 1: BANDWIDTH GRAPH -->
            <Border Name="PanelAnaBw" Background="#1F1F1F" BorderBrush="#22FFFFFF" BorderThickness="1" CornerRadius="8" Padding="14,12" Visibility="Visible">
                <Grid>
                    <Grid.RowDefinitions>
                        <RowDefinition Height="Auto"/>
                        <RowDefinition Height="*"/>
                        <RowDefinition Height="Auto"/>
                    </Grid.RowDefinitions>
                    <Grid Grid.Row="0" Margin="0,0,0,8">
                        <StackPanel Orientation="Horizontal">
                            <Ellipse Width="8" Height="8" Fill="#38E1B0" Margin="0,0,5,0" VerticalAlignment="Center"/>
                            <TextBlock Text="Download" FontSize="11" Foreground="#D0E0F0" Margin="0,0,16,0"/>
                            <Ellipse Width="8" Height="8" Fill="#FFA447" Margin="0,0,5,0" VerticalAlignment="Center"/>
                            <TextBlock Text="Upload" FontSize="11" Foreground="#D0E0F0"/>
                        </StackPanel>
                        <TextBlock Name="AnaBwScaleLbl" Text="Scale: 0 - 10 KB/s" FontSize="10.5" Foreground="#8FA3B8" HorizontalAlignment="Right"/>
                    </Grid>
                    <Border Grid.Row="1" Background="#151515" BorderBrush="#1CFFFFFF" BorderThickness="1" CornerRadius="6" Padding="6">
                        <Canvas Name="AnaBwCanvas" ClipToBounds="True">
                            <Polygon  Name="AnaBwDownArea" Fill="#2238E1B0"/>
                            <Polygon  Name="AnaBwUpArea"   Fill="#22FFA447"/>
                            <Polyline Name="AnaBwDownLine" Stroke="#38E1B0" StrokeThickness="2"/>
                            <Polyline Name="AnaBwUpLine"   Stroke="#FFA447" StrokeThickness="2"/>
                        </Canvas>
                    </Border>
                    <Grid Grid.Row="2" Margin="0,6,0,0">
                        <TextBlock Name="AnaBwSamplesLbl" Text="Samples: 0 / 180" FontSize="10" Foreground="#6C7F94"/>
                        <TextBlock Text="Live updating every second" FontSize="10" Foreground="#6C7F94" HorizontalAlignment="Right"/>
                    </Grid>
                </Grid>
            </Border>

            <!-- TAB 2: LATENCY & STABILITY GRAPH -->
            <Border Name="PanelAnaLat" Background="#1F1F1F" BorderBrush="#22FFFFFF" BorderThickness="1" CornerRadius="8" Padding="14,12" Visibility="Collapsed">
                <Grid>
                    <Grid.RowDefinitions>
                        <RowDefinition Height="Auto"/>
                        <RowDefinition Height="*"/>
                        <RowDefinition Height="Auto"/>
                    </Grid.RowDefinitions>
                    <Grid Grid.Row="0" Margin="0,0,0,8">
                        <StackPanel Orientation="Horizontal">
                            <Ellipse Width="8" Height="8" Fill="#60CDFF" Margin="0,0,5,0" VerticalAlignment="Center"/>
                            <TextBlock Text="Latency (ms)" FontSize="11" Foreground="#D0E0F0" Margin="0,0,16,0"/>
                            <Ellipse Width="8" Height="8" Fill="#FF4D4D" Margin="0,0,5,0" VerticalAlignment="Center"/>
                            <TextBlock Text="Packet Loss (%)" FontSize="11" Foreground="#D0E0F0"/>
                        </StackPanel>
                        <TextBlock Name="AnaLatScaleLbl" Text="Scale: 0 - 100 ms" FontSize="10.5" Foreground="#8FA3B8" HorizontalAlignment="Right"/>
                    </Grid>
                    <Border Grid.Row="1" Background="#151515" BorderBrush="#1CFFFFFF" BorderThickness="1" CornerRadius="6" Padding="6">
                        <Canvas Name="AnaLatCanvas" ClipToBounds="True">
                            <Polygon  Name="AnaLatArea"  Fill="#2260CDFF"/>
                            <Polyline Name="AnaLatLine"  Stroke="#60CDFF" StrokeThickness="2"/>
                            <Polyline Name="AnaLossLine" Stroke="#FF4D4D" StrokeThickness="1.8"/>
                        </Canvas>
                    </Border>
                    <Grid Grid.Row="2" Margin="0,6,0,0">
                        <TextBlock Name="AnaLatMetaLbl" Text="Min / Avg / Max: --" FontSize="10" Foreground="#8FA3B8"/>
                        <TextBlock Name="AnaLatDnsLbl"  Text="DNS: -- ms" FontSize="10" Foreground="#8FA3B8" HorizontalAlignment="Right"/>
                    </Grid>
                </Grid>
            </Border>

            <!-- TAB 3: APPLICATION USAGE -->
            <Border Name="PanelAnaApps" Background="#1F1F1F" BorderBrush="#22FFFFFF" BorderThickness="1" CornerRadius="8" Padding="12" Visibility="Collapsed">
                <Grid>
                    <Grid.RowDefinitions>
                        <RowDefinition Height="Auto"/>
                        <RowDefinition Height="*"/>
                    </Grid.RowDefinitions>
                    <Grid Grid.Row="0" Margin="0,0,0,8">
                        <StackPanel Orientation="Horizontal">
                            <Button Name="BtnAnaAppsMonth" Content="This Month" Style="{StaticResource AnaSmallBtn}" Margin="0,0,6,0"/>
                            <Button Name="BtnAnaAppsToday" Content="Today"      Style="{StaticResource AnaSmallBtn}"/>
                        </StackPanel>
                        <Button Name="BtnAnaOpenFullApps" Content="Open Full History Viewer..." Style="{StaticResource AnaSmallBtn}" HorizontalAlignment="Right"/>
                    </Grid>
                    <ScrollViewer Grid.Row="1" VerticalScrollBarVisibility="Auto">
                        <StackPanel Name="AnaAppsList"/>
                    </ScrollViewer>
                </Grid>
            </Border>

            <!-- TAB 4: NETWORK EVENTS & TIMELINE -->
            <Border Name="PanelAnaEvents" Background="#1F1F1F" BorderBrush="#22FFFFFF" BorderThickness="1" CornerRadius="8" Padding="12" Visibility="Collapsed">
                <Grid>
                    <Grid.RowDefinitions>
                        <RowDefinition Height="Auto"/>
                        <RowDefinition Height="Auto"/>
                        <RowDefinition Height="*"/>
                    </Grid.RowDefinitions>
                    <Grid Grid.Row="0" Margin="0,0,0,8">
                        <StackPanel Orientation="Horizontal">
                            <Button Name="BtnEvtAll"  Content="All"      Style="{StaticResource AnaSmallBtn}" Margin="0,0,5,0"/>
                            <Button Name="BtnEvtErr"  Content="Errors"   Style="{StaticResource AnaSmallBtn}" Margin="0,0,5,0"/>
                            <Button Name="BtnEvtWarn" Content="Warnings" Style="{StaticResource AnaSmallBtn}" Margin="0,0,5,0"/>
                            <Button Name="BtnEvtInfo" Content="Info"     Style="{StaticResource AnaSmallBtn}"/>
                        </StackPanel>
                        <Button Name="BtnEvtClear" Content="Clear Events" Style="{StaticResource AnaSmallBtn}" HorizontalAlignment="Right"/>
                    </Grid>
                    <!-- Visual Event Timeline Graph -->
                    <Border Grid.Row="1" Background="#151515" BorderBrush="#1CFFFFFF" BorderThickness="1" CornerRadius="5" Height="34" Margin="0,0,0,8" Padding="4">
                        <Canvas Name="AnaEvtTimelineCanvas" ClipToBounds="True"/>
                    </Border>
                    <ScrollViewer Grid.Row="2" VerticalScrollBarVisibility="Auto">
                        <StackPanel Name="AnaEventsList"/>
                    </ScrollViewer>
                </Grid>
            </Border>
        </Grid>

        <!-- Footer -->
        <Grid Grid.Row="3" Margin="0,12,0,0">
            <StackPanel Orientation="Horizontal">
                <Button Name="BtnAnaToggleMini" Content="Toggle Mini Dashboard" Style="{StaticResource AnaSmallBtn}" Margin="0,0,8,0"/>
                <Button Name="BtnAnaAlerts"     Content="Smart Alerts..."       Style="{StaticResource AnaSmallBtn}"/>
            </StackPanel>
            <Button Name="BtnAnaClose" Content="Close" Style="{StaticResource AnaTabBtn}" Padding="18,5" HorizontalAlignment="Right"/>
        </Grid>
    </Grid>
</Window>
"@

    $aReader = [System.Xml.XmlReader]::Create([System.IO.StringReader]::new($anaXaml))
    $aWin = [System.Windows.Markup.XamlReader]::Load($aReader)
    $script:analyticsWindow = $aWin

    $script:anaCtx = @{
        Win             = $aWin
        Tab             = if ($initialTab -in 'Bandwidth','Latency','Apps','Events') { $initialTab } else { 'Bandwidth' }
        AppPeriod       = 'Monthly'
        EvtFilter       = 'All'
        Subtitle        = $aWin.FindName('AnaSubtitle')
        BtnBw           = $aWin.FindName('BtnAnaBw')
        BtnLat          = $aWin.FindName('BtnAnaLat')
        BtnApps         = $aWin.FindName('BtnAnaApps')
        BtnEvents       = $aWin.FindName('BtnAnaEvents')
        Kpi1T           = $aWin.FindName('AnaKpi1Title'); Kpi1V = $aWin.FindName('AnaKpi1Val'); Kpi1S = $aWin.FindName('AnaKpi1Sub')
        Kpi2T           = $aWin.FindName('AnaKpi2Title'); Kpi2V = $aWin.FindName('AnaKpi2Val'); Kpi2S = $aWin.FindName('AnaKpi2Sub')
        Kpi3T           = $aWin.FindName('AnaKpi3Title'); Kpi3V = $aWin.FindName('AnaKpi3Val'); Kpi3S = $aWin.FindName('AnaKpi3Sub')
        Kpi4T           = $aWin.FindName('AnaKpi4Title'); Kpi4V = $aWin.FindName('AnaKpi4Val'); Kpi4S = $aWin.FindName('AnaKpi4Sub')
        PanelBw         = $aWin.FindName('PanelAnaBw')
        PanelLat        = $aWin.FindName('PanelAnaLat')
        PanelApps       = $aWin.FindName('PanelAnaApps')
        PanelEvents     = $aWin.FindName('PanelAnaEvents')
        BwCanvas        = $aWin.FindName('AnaBwCanvas')
        BwDownArea      = $aWin.FindName('AnaBwDownArea')
        BwUpArea        = $aWin.FindName('AnaBwUpArea')
        BwDownLine      = $aWin.FindName('AnaBwDownLine')
        BwUpLine        = $aWin.FindName('AnaBwUpLine')
        BwScaleLbl      = $aWin.FindName('AnaBwScaleLbl')
        BwSamplesLbl    = $aWin.FindName('AnaBwSamplesLbl')
        LatCanvas       = $aWin.FindName('AnaLatCanvas')
        LatArea         = $aWin.FindName('AnaLatArea')
        LatLine         = $aWin.FindName('AnaLatLine')
        LossLine        = $aWin.FindName('AnaLossLine')
        LatScaleLbl     = $aWin.FindName('AnaLatScaleLbl')
        LatMetaLbl      = $aWin.FindName('AnaLatMetaLbl')
        LatDnsLbl       = $aWin.FindName('AnaLatDnsLbl')
        BtnAppsMonth    = $aWin.FindName('BtnAnaAppsMonth')
        BtnAppsToday    = $aWin.FindName('BtnAnaAppsToday')
        BtnOpenFullApps = $aWin.FindName('BtnAnaOpenFullApps')
        AnaAppsList     = $aWin.FindName('AnaAppsList')
        BtnEvtAll       = $aWin.FindName('BtnEvtAll')
        BtnEvtErr       = $aWin.FindName('BtnEvtErr')
        BtnEvtWarn      = $aWin.FindName('BtnEvtWarn')
        BtnEvtInfo      = $aWin.FindName('BtnEvtInfo')
        BtnEvtClear     = $aWin.FindName('BtnEvtClear')
        EvtTimeline     = $aWin.FindName('AnaEvtTimelineCanvas')
        AnaEventsList   = $aWin.FindName('AnaEventsList')
        BtnToggleMini   = $aWin.FindName('BtnAnaToggleMini')
        BtnAnaAlerts    = $aWin.FindName('BtnAnaAlerts')
        BtnAnaClose     = $aWin.FindName('BtnAnaClose')
    }

    $script:analyticsRefreshAct = {
        $ctx = $script:anaCtx
        if (-not $ctx -or -not $ctx.Win -or -not $ctx.Win.IsLoaded) { return }

        $anaSubtitle   = $ctx.Subtitle
        $btnAnaBw      = $ctx.BtnBw; $btnAnaLat = $ctx.BtnLat; $btnAnaApps = $ctx.BtnApps; $btnAnaEvents = $ctx.BtnEvents
        $kpi1T = $ctx.Kpi1T; $kpi1V = $ctx.Kpi1V; $kpi1S = $ctx.Kpi1S
        $kpi2T = $ctx.Kpi2T; $kpi2V = $ctx.Kpi2V; $kpi2S = $ctx.Kpi2S
        $kpi3T = $ctx.Kpi3T; $kpi3V = $ctx.Kpi3V; $kpi3S = $ctx.Kpi3S
        $kpi4T = $ctx.Kpi4T; $kpi4V = $ctx.Kpi4V; $kpi4S = $ctx.Kpi4S
        $panelBw = $ctx.PanelBw; $panelLat = $ctx.PanelLat; $panelApps = $ctx.PanelApps; $panelEvents = $ctx.PanelEvents
        $bwCanvas = $ctx.BwCanvas; $bwDownArea = $ctx.BwDownArea; $bwUpArea = $ctx.BwUpArea; $bwDownLine = $ctx.BwDownLine; $bwUpLine = $ctx.BwUpLine; $bwScaleLbl = $ctx.BwScaleLbl; $bwSamplesLbl = $ctx.BwSamplesLbl
        $latCanvas = $ctx.LatCanvas; $latArea = $ctx.LatArea; $latLine = $ctx.LatLine; $lossLine = $ctx.LossLine; $latScaleLbl = $ctx.LatScaleLbl; $latMetaLbl = $ctx.LatMetaLbl; $latDnsLbl = $ctx.LatDnsLbl
        $btnAppsMonth = $ctx.BtnAppsMonth; $btnAppsToday = $ctx.BtnAppsToday; $anaAppsList = $ctx.AnaAppsList
        $btnEvtAll = $ctx.BtnEvtAll; $btnEvtErr = $ctx.BtnEvtErr; $btnEvtWarn = $ctx.BtnEvtWarn; $btnEvtInfo = $ctx.BtnEvtInfo; $evtTimeline = $ctx.EvtTimeline; $anaEventsList = $ctx.AnaEventsList
        $aState = $ctx

        $bActBg  = $brushConverter.ConvertFromString('#2B4C7E')
        $bActBd  = $brushConverter.ConvertFromString('#60CDFF')
        $bIdleBg = $brushConverter.ConvertFromString('#242424')
        $bIdleBd = $brushConverter.ConvertFromString('#2AFFFFFF')
        $bWhite  = $brushConverter.ConvertFromString('#FFFFFF')
        $bMuted  = $brushConverter.ConvertFromString('#B2C4D4')
        $bMint   = $brushConverter.ConvertFromString('#38E1B0')
        $bAmber  = $brushConverter.ConvertFromString('#FFA447')
        $bBlue   = $brushConverter.ConvertFromString('#60CDFF')
        $bRed    = $brushConverter.ConvertFromString('#FF6B7A')
        $bRedBar = $brushConverter.ConvertFromString('#FF4D4D')
        $bCardBg = $brushConverter.ConvertFromString('#262626')
        $bTrack  = $brushConverter.ConvertFromString('#26FFFFFF')
        $arrowD  = [char]0x2193
        $arrowU  = [char]0x2191

        foreach ($tb in @(
            @{ B = $btnAnaBw;     K = 'Bandwidth'; P = $panelBw },
            @{ B = $btnAnaLat;    K = 'Latency';   P = $panelLat },
            @{ B = $btnAnaApps;   K = 'Apps';      P = $panelApps },
            @{ B = $btnAnaEvents; K = 'Events';    P = $panelEvents }
        )) {
            $on = ($aState.Tab -eq $tb.K)
            $tb.B.Background  = if ($on) { $bActBg } else { $bIdleBg }
            $tb.B.BorderBrush = if ($on) { $bActBd } else { $bIdleBd }
            $tb.B.Foreground  = if ($on) { $bWhite } else { $bMuted }
            $tb.P.Visibility  = if ($on) { [System.Windows.Visibility]::Visible } else { [System.Windows.Visibility]::Collapsed }
        }

        # Shared telemetry statistics
        $hist = $script:analyticsHistory
        $cnt  = $hist.Count
        $peakD = 0.0; $sumD = 0.0; $peakU = 0.0; $sumU = 0.0
        $minLat = 999999; $maxLat = 0; $sumLat = 0.0; $latCnt = 0
        foreach ($pt in $hist) {
            if ($pt.DownBps -gt $peakD) { $peakD = $pt.DownBps }
            if ($pt.UpBps   -gt $peakU) { $peakU = $pt.UpBps }
            $sumD += $pt.DownBps; $sumU += $pt.UpBps
            if ($pt.LatencyMs -ge 0) {
                if ($pt.LatencyMs -lt $minLat) { $minLat = $pt.LatencyMs }
                if ($pt.LatencyMs -gt $maxLat) { $maxLat = $pt.LatencyMs }
                $sumLat += $pt.LatencyMs; $latCnt++
            }
        }
        $avgD = if ($cnt -gt 0) { $sumD / $cnt } else { 0.0 }
        $avgU = if ($cnt -gt 0) { $sumU / $cnt } else { 0.0 }
        $avgLat = if ($latCnt -gt 0) { [int][Math]::Round($sumLat / $latCnt) } else { -1 }

        $fPeakD = Format-Speed $peakD; $fAvgD = Format-Speed $avgD
        $fPeakU = Format-Speed $peakU; $fAvgU = Format-Speed $avgU

        $kpi1T.Text = 'PEAK DOWNLOAD'; $kpi1V.Text = "$($fPeakD.Val)$($fPeakD.Unit)"; $kpi1S.Text = "Avg: $($fAvgD.Val)$($fAvgD.Unit)"
        $kpi2T.Text = 'PEAK UPLOAD';   $kpi2V.Text = "$($fPeakU.Val)$($fPeakU.Unit)"; $kpi2S.Text = "Avg: $($fAvgU.Val)$($fAvgU.Unit)"
        if ($script:currentQuality) {
            $kpi3T.Text = 'QUALITY SCORE'
            $kpi3V.Text = "$($script:currentQuality.Score)/100"
            $kpi3S.Text = "$($script:currentQuality.Label) · Loss: $($script:currentQuality.LossPct)%"
        }
        $sessTot  = $script:sessionRxBytes + $script:sessionTxBytes
        $todayTot = $script:Config.DailyRxBytes + $script:Config.DailyTxBytes
        $kpi4T.Text = 'SESSION TOTAL'; $kpi4V.Text = Format-DataSize $sessTot; $kpi4S.Text = "Today: $(Format-DataSize $todayTot)"

        if ($aState.Tab -eq 'Bandwidth') {
            $anaSubtitle.Text = 'Historical Download & Upload Bandwidth (rolling 180 samples)'
            $bwSamplesLbl.Text = "Samples: $cnt / 180"
            $w = if ($bwCanvas.ActualWidth -gt 20) { $bwCanvas.ActualWidth } else { 680.0 }
            $h = if ($bwCanvas.ActualHeight -gt 20) { $bwCanvas.ActualHeight } else { 290.0 }
            $maxY = [Math]::Max(10240.0, [Math]::Max($peakD, $peakU) * 1.15)
            $fMax = Format-Speed $maxY
            $bwScaleLbl.Text = "Scale: 0 - $($fMax.Val)$($fMax.Unit)"

            if ($cnt -ge 2) {
                $ptsD = New-Object System.Windows.Media.PointCollection
                $ptsU = New-Object System.Windows.Media.PointCollection
                $areaD = New-Object System.Windows.Media.PointCollection
                $areaU = New-Object System.Windows.Media.PointCollection
                $areaD.Add((New-Object System.Windows.Point(0, $h)))
                $areaU.Add((New-Object System.Windows.Point(0, $h)))
                for ($i = 0; $i -lt $cnt; $i++) {
                    $x = ($i / [Math]::Max(1, $cnt - 1)) * $w
                    $yD = [Math]::Max(4.0, $h - (($hist[$i].DownBps / $maxY) * ($h - 8.0)) - 2.0)
                    $yU = [Math]::Max(4.0, $h - (($hist[$i].UpBps   / $maxY) * ($h - 8.0)) - 2.0)
                    $ptsD.Add((New-Object System.Windows.Point($x, $yD)))
                    $ptsU.Add((New-Object System.Windows.Point($x, $yU)))
                    $areaD.Add((New-Object System.Windows.Point($x, $yD)))
                    $areaU.Add((New-Object System.Windows.Point($x, $yU)))
                }
                $areaD.Add((New-Object System.Windows.Point($w, $h)))
                $areaU.Add((New-Object System.Windows.Point($w, $h)))
                $bwDownLine.Points = $ptsD; $bwUpLine.Points = $ptsU
                $bwDownArea.Points = $areaD; $bwUpArea.Points = $areaU
            }
        } elseif ($aState.Tab -eq 'Latency') {
            $anaSubtitle.Text = 'Historical Latency (ms) & Packet Loss (%) (rolling 180 samples)'
            $w = if ($latCanvas.ActualWidth -gt 20) { $latCanvas.ActualWidth } else { 680.0 }
            $h = if ($latCanvas.ActualHeight -gt 20) { $latCanvas.ActualHeight } else { 290.0 }
            $maxL = [Math]::Max(100.0, $maxLat * 1.2)
            $latScaleLbl.Text = "Latency Scale: 0 - $([int]$maxL) ms"
            $latMetaLbl.Text  = if ($latCnt -gt 0) { "Min: $minLat ms   Avg: $avgLat ms   Max: $maxLat ms" } else { 'Waiting for ping samples...' }
            $latDnsLbl.Text   = if ($script:currentQuality -and $script:currentQuality.DnsMs -ge 0) { "DNS: $($script:currentQuality.DnsMs) ms   Jitter: $($script:currentQuality.JitterMs) ms" } else { 'DNS: -- ms' }

            if ($cnt -ge 2) {
                $ptsL = New-Object System.Windows.Media.PointCollection
                $areaL = New-Object System.Windows.Media.PointCollection
                $ptsLoss = New-Object System.Windows.Media.PointCollection
                $areaL.Add((New-Object System.Windows.Point(0, $h)))
                for ($i = 0; $i -lt $cnt; $i++) {
                    $x = ($i / [Math]::Max(1, $cnt - 1)) * $w
                    $lv = if ($hist[$i].LatencyMs -ge 0) { [double]$hist[$i].LatencyMs } else { $maxL }
                    $yL = [Math]::Max(4.0, $h - (($lv / $maxL) * ($h - 8.0)) - 2.0)
                    $yP = [Math]::Max(4.0, $h - (([Math]::Min(100.0, [double]$hist[$i].LossPct) / 100.0) * ($h - 8.0)) - 2.0)
                    $ptsL.Add((New-Object System.Windows.Point($x, $yL)))
                    $areaL.Add((New-Object System.Windows.Point($x, $yL)))
                    $ptsLoss.Add((New-Object System.Windows.Point($x, $yP)))
                }
                $areaL.Add((New-Object System.Windows.Point($w, $h)))
                $latLine.Points = $ptsL; $latArea.Points = $areaL; $lossLine.Points = $ptsLoss
            }
        } elseif ($aState.Tab -eq 'Apps') {
            $anaSubtitle.Text = "Top Application Data Consumption ($($aState.AppPeriod))"
            $btnAppsMonth.Background = if ($aState.AppPeriod -eq 'Monthly') { $bActBg } else { $bIdleBg }
            $btnAppsToday.Background = if ($aState.AppPeriod -eq 'Daily')   { $bActBg } else { $bIdleBg }
            $anaAppsList.Children.Clear()
            $map = if ($aState.AppPeriod -eq 'Daily') { $script:AppUsage.Daily } else { $script:AppUsage.Monthly }
            $rows = @(Get-AppUsageSortedList $map 'Total' | Select-Object -First 15)
            if ($rows.Count -eq 0) {
                $tb = New-Object System.Windows.Controls.TextBlock
                $tb.Text = 'No per-app usage recorded yet for this period.'
                $tb.Foreground = $bMuted; $tb.Margin = New-Object System.Windows.Thickness(8, 24, 8, 8)
                $anaAppsList.Children.Add($tb) | Out-Null
            } else {
                $maxTot = [Math]::Max(1L, $rows[0].Total)
                $rk = 0
                foreach ($r in $rows) {
                    $rk++
                    $c = New-Object System.Windows.Controls.Border
                    $c.Background = $bCardBg; $c.CornerRadius = New-Object System.Windows.CornerRadius(6)
                    $c.Padding = New-Object System.Windows.Thickness(10, 7, 10, 7); $c.Margin = New-Object System.Windows.Thickness(0, 2, 0, 2)
                    $sp = New-Object System.Windows.Controls.StackPanel
                    $g = New-Object System.Windows.Controls.Grid
                    $g.ColumnDefinitions.Add((New-Object System.Windows.Controls.ColumnDefinition))
                    $cr = New-Object System.Windows.Controls.ColumnDefinition; $cr.Width = [System.Windows.GridLength]::Auto
                    $g.ColumnDefinitions.Add($cr)
                    $t1 = New-Object System.Windows.Controls.TextBlock; $t1.Text = "#$rk  $($r.Name)"; $t1.FontSize = 12; $t1.FontWeight = [System.Windows.FontWeights]::SemiBold; $t1.Foreground = $bWhite
                    $t2 = New-Object System.Windows.Controls.TextBlock; $t2.Text = ("{0} ({1:0.1}%)   {2}{3} / {4}{5}" -f (Format-DataSize $r.Total), $r.Pct, $arrowD, (Format-DataSize $r.Rx), $arrowU, (Format-DataSize $r.Tx)); $t2.FontSize = 11; $t2.Foreground = $bMuted
                    [System.Windows.Controls.Grid]::SetColumn($t1, 0); [System.Windows.Controls.Grid]::SetColumn($t2, 1)
                    $g.Children.Add($t1) | Out-Null; $g.Children.Add($t2) | Out-Null
                    $sp.Children.Add($g) | Out-Null

                    $trk = New-Object System.Windows.Controls.Border; $trk.Height = 5; $trk.Background = $bTrack; $trk.CornerRadius = New-Object System.Windows.CornerRadius(2.5); $trk.Margin = New-Object System.Windows.Thickness(0, 5, 0, 0)
                    $bh = New-Object System.Windows.Controls.StackPanel; $bh.Orientation = [System.Windows.Controls.Orientation]::Horizontal
                    $rxW = if ($r.Rx -gt 0) { [Math]::Max(2.0, ($r.Rx / [double]$maxTot) * 650.0) } else { 0.0 }
                    $txW = if ($r.Tx -gt 0) { [Math]::Max(2.0, ($r.Tx / [double]$maxTot) * 650.0) } else { 0.0 }
                    if ($rxW -gt 0) { $b1 = New-Object System.Windows.Controls.Border; $b1.Width = $rxW; $b1.Height = 5; $b1.Background = $bMint;  $bh.Children.Add($b1) | Out-Null }
                    if ($txW -gt 0) { $b2 = New-Object System.Windows.Controls.Border; $b2.Width = $txW; $b2.Height = 5; $b2.Background = $bAmber; $bh.Children.Add($b2) | Out-Null }
                    $trk.Child = $bh; $sp.Children.Add($trk) | Out-Null
                    $c.Child = $sp; $anaAppsList.Children.Add($c) | Out-Null
                }
            }
        } elseif ($aState.Tab -eq 'Events') {
            $anaSubtitle.Text = "Network Events & Outage Timeline ($($script:networkEventLog.Count) recorded events)"
            foreach ($eb in @(
                @{ B = $btnEvtAll;  K = 'All' },
                @{ B = $btnEvtErr;  K = 'Error' },
                @{ B = $btnEvtWarn; K = 'Warning' },
                @{ B = $btnEvtInfo; K = 'Info' }
            )) {
                $eb.B.Background = if ($aState.EvtFilter -eq $eb.K) { $bActBg } else { $bIdleBg }
            }

            # Draw Visual Event Timeline Graph
            $evtTimeline.Children.Clear()
            $tw = if ($evtTimeline.ActualWidth -gt 20) { $evtTimeline.ActualWidth } else { 680.0 }
            $th = if ($evtTimeline.ActualHeight -gt 10) { $evtTimeline.ActualHeight } else { 24.0 }
            $allEvts = @($script:networkEventLog)
            if ($allEvts.Count -gt 0) {
                $tMin = $allEvts[$allEvts.Count - 1].Time
                $tMax = [DateTime]::Now
                $spanSec = [Math]::Max(1.0, $tMax.Subtract($tMin).TotalSeconds)
                foreach ($ev in $allEvts) {
                    $xPos = [Math]::Max(2.0, [Math]::Min($tw - 6.0, ($ev.Time.Subtract($tMin).TotalSeconds / $spanSec) * ($tw - 8.0)))
                    $tick = New-Object System.Windows.Shapes.Rectangle
                    $tick.Width  = 4
                    $tick.Height = $th - 4
                    $tick.RadiusX = 2; $tick.RadiusY = 2
                    $tick.Fill = if ($ev.Level -eq 'Error') { $bRedBar } elseif ($ev.Level -eq 'Warning') { $bAmber } else { $bMint }
                    $tick.ToolTip = "[$($ev.TimeStr)] $($ev.Category): $($ev.Message)"
                    [System.Windows.Controls.Canvas]::SetLeft($tick, $xPos)
                    [System.Windows.Controls.Canvas]::SetTop($tick, 2)
                    $evtTimeline.Children.Add($tick) | Out-Null
                }
            }

            $anaEventsList.Children.Clear()
            $filtered = if ($aState.EvtFilter -eq 'All') { $allEvts } else { @($allEvts | Where-Object { $_.Level -eq $aState.EvtFilter }) }
            if ($filtered.Count -eq 0) {
                $tb = New-Object System.Windows.Controls.TextBlock
                $tb.Text = 'No network events match the current filter.'
                $tb.Foreground = $bMuted; $tb.Margin = New-Object System.Windows.Thickness(8, 18, 8, 8)
                $anaEventsList.Children.Add($tb) | Out-Null
            } else {
                foreach ($ev in $filtered) {
                    $tb = New-Object System.Windows.Controls.TextBlock
                    $tb.Text = "[$($ev.TimeStr)]  $($ev.Category)  —  $($ev.Message)"
                    $tb.FontSize = 11
                    $tb.TextWrapping = [System.Windows.TextWrapping]::Wrap
                    $tb.Margin = New-Object System.Windows.Thickness(4, 3, 4, 3)
                    $tb.Foreground = if ($ev.Level -eq 'Error') { $bRed } elseif ($ev.Level -eq 'Warning') { $bAmber } else { $bMint }
                    $anaEventsList.Children.Add($tb) | Out-Null
                }
            }
        }
    }

    $script:anaCtx.BtnBw.Add_Click({     if ($script:anaCtx) { $script:anaCtx.Tab = 'Bandwidth'; & $script:analyticsRefreshAct } })
    $script:anaCtx.BtnLat.Add_Click({    if ($script:anaCtx) { $script:anaCtx.Tab = 'Latency';   & $script:analyticsRefreshAct } })
    $script:anaCtx.BtnApps.Add_Click({   if ($script:anaCtx) { $script:anaCtx.Tab = 'Apps';      & $script:analyticsRefreshAct } })
    $script:anaCtx.BtnEvents.Add_Click({ if ($script:anaCtx) { $script:anaCtx.Tab = 'Events';    & $script:analyticsRefreshAct } })
    $script:anaCtx.BtnAppsMonth.Add_Click({ if ($script:anaCtx) { $script:anaCtx.AppPeriod = 'Monthly'; & $script:analyticsRefreshAct } })
    $script:anaCtx.BtnAppsToday.Add_Click({ if ($script:anaCtx) { $script:anaCtx.AppPeriod = 'Daily';   & $script:analyticsRefreshAct } })
    $script:anaCtx.BtnOpenFullApps.Add_Click({ if ($script:anaCtx) { Show-AppUsageHistoryWindow $script:anaCtx.AppPeriod } })
    $script:anaCtx.BtnEvtAll.Add_Click({  if ($script:anaCtx) { $script:anaCtx.EvtFilter = 'All';     & $script:analyticsRefreshAct } })
    $script:anaCtx.BtnEvtErr.Add_Click({  if ($script:anaCtx) { $script:anaCtx.EvtFilter = 'Error';   & $script:analyticsRefreshAct } })
    $script:anaCtx.BtnEvtWarn.Add_Click({ if ($script:anaCtx) { $script:anaCtx.EvtFilter = 'Warning'; & $script:analyticsRefreshAct } })
    $script:anaCtx.BtnEvtInfo.Add_Click({ if ($script:anaCtx) { $script:anaCtx.EvtFilter = 'Info';    & $script:analyticsRefreshAct } })
    $script:anaCtx.BtnEvtClear.Add_Click({ $script:networkEventLog.Clear(); if ($script:analyticsRefreshAct) { & $script:analyticsRefreshAct } })
    $script:anaCtx.BtnToggleMini.Add_Click({ Set-MiniDashboardVisible (-not [bool]$script:Config.ShowMiniDashboard) $true })
    $script:anaCtx.BtnAnaAlerts.Add_Click({ Show-SmartAlertsWindow })
    $script:anaCtx.BtnAnaClose.Add_Click({ if ($script:anaCtx -and $script:anaCtx.Win) { $script:anaCtx.Win.Close() } })
    $aWin.Add_SizeChanged({ if ($script:analyticsRefreshAct) { & $script:analyticsRefreshAct } })
    $aWin.Add_Closed({
        $script:analyticsWindow     = $null
        $script:analyticsRefreshAct = $null
        $script:anaCtx              = $null
    })

    $aWin.Show()
    & $script:analyticsRefreshAct
}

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

function Show-AboutWindow {
    if ($script:aboutWindow -and $script:aboutWindow.IsLoaded) {
        try { $script:aboutWindow.Activate() | Out-Null; return } catch { $script:aboutWindow = $null }
    }
    $aboutXaml = @"
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="About NetSpeedTaskbar"
        Width="420" Height="315"
        ResizeMode="NoResize"
        WindowStartupLocation="CenterScreen"
        Background="#181818"
        Foreground="#F2F2F2"
        FontFamily="Segoe UI Variable Text, Segoe UI">
    <Grid Margin="20,18">
        <Grid.RowDefinitions>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="*"/>
            <RowDefinition Height="Auto"/>
        </Grid.RowDefinitions>
        <StackPanel Grid.Row="0" Margin="0,0,0,12">
            <TextBlock Text="NetSpeedTaskbar" FontSize="20" FontWeight="SemiBold" Foreground="#FFFFFF"/>
            <TextBlock Text="Windows 11 Native Edition  ·  Version 2.0.0" FontSize="11.5" Foreground="#38E1B0" Margin="0,2,0,0"/>
        </StackPanel>
        <Border Grid.Row="1" Background="#222222" BorderBrush="#22FFFFFF" BorderThickness="1" CornerRadius="8" Padding="14,11">
            <StackPanel>
                <TextBlock Text="Lightweight, zero-dependency Windows 11 taskbar network monitor with real-time throughput, 3-layer Internet Health diagnostics, Connection Quality Score, Wi-Fi WLAN analytics, per-app usage history, data caps, and smart alerts." TextWrapping="Wrap" FontSize="11.5" Foreground="#D0E0F0" LineHeight="18"/>
                <TextBlock Text="Author: Emmanuel Kgaphola" FontSize="11" Foreground="#8FA3B8" Margin="0,12,0,2"/>
                <TextBlock Name="AboutConfigPath" Text="Config: %APPDATA%\NetSpeedTaskbar" FontSize="10.5" Foreground="#6C7F94" TextTrimming="CharacterEllipsis"/>
            </StackPanel>
        </Border>
        <Grid Grid.Row="2" Margin="0,14,0,0">
            <Button Name="BtnAboutOpenCfg" Content="Open Config Folder" Background="#252525" Foreground="#D0E0F0" BorderBrush="#2EFFFFFF" BorderThickness="1" Padding="12,5" FontSize="11.5" HorizontalAlignment="Left" Cursor="Hand"/>
            <Button Name="BtnAboutClose"   Content="Close"              Background="#2B4C7E" Foreground="#FFFFFF" BorderBrush="#60CDFF"   BorderThickness="1" Padding="18,5" FontSize="11.5" HorizontalAlignment="Right" Cursor="Hand"/>
        </Grid>
    </Grid>
</Window>
"@
    $r = [System.Xml.XmlReader]::Create([System.IO.StringReader]::new($aboutXaml))
    $aw = [System.Windows.Markup.XamlReader]::Load($r)
    $script:aboutWindow = $aw
    $aw.FindName('AboutConfigPath').Text = "Config: $configDir"
    $aw.FindName('BtnAboutOpenCfg').Add_Click({ try { Start-Process explorer.exe $configDir } catch { } })
    $aw.FindName('BtnAboutClose').Add_Click({ if ($script:aboutWindow) { $script:aboutWindow.Close() } })
    $aw.Add_Closed({ $script:aboutWindow = $null })
    $aw.Show()
}

function Show-NetworkDiagnosticsWindow {
    param(
        [string]$TestType = 'Full', # Full, Internet, Gateway, Latency, PacketLoss, Dns, Traceroute
        [string]$CustomTarget = ''
    )

    # Prompt for Traceroute target if requested without target
    if ($TestType -eq 'Traceroute' -and [string]::IsNullOrWhiteSpace($CustomTarget)) {
        $defHost = if ($script:Config.HealthInternetTarget -and $script:Config.HealthInternetTarget -ne 'Auto') { $script:Config.HealthInternetTarget } else { '1.1.1.1' }
        $inTarget = [Microsoft.VisualBasic.Interaction]::InputBox(
            "Enter destination IP address or hostname for Traceroute:`n(e.g. 1.1.1.1, 8.8.8.8, cloudflare.com)",
            "NetSpeedTaskbar - Traceroute",
            $defHost
        )
        if ([string]::IsNullOrWhiteSpace($inTarget)) { return }
        $CustomTarget = $inTarget.Trim()
    }

    Stop-RunningDiagnostics
    if ($script:diagWindow -and $script:diagWindow.IsLoaded) {
        try { $script:diagWindow.Close() } catch { }
    }

    $diagXaml = @"
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="NetSpeedTaskbar - Network Diagnostics"
        Width="600" Height="500"
        MinWidth="500" MinHeight="380"
        WindowStartupLocation="CenterScreen"
        Background="#181818"
        Foreground="#F2F2F2"
        FontFamily="Segoe UI Variable Text, Segoe UI"
        SnapsToDevicePixels="True">
    <Window.Resources>
        <Style x:Key="DiagBtn" TargetType="Button">
            <Setter Property="Background" Value="#252525"/>
            <Setter Property="Foreground" Value="#F2F2F2"/>
            <Setter Property="BorderBrush" Value="#2EFFFFFF"/>
            <Setter Property="BorderThickness" Value="1"/>
            <Setter Property="Padding" Value="12,5"/>
            <Setter Property="FontSize" Value="11.5"/>
            <Setter Property="Cursor" Value="Hand"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="Button">
                        <Border Name="Bd" Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="{TemplateBinding BorderThickness}" CornerRadius="6" Padding="{TemplateBinding Padding}">
                            <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
                        </Border>
                        <ControlTemplate.Triggers>
                            <Trigger Property="IsMouseOver" Value="True">
                                <Setter TargetName="Bd" Property="Background" Value="#343434"/>
                            </Trigger>
                        </ControlTemplate.Triggers>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>
    </Window.Resources>
    <Grid Margin="18,16">
        <Grid.RowDefinitions>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="*"/>
            <RowDefinition Height="Auto"/>
        </Grid.RowDefinitions>

        <Grid Grid.Row="0" Margin="0,0,0,10">
            <Grid.ColumnDefinitions>
                <ColumnDefinition Width="*"/>
                <ColumnDefinition Width="Auto"/>
            </Grid.ColumnDefinitions>
            <StackPanel Grid.Column="0">
                <TextBlock Name="DiagTitle"    Text="Network Diagnostics" FontSize="17" FontWeight="SemiBold" Foreground="#FFFFFF"/>
                <TextBlock Name="DiagSubtitle" Text="Running asynchronous diagnostics..." FontSize="11" Foreground="#8FA3B8" Margin="0,2,0,0"/>
            </StackPanel>
            <Border Name="DiagOverallBadge" Grid.Column="1" Background="#26808080" BorderBrush="#66808080" BorderThickness="1" CornerRadius="10" Padding="10,4" VerticalAlignment="Center">
                <TextBlock Name="DiagOverallText" Text="Running..." FontSize="11" FontWeight="SemiBold" Foreground="#D0E0F0"/>
            </Border>
        </Grid>

        <!-- Progress Bar -->
        <ProgressBar Name="DiagProgress" Grid.Row="1" Height="4" IsIndeterminate="True" Background="#24FFFFFF" Foreground="#38E1B0" BorderThickness="0" Margin="0,0,0,10"/>

        <!-- Results Cards -->
        <Border Grid.Row="2" Background="#1E1E1E" BorderBrush="#22FFFFFF" BorderThickness="1" CornerRadius="8" Padding="8">
            <ScrollViewer VerticalScrollBarVisibility="Auto">
                <StackPanel Name="DiagResultsPanel"/>
            </ScrollViewer>
        </Border>

        <!-- Footer -->
        <Grid Grid.Row="3" Margin="0,12,0,0">
            <StackPanel Orientation="Horizontal">
                <Button Name="BtnDiagRerun"  Content="Re-Run"      Style="{StaticResource DiagBtn}" Margin="0,0,8,0"/>
                <Button Name="BtnDiagCancel" Content="Cancel"      Style="{StaticResource DiagBtn}" Margin="0,0,8,0"/>
                <Button Name="BtnDiagCopy"   Content="Copy Report" Style="{StaticResource DiagBtn}"/>
            </StackPanel>
            <Button Name="BtnDiagClose" Content="Close" Style="{StaticResource DiagBtn}" Padding="18,5" HorizontalAlignment="Right"/>
        </Grid>
    </Grid>
</Window>
"@

    $dReader = [System.Xml.XmlReader]::Create([System.IO.StringReader]::new($diagXaml))
    $dWin = [System.Windows.Markup.XamlReader]::Load($dReader)
    $script:diagWindow = $dWin

    $titleMap = @{
        'Full'       = 'Full Network Diagnostics'
        'Internet'   = 'Internet Connection Test'
        'Gateway'    = 'Gateway Ping Test'
        'Latency'    = 'Internet Latency Test'
        'PacketLoss' = 'Packet Loss Test (10 Packets)'
        'Dns'        = 'DNS Resolution Test'
        'Traceroute' = "Traceroute to $CustomTarget"
    }
    $resolvedTitle = if ($titleMap.ContainsKey($TestType)) { $titleMap[$TestType] } else { 'Network Diagnostics' }

    $script:diagCtx = @{
        Win          = $dWin
        TestType     = $TestType
        CustomTarget = $CustomTarget
        Title        = $dWin.FindName('DiagTitle')
        Subtitle     = $dWin.FindName('DiagSubtitle')
        OverallBadge = $dWin.FindName('DiagOverallBadge')
        OverallText  = $dWin.FindName('DiagOverallText')
        Progress     = $dWin.FindName('DiagProgress')
        ResultsPanel = $dWin.FindName('DiagResultsPanel')
        BtnRerun     = $dWin.FindName('BtnDiagRerun')
        BtnCancel    = $dWin.FindName('BtnDiagCancel')
        BtnCopy      = $dWin.FindName('BtnDiagCopy')
        BtnClose     = $dWin.FindName('BtnDiagClose')
    }
    $script:diagCtx.Title.Text = $resolvedTitle

    # Snapshot current interface info on main thread
    $activeIfaces = Get-TargetInterfaces
    $adapterName  = if ($activeIfaces.Count -gt 0) { "$($activeIfaces[0].Name) ($($activeIfaces[0].Description))" } else { '' }
    $hasAdapter   = ($activeIfaces.Count -gt 0)
    $gwIp = ''
    if ($hasAdapter) {
        try {
            $g = $activeIfaces[0].GetIPProperties().GatewayAddresses | Where-Object { $_.Address.ToString() -ne '0.0.0.0' -and $_.Address.ToString() -ne '::' }
            if ($g) { $gwIp = $g[0].Address.ToString() }
        } catch { }
    }
    $extTarget = if ($script:Config.HealthInternetTarget -and $script:Config.HealthInternetTarget -ne 'Auto') { [string]$script:Config.HealthInternetTarget } else { '1.1.1.1' }
    $dnsHost   = if ($script:Config.HealthDnsHost) { [string]$script:Config.HealthDnsHost } else { 'dns.msftncsi.com' }

    $script:lastDiagResults = @()

    $script:diagAddCard = {
        param($item)
        $ctx = $script:diagCtx
        if (-not $ctx -or -not $ctx.ResultsPanel) { return }
        $cBg = $brushConverter.ConvertFromString('#252525')
        $cBd = $brushConverter.ConvertFromString('#20FFFFFF')
        $statusColor = switch ($item.Status) {
            'Healthy'  { '#38E1B0' }
            'Warning'  { '#FFA447' }
            'Failure'  { '#FF4D4D' }
            default    { '#808080' }
        }
        $sBrush = $brushConverter.ConvertFromString($statusColor)

        $card = New-Object System.Windows.Controls.Border
        $card.Background = $cBg; $card.BorderBrush = $cBd; $card.BorderThickness = New-Object System.Windows.Thickness(1)
        $card.CornerRadius = New-Object System.Windows.CornerRadius(6)
        $card.Padding = New-Object System.Windows.Thickness(11, 8, 11, 8)
        $card.Margin  = New-Object System.Windows.Thickness(2, 3, 2, 3)

        $sp = New-Object System.Windows.Controls.StackPanel
        $g = New-Object System.Windows.Controls.Grid
        $g.ColumnDefinitions.Add((New-Object System.Windows.Controls.ColumnDefinition))
        $c2 = New-Object System.Windows.Controls.ColumnDefinition; $c2.Width = [System.Windows.GridLength]::Auto
        $g.ColumnDefinitions.Add($c2)

        $left = New-Object System.Windows.Controls.StackPanel; $left.Orientation = [System.Windows.Controls.Orientation]::Horizontal
        $dot = New-Object System.Windows.Shapes.Ellipse; $dot.Width = 7; $dot.Height = 7; $dot.Fill = $sBrush; $dot.Margin = New-Object System.Windows.Thickness(0,1,7,0); $dot.VerticalAlignment = [System.Windows.VerticalAlignment]::Center
        $tName = New-Object System.Windows.Controls.TextBlock; $tName.Text = $item.Name; $tName.FontSize = 12; $tName.FontWeight = [System.Windows.FontWeights]::SemiBold; $tName.Foreground = $brushConverter.ConvertFromString('#FFFFFF')
        $left.Children.Add($dot) | Out-Null; $left.Children.Add($tName) | Out-Null
        [System.Windows.Controls.Grid]::SetColumn($left, 0)
        $g.Children.Add($left) | Out-Null

        $rightTxt = if ($item.ResponseTime) { "$($item.Status)  ·  $($item.ResponseTime)" } else { $item.Status }
        $tStat = New-Object System.Windows.Controls.TextBlock; $tStat.Text = $rightTxt; $tStat.FontSize = 11; $tStat.FontWeight = [System.Windows.FontWeights]::SemiBold; $tStat.Foreground = $sBrush
        [System.Windows.Controls.Grid]::SetColumn($tStat, 1)
        $g.Children.Add($tStat) | Out-Null
        $sp.Children.Add($g) | Out-Null

        if ($item.Info) {
            $tInfo = New-Object System.Windows.Controls.TextBlock
            $tInfo.Text = $item.Info; $tInfo.FontSize = 10.5; $tInfo.Foreground = $brushConverter.ConvertFromString('#B2C4D4')
            $tInfo.TextWrapping = [System.Windows.TextWrapping]::Wrap; $tInfo.Margin = New-Object System.Windows.Thickness(14, 4, 0, 0)
            $sp.Children.Add($tInfo) | Out-Null
        }
        $card.Child = $sp
        $ctx.ResultsPanel.Children.Add($card) | Out-Null
    }

    $script:diagCancelFlag = $false
    $script:diagCtx.BtnCancel.IsEnabled = $true
    $script:diagCtx.BtnRerun.IsEnabled  = $false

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
                        if ($rep.Status -eq [System.Net.NetworkInformation.IPStatus]::Success) {
                            $rtts.Add([int]$rep.RoundtripTime)
                        } else {
                            $lost++; $lastErr = $rep.Status.ToString()
                        }
                    } catch {
                        $lost++; $lastErr = 'Error'
                    }
                    if ($i -lt ($count - 1)) { Start-Sleep -Milliseconds 120 }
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
            # Step 1: Active Adapter
            if ($hasAdapter) {
                $results.Add([PSCustomObject]@{ Name = '1. Active Network Adapter'; Status = 'Healthy'; ResponseTime = 'Connected'; Info = $adapterName })
            } else {
                $results.Add([PSCustomObject]@{ Name = '1. Active Network Adapter'; Status = 'Failure'; ResponseTime = 'Disconnected'; Info = 'No active physical network adapter detected.' })
            }
        }

        if ($testType -eq 'Full' -or $testType -eq 'Gateway' -or $testType -eq 'Internet') {
            $label = if ($testType -eq 'Full') { '2. Default Gateway Ping' } else { 'Gateway Ping Test' }
            if (-not $hasAdapter -or [string]::IsNullOrWhiteSpace($gwIp)) {
                $results.Add([PSCustomObject]@{ Name = $label; Status = 'Failure'; ResponseTime = '--'; Info = 'No default gateway configured (check Wi-Fi/Ethernet or DHCP).' })
            } else {
                $cnt = if ($testType -eq 'Gateway') { 4 } else { 2 }
                $r = Run-PingBurst $gwIp $cnt 1000
                if ($r.Recv -gt 0) {
                    $st = if ($r.Avg -gt 50 -or $r.Lost -gt 0) { 'Warning' } else { 'Healthy' }
                    $results.Add([PSCustomObject]@{ Name = $label; Status = $st; ResponseTime = "$($r.Avg) ms"; Info = "Target: $gwIp | Min/Avg/Max: $($r.Min)/$($r.Avg)/$($r.Max) ms | Loss: $($r.LossPct)%" })
                } else {
                    $results.Add([PSCustomObject]@{ Name = $label; Status = 'Failure'; ResponseTime = 'Timeout'; Info = "Gateway $gwIp did not respond ($($r.LastErr)). Router/Wi-Fi may be unreachable or blocking ICMP." })
                }
            }
        }

        if ($testType -eq 'Full' -or $testType -eq 'Internet') {
            $label = if ($testType -eq 'Full') { '3. External Internet Connectivity' } else { 'Internet Connectivity Test' }
            $r = Run-PingBurst $extTarget 2 1400
            $used = $extTarget
            if ($r.Recv -eq 0 -and $extTarget -eq '1.1.1.1') {
                $r2 = Run-PingBurst '8.8.8.8' 2 1400
                if ($r2.Recv -gt 0) { $r = $r2; $used = '8.8.8.8' }
            }
            if ($r.Recv -gt 0) {
                $st = if ($r.Avg -gt 150) { 'Warning' } else { 'Healthy' }
                $results.Add([PSCustomObject]@{ Name = $label; Status = $st; ResponseTime = "$($r.Avg) ms"; Info = "Reached external host $used directly (bypassing DNS)." })
            } else {
                $results.Add([PSCustomObject]@{ Name = $label; Status = 'Failure'; ResponseTime = 'Failed'; Info = "Could not reach external target $used ($($r.LastErr)). ISP / Modem WAN may be down." })
            }
        }

        if ($testType -eq 'Full' -or $testType -eq 'Dns' -or $testType -eq 'Internet') {
            $label = if ($testType -eq 'Full') { '4. DNS Resolution' } else { 'DNS Resolution Test' }
            $d = Run-DnsCheck $dnsHost
            if ($d.Ok) {
                $st = if ($d.Ms -gt 200) { 'Warning' } else { 'Healthy' }
                $results.Add([PSCustomObject]@{ Name = $label; Status = $st; ResponseTime = "$($d.Ms) ms"; Info = "Resolved $dnsHost -> $($d.Ips) (live bypass-cache query)." })
            } else {
                $results.Add([PSCustomObject]@{ Name = $label; Status = 'Failure'; ResponseTime = "$($d.Ms) ms"; Info = "Failed to resolve $dnsHost (Win32 DNS error $($d.Code)). Try flushing DNS or switching DNS servers." })
            }
        }

        if ($testType -eq 'Full' -or $testType -eq 'Latency') {
            $label = if ($testType -eq 'Full') { '5. Latency & Jitter Measurement' } else { 'Internet Latency Test (4 Packets)' }
            $r = Run-PingBurst $extTarget 4 1400
            if ($r.Recv -gt 0) {
                $st = if ($r.Avg -ge 150 -or $r.Jitter -ge 35) { 'Warning' } else { 'Healthy' }
                $results.Add([PSCustomObject]@{ Name = $label; Status = $st; ResponseTime = "$($r.Avg) ms"; Info = "Target: $extTarget | Min: $($r.Min) ms · Avg: $($r.Avg) ms · Max: $($r.Max) ms · Jitter: $($r.Jitter) ms" })
            } else {
                $results.Add([PSCustomObject]@{ Name = $label; Status = 'Failure'; ResponseTime = 'Timeout'; Info = "No replies received from $extTarget ($($r.LastErr))." })
            }
        }

        if ($testType -eq 'Full' -or $testType -eq 'PacketLoss') {
            $label = if ($testType -eq 'Full') { '6. Packet Loss Measurement' } else { 'Packet Loss Test (10 Packets)' }
            $cnt = if ($testType -eq 'PacketLoss') { 10 } else { 8 }
            $r = Run-PingBurst $extTarget $cnt 1200
            $st = if ($r.LossPct -eq 0) { 'Healthy' } elseif ($r.LossPct -lt 10) { 'Warning' } else { 'Failure' }
            $results.Add([PSCustomObject]@{ Name = $label; Status = $st; ResponseTime = "$($r.LossPct)% loss"; Info = "Target: $extTarget | Sent: $($r.Sent) · Received: $($r.Recv) · Lost: $($r.Lost)" })
        }

        if ($testType -eq 'Traceroute') {
            $p = [System.Net.NetworkInformation.Ping]::new()
            $buf = [System.Text.Encoding]::ASCII.GetBytes('NetSpeedTrace1234567890123456789')
            try {
                $maxHops = 18
                for ($ttl = 1; $ttl -le $maxHops; $ttl++) {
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
                            Info         = "Router / Node: $addr"
                        })
                        if ($isFinal) { break }
                    } else {
                        $results.Add([PSCustomObject]@{
                            Name         = "Hop $ttl"
                            Status       = 'Disabled'
                            ResponseTime = '* ms'
                            Info         = 'Request timed out (hop did not return ICMP TTL exceeded).'
                        })
                    }
                }
            } finally { $p.Dispose() }
        }

        return @($results)
    }).AddArgument($TestType).AddArgument($hasAdapter).AddArgument($adapterName).AddArgument($gwIp).AddArgument($extTarget).AddArgument($dnsHost).AddArgument($CustomTarget)

    $script:diagPs    = $ps
    $script:diagAsync = $ps.BeginInvoke()

    $poll = New-Object System.Windows.Threading.DispatcherTimer
    $poll.Interval = [TimeSpan]::FromMilliseconds(150)
    $poll.Add_Tick({
        $ctx = $script:diagCtx
        if ($script:diagAsync -and $script:diagAsync.IsCompleted) {
            if ($script:diagPollTimer) { $script:diagPollTimer.Stop(); $script:diagPollTimer = $null }
            if ($ctx) {
                $ctx.Progress.IsIndeterminate = $false
                $ctx.Progress.Value = 100
                $ctx.BtnCancel.IsEnabled = $false
                $ctx.BtnRerun.IsEnabled  = $true
            }

            try {
                $res = @($script:diagPs.EndInvoke($script:diagAsync))
                $script:lastDiagResults = $res
                if ($ctx) {
                    $ctx.ResultsPanel.Children.Clear()
                    $failCnt = 0; $warnCnt = 0
                    foreach ($item in $res) {
                        if ($null -eq $item) { continue }
                        if ($item.Status -eq 'Failure') { $failCnt++ }
                        elseif ($item.Status -eq 'Warning') { $warnCnt++ }
                        & $script:diagAddCard $item
                    }

                    $ctx.Subtitle.Text = "Completed at $([DateTime]::Now.ToString('HH:mm:ss'))  ·  $($res.Count) check(s)"
                    if ($failCnt -gt 0) {
                        $ctx.OverallText.Text        = "$failCnt Issue(s) Found"
                        $ctx.OverallBadge.Background  = $brushConverter.ConvertFromString('#26FF4D4D')
                        $ctx.OverallBadge.BorderBrush = $brushConverter.ConvertFromString('#80FF4D4D')
                        $ctx.OverallText.Foreground   = $brushConverter.ConvertFromString('#FF6B7A')
                        Add-NetworkEvent 'Error' 'Diagnostics' "$($ctx.Title.Text): $failCnt failure(s) detected."
                    } elseif ($warnCnt -gt 0) {
                        $ctx.OverallText.Text        = "$warnCnt Warning(s)"
                        $ctx.OverallBadge.Background  = $brushConverter.ConvertFromString('#26FFA447')
                        $ctx.OverallBadge.BorderBrush = $brushConverter.ConvertFromString('#80FFA447')
                        $ctx.OverallText.Foreground   = $brushConverter.ConvertFromString('#FFA447')
                        Add-NetworkEvent 'Warning' 'Diagnostics' "$($ctx.Title.Text): $warnCnt warning(s)."
                    } else {
                        $ctx.OverallText.Text        = 'All Passed'
                        $ctx.OverallBadge.Background  = $brushConverter.ConvertFromString('#2638E1B0')
                        $ctx.OverallBadge.BorderBrush = $brushConverter.ConvertFromString('#8038E1B0')
                        $ctx.OverallText.Foreground   = $brushConverter.ConvertFromString('#38E1B0')
                        Add-NetworkEvent 'Info' 'Diagnostics' "$($ctx.Title.Text): All checks healthy."
                    }
                }
            } catch {
                if ($ctx) { $ctx.OverallText.Text = 'Cancelled' }
            } finally {
                if ($script:diagPs) { $script:diagPs.Dispose(); $script:diagPs = $null; $script:diagAsync = $null }
            }
        }
    })
    $script:diagPollTimer = $poll
    $poll.Start()

    $script:diagCtx.BtnCancel.Add_Click({
        Stop-RunningDiagnostics
        $ctx = $script:diagCtx
        if ($ctx) {
            $ctx.Progress.IsIndeterminate = $false
            $ctx.OverallText.Text = 'Cancelled'
            $ctx.Subtitle.Text    = 'Diagnostic cancelled by user.'
            $ctx.BtnCancel.IsEnabled = $false
            $ctx.BtnRerun.IsEnabled  = $true
        }
    })
    $script:diagCtx.BtnRerun.Add_Click({
        $ctx = $script:diagCtx
        if ($ctx) { Show-NetworkDiagnosticsWindow -TestType $ctx.TestType -CustomTarget $ctx.CustomTarget }
    })
    $script:diagCtx.BtnCopy.Add_Click({
        try {
            $ctx = $script:diagCtx
            $tTitle = if ($ctx) { $ctx.Title.Text } else { 'Network Diagnostics' }
            $lines = @("NetSpeedTaskbar - $tTitle ($([DateTime]::Now.ToString('yyyy-MM-dd HH:mm:ss')))", "------------------------------------------------------------")
            foreach ($r in $script:lastDiagResults) {
                $lines += ("[{0}] {1} ({2}) - {3}" -f $r.Status, $r.Name, $r.ResponseTime, $r.Info)
            }
            [System.Windows.Clipboard]::SetText(($lines -join "`r`n"))
            if ($ctx) { $ctx.Subtitle.Text = 'Diagnostic report copied to clipboard.' }
        } catch { }
    })
    $script:diagCtx.BtnClose.Add_Click({
        if ($script:diagCtx -and $script:diagCtx.Win) { $script:diagCtx.Win.Close() }
    })
    $dWin.Add_Closed({
        Stop-RunningDiagnostics
        $script:diagWindow = $null
        $script:diagCtx    = $null
    })

    $dWin.Show()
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
function Show-AppUsageHistoryWindow([string]$initialTab = 'Monthly') {
    if ($script:appHistoryWindow -and $script:appHistoryWindow.IsLoaded) {
        try {
            $script:appHistoryWindow.Activate() | Out-Null
            if ($script:appHistoryRefreshAction) { & $script:appHistoryRefreshAction }
            return
        } catch {
            $script:appHistoryWindow = $null
        }
    }

    $histXaml = @"
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="NetSpeedTaskbar - Per-App Data Usage History"
        Width="660" Height="560"
        MinWidth="540" MinHeight="420"
        WindowStartupLocation="CenterScreen"
        Background="#181818"
        Foreground="#F2F2F2"
        FontFamily="Segoe UI Variable Text, Segoe UI"
        SnapsToDevicePixels="True">
    <Window.Resources>
        <Style x:Key="PillBtn" TargetType="Button">
            <Setter Property="Background" Value="#252525"/>
            <Setter Property="Foreground" Value="#C8D6E5"/>
            <Setter Property="BorderBrush" Value="#2EFFFFFF"/>
            <Setter Property="BorderThickness" Value="1"/>
            <Setter Property="Padding" Value="12,6"/>
            <Setter Property="FontSize" Value="12"/>
            <Setter Property="Cursor" Value="Hand"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="Button">
                        <Border Name="Bd" Background="{TemplateBinding Background}"
                                BorderBrush="{TemplateBinding BorderBrush}"
                                BorderThickness="{TemplateBinding BorderThickness}"
                                CornerRadius="6" Padding="{TemplateBinding Padding}">
                            <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
                        </Border>
                        <ControlTemplate.Triggers>
                            <Trigger Property="IsMouseOver" Value="True">
                                <Setter TargetName="Bd" Property="Background" Value="#323232"/>
                            </Trigger>
                        </ControlTemplate.Triggers>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>
        <Style x:Key="SmallBtn" TargetType="Button" BasedOn="{StaticResource PillBtn}">
            <Setter Property="Padding" Value="9,4"/>
            <Setter Property="FontSize" Value="11"/>
        </Style>
    </Window.Resources>

    <Grid Margin="18,16">
        <Grid.RowDefinitions>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="*"/>
            <RowDefinition Height="Auto"/>
        </Grid.RowDefinitions>

        <!-- Header & Period Switcher -->
        <Grid Grid.Row="0" Margin="0,0,0,12">
            <Grid.ColumnDefinitions>
                <ColumnDefinition Width="*"/>
                <ColumnDefinition Width="Auto"/>
            </Grid.ColumnDefinitions>
            <StackPanel Grid.Column="0">
                <TextBlock Text="Per-App Data Usage History" FontSize="18" FontWeight="SemiBold" Foreground="#FFFFFF"/>
                <TextBlock Name="HistSubtitle" Text="This Month" FontSize="11" Foreground="#8FA3B8" Margin="0,2,0,0"/>
            </StackPanel>
            <StackPanel Grid.Column="1" Orientation="Horizontal" VerticalAlignment="Center">
                <Button Name="BtnTabToday" Content="Today" Style="{StaticResource PillBtn}" Margin="0,0,6,0"/>
                <Button Name="BtnTabMonth" Content="This Month" Style="{StaticResource PillBtn}" Margin="0,0,6,0"/>
                <Button Name="BtnTabDays"  Content="Daily Breakdown" Style="{StaticResource PillBtn}"/>
            </StackPanel>
        </Grid>

        <!-- Summary KPI Cards -->
        <Grid Grid.Row="1" Margin="0,0,0,12">
            <Grid.ColumnDefinitions>
                <ColumnDefinition Width="*"/>
                <ColumnDefinition Width="*"/>
                <ColumnDefinition Width="*"/>
                <ColumnDefinition Width="1.25*"/>
            </Grid.ColumnDefinitions>

            <Border Grid.Column="0" Background="#222222" BorderBrush="#22FFFFFF" BorderThickness="1" CornerRadius="8" Padding="11,9" Margin="0,0,8,0">
                <StackPanel>
                    <TextBlock Text="TOTAL USAGE" FontSize="9.5" Foreground="#8FA3B8" FontWeight="SemiBold"/>
                    <TextBlock Name="KpiTotal" Text="0 B" FontSize="17" FontWeight="SemiBold" Foreground="#FFFFFF" Typography.NumeralAlignment="Tabular" Margin="0,2,0,0"/>
                    <TextBlock Name="KpiCapNote" Text="" FontSize="9.5" Foreground="#8FA3B8" TextTrimming="CharacterEllipsis"/>
                </StackPanel>
            </Border>

            <Border Grid.Column="1" Background="#222222" BorderBrush="#22FFFFFF" BorderThickness="1" CornerRadius="8" Padding="11,9" Margin="0,0,8,0">
                <StackPanel>
                    <TextBlock Text="DOWNLOAD" FontSize="9.5" Foreground="#8FA3B8" FontWeight="SemiBold"/>
                    <TextBlock Name="KpiDown" Text="0 B" FontSize="17" FontWeight="SemiBold" Foreground="#38E1B0" Typography.NumeralAlignment="Tabular" Margin="0,2,0,0"/>
                    <TextBlock Name="KpiDownPct" Text="0%" FontSize="9.5" Foreground="#8FA3B8"/>
                </StackPanel>
            </Border>

            <Border Grid.Column="2" Background="#222222" BorderBrush="#22FFFFFF" BorderThickness="1" CornerRadius="8" Padding="11,9" Margin="0,0,8,0">
                <StackPanel>
                    <TextBlock Text="UPLOAD" FontSize="9.5" Foreground="#8FA3B8" FontWeight="SemiBold"/>
                    <TextBlock Name="KpiUp" Text="0 B" FontSize="17" FontWeight="SemiBold" Foreground="#FFA447" Typography.NumeralAlignment="Tabular" Margin="0,2,0,0"/>
                    <TextBlock Name="KpiUpPct" Text="0%" FontSize="9.5" Foreground="#8FA3B8"/>
                </StackPanel>
            </Border>

            <Border Grid.Column="3" Background="#222222" BorderBrush="#22FFFFFF" BorderThickness="1" CornerRadius="8" Padding="11,9">
                <StackPanel>
                    <TextBlock Text="TOP CONSUMER" FontSize="9.5" Foreground="#8FA3B8" FontWeight="SemiBold"/>
                    <TextBlock Name="KpiTopApp" Text="--" FontSize="14" FontWeight="SemiBold" Foreground="#60CDFF" TextTrimming="CharacterEllipsis" Margin="0,3,0,0"/>
                    <TextBlock Name="KpiTopVal" Text="No data yet" FontSize="9.5" Foreground="#8FA3B8" Typography.NumeralAlignment="Tabular"/>
                </StackPanel>
            </Border>
        </Grid>

        <!-- Search & Sort Controls -->
        <Grid Grid.Row="2" Margin="0,0,0,10">
            <Grid.ColumnDefinitions>
                <ColumnDefinition Width="*"/>
                <ColumnDefinition Width="Auto"/>
            </Grid.ColumnDefinitions>
            <StackPanel Grid.Column="0" Orientation="Horizontal" VerticalAlignment="Center">
                <Button Name="BtnBackToDays" Content="Back to Days" Style="{StaticResource SmallBtn}" Margin="0,0,8,0" Visibility="Collapsed"/>
                <Border Background="#222222" BorderBrush="#2EFFFFFF" BorderThickness="1" CornerRadius="6" Padding="8,4" Width="220">
                    <Grid>
                        <TextBlock Name="SearchPlaceholder" Text="Filter applications..." Foreground="#6C7F94" FontSize="11.5" IsHitTestVisible="False" VerticalAlignment="Center"/>
                        <TextBox Name="TxtSearch" Background="Transparent" BorderThickness="0" Foreground="#FFFFFF" CaretBrush="#FFFFFF" FontSize="11.5" VerticalAlignment="Center"/>
                    </Grid>
                </Border>
            </StackPanel>
            <StackPanel Name="SortPanel" Grid.Column="1" Orientation="Horizontal" VerticalAlignment="Center">
                <TextBlock Text="Sort:" FontSize="11" Foreground="#8FA3B8" VerticalAlignment="Center" Margin="0,0,6,0"/>
                <Button Name="BtnSortTotal" Content="Total"    Style="{StaticResource SmallBtn}" Margin="0,0,4,0"/>
                <Button Name="BtnSortDown"  Content="Download" Style="{StaticResource SmallBtn}" Margin="0,0,4,0"/>
                <Button Name="BtnSortUp"    Content="Upload"   Style="{StaticResource SmallBtn}"/>
            </StackPanel>
        </Grid>

        <!-- Legend -->
        <StackPanel Grid.Row="3" Orientation="Horizontal" Margin="2,0,0,6">
            <Ellipse Width="7" Height="7" Fill="#38E1B0" Margin="0,0,5,0" VerticalAlignment="Center"/>
            <TextBlock Text="Download" FontSize="10" Foreground="#8FA3B8" Margin="0,0,14,0"/>
            <Ellipse Width="7" Height="7" Fill="#FFA447" Margin="0,0,5,0" VerticalAlignment="Center"/>
            <TextBlock Text="Upload" FontSize="10" Foreground="#8FA3B8" Margin="0,0,14,0"/>
            <TextBlock Name="LblRowCount" Text="" FontSize="10" Foreground="#6C7F94"/>
        </StackPanel>

        <!-- Scrollable App / Daily List -->
        <Border Grid.Row="4" Background="#1E1E1E" BorderBrush="#20FFFFFF" BorderThickness="1" CornerRadius="8" Padding="6">
            <ScrollViewer VerticalScrollBarVisibility="Auto">
                <StackPanel Name="UsageListPanel"/>
            </ScrollViewer>
        </Border>

        <!-- Footer Actions -->
        <Grid Grid.Row="5" Margin="0,12,0,0">
            <Grid.ColumnDefinitions>
                <ColumnDefinition Width="*"/>
                <ColumnDefinition Width="Auto"/>
            </Grid.ColumnDefinitions>
            <StackPanel Grid.Column="0" Orientation="Horizontal">
                <Button Name="BtnExportCsv" Content="Export CSV..." Style="{StaticResource SmallBtn}" Margin="0,0,8,0"/>
                <Button Name="BtnResetPeriod" Content="Reset Period" Style="{StaticResource SmallBtn}" Margin="0,0,8,0"/>
                <Button Name="BtnRefreshHist" Content="Refresh" Style="{StaticResource SmallBtn}"/>
            </StackPanel>
            <Button Name="BtnCloseHist" Grid.Column="1" Content="Close" Style="{StaticResource PillBtn}" Padding="18,5"/>
        </Grid>
    </Grid>
</Window>
"@

    $hReader = [System.Xml.XmlReader]::Create([System.IO.StringReader]::new($histXaml))
    $hWin = [System.Windows.Markup.XamlReader]::Load($hReader)
    $script:appHistoryWindow = $hWin

    $script:histCtx = @{
        Win               = $hWin
        Tab               = if ($initialTab -in 'Daily','Monthly','Days') { $initialTab } else { 'Monthly' }
        SortBy            = 'Total'
        SelectedDay       = $null
        HistSubtitle      = $hWin.FindName('HistSubtitle')
        BtnTabToday       = $hWin.FindName('BtnTabToday')
        BtnTabMonth       = $hWin.FindName('BtnTabMonth')
        BtnTabDays        = $hWin.FindName('BtnTabDays')
        KpiTotal          = $hWin.FindName('KpiTotal')
        KpiCapNote        = $hWin.FindName('KpiCapNote')
        KpiDown           = $hWin.FindName('KpiDown')
        KpiDownPct        = $hWin.FindName('KpiDownPct')
        KpiUp             = $hWin.FindName('KpiUp')
        KpiUpPct          = $hWin.FindName('KpiUpPct')
        KpiTopApp         = $hWin.FindName('KpiTopApp')
        KpiTopVal         = $hWin.FindName('KpiTopVal')
        BtnBackToDays     = $hWin.FindName('BtnBackToDays')
        TxtSearch         = $hWin.FindName('TxtSearch')
        SearchPlaceholder = $hWin.FindName('SearchPlaceholder')
        SortPanel         = $hWin.FindName('SortPanel')
        BtnSortTotal      = $hWin.FindName('BtnSortTotal')
        BtnSortDown       = $hWin.FindName('BtnSortDown')
        BtnSortUp         = $hWin.FindName('BtnSortUp')
        LblRowCount       = $hWin.FindName('LblRowCount')
        UsageListPanel    = $hWin.FindName('UsageListPanel')
        BtnExportCsv      = $hWin.FindName('BtnExportCsv')
        BtnResetPeriod    = $hWin.FindName('BtnResetPeriod')
        BtnRefreshHist    = $hWin.FindName('BtnRefreshHist')
        BtnCloseHist      = $hWin.FindName('BtnCloseHist')
    }

    $script:appHistoryRefreshAction = {
        $ctx = $script:histCtx
        if (-not $ctx -or -not $ctx.Win -or -not $ctx.Win.IsLoaded) { return }
        Ensure-AppUsageRollover

        $state             = $ctx
        $histSubtitle      = $ctx.HistSubtitle
        $btnTabToday       = $ctx.BtnTabToday
        $btnTabMonth       = $ctx.BtnTabMonth
        $btnTabDays        = $ctx.BtnTabDays
        $kpiTotal          = $ctx.KpiTotal
        $kpiCapNote        = $ctx.KpiCapNote
        $kpiDown           = $ctx.KpiDown
        $kpiDownPct        = $ctx.KpiDownPct
        $kpiUp             = $ctx.KpiUp
        $kpiUpPct          = $ctx.KpiUpPct
        $kpiTopApp         = $ctx.KpiTopApp
        $kpiTopVal         = $ctx.KpiTopVal
        $btnBackToDays     = $ctx.BtnBackToDays
        $txtSearch         = $ctx.TxtSearch
        $searchPlaceholder = $ctx.SearchPlaceholder
        $sortPanel         = $ctx.SortPanel
        $btnSortTotal      = $ctx.BtnSortTotal
        $btnSortDown       = $ctx.BtnSortDown
        $btnSortUp         = $ctx.BtnSortUp
        $lblRowCount       = $ctx.LblRowCount
        $usageListPanel    = $ctx.UsageListPanel
        $btnResetPeriod    = $ctx.BtnResetPeriod

        $bActiveBg   = $brushConverter.ConvertFromString('#2B4C7E')
        $bActiveBd   = $brushConverter.ConvertFromString('#60CDFF')
        $bIdleBg     = $brushConverter.ConvertFromString('#252525')
        $bIdleBd     = $brushConverter.ConvertFromString('#2EFFFFFF')
        $bCardBg     = $brushConverter.ConvertFromString('#242424')
        $bCardBd     = $brushConverter.ConvertFromString('#1CFFFFFF')
        $bTrackBg    = $brushConverter.ConvertFromString('#26FFFFFF')
        $bDownBrush  = $brushConverter.ConvertFromString('#38E1B0')
        $bUpBrush    = $brushConverter.ConvertFromString('#FFA447')
        $bWhite      = $brushConverter.ConvertFromString('#FFFFFF')
        $bMuted      = $brushConverter.ConvertFromString('#8FA3B8')
        $bSubtle     = $brushConverter.ConvertFromString('#6C7F94')
        $bAccent     = $brushConverter.ConvertFromString('#60CDFF')
        $arrowDown   = [char]0x2193
        $arrowUp     = [char]0x2191

        # Style active tab buttons
        foreach ($pair in @(
            @{ Btn = $btnTabToday; Key = 'Daily' },
            @{ Btn = $btnTabMonth; Key = 'Monthly' },
            @{ Btn = $btnTabDays;  Key = 'Days' }
        )) {
            $isAct = ($state.Tab -eq $pair.Key)
            $pair.Btn.Background  = if ($isAct) { $bActiveBg } else { $bIdleBg }
            $pair.Btn.BorderBrush = if ($isAct) { $bActiveBd } else { $bIdleBd }
            $pair.Btn.Foreground  = if ($isAct) { $bWhite } else { $bMuted }
        }

        foreach ($sp in @(
            @{ Btn = $btnSortTotal; Key = 'Total' },
            @{ Btn = $btnSortDown;  Key = 'Download' },
            @{ Btn = $btnSortUp;    Key = 'Upload' }
        )) {
            $isAct = ($state.SortBy -eq $sp.Key)
            $sp.Btn.Background  = if ($isAct) { $bActiveBg } else { $bIdleBg }
            $sp.Btn.BorderBrush = if ($isAct) { $bActiveBd } else { $bIdleBd }
            $sp.Btn.Foreground  = if ($isAct) { $bWhite } else { $bMuted }
        }

        $filterText = if ($txtSearch.Text) { $txtSearch.Text.Trim().ToLower() } else { '' }
        $searchPlaceholder.Visibility = if ([string]::IsNullOrEmpty($txtSearch.Text)) { [System.Windows.Visibility]::Visible } else { [System.Windows.Visibility]::Collapsed }

        $usageListPanel.Children.Clear()

        # Daily Breakdown overview mode (all days list)
        if ($state.Tab -eq 'Days' -and -not $state.SelectedDay) {
            $btnBackToDays.Visibility = [System.Windows.Visibility]::Collapsed
            $sortPanel.Visibility     = [System.Windows.Visibility]::Collapsed
            $btnResetPeriod.Visibility = [System.Windows.Visibility]::Collapsed
            $histSubtitle.Text        = "Daily Breakdown (Click any day to inspect its per-app usage)"

            $dayEntries = @()
            # Include Today first
            $todayRx = 0L; $todayTx = 0L
            foreach ($kv in $script:AppUsage.Daily.GetEnumerator()) {
                $todayRx += [long]$kv.Value.Rx; $todayTx += [long]$kv.Value.Tx
            }
            $todayTop = (Get-AppUsageSortedList $script:AppUsage.Daily 'Total') | Select-Object -First 1
            $dayEntries += [PSCustomObject]@{
                DateKey = $script:AppUsage.DailyDate
                Label   = "$($script:AppUsage.DailyDate) (Today)"
                Rx      = $todayRx
                Tx      = $todayTx
                Total   = $todayRx + $todayTx
                TopApp  = if ($todayTop) { "$($todayTop.Name) ($(Format-DataSize $todayTop.Total))" } else { 'No data yet' }
                IsToday = $true
            }
            foreach ($dk in ($script:AppUsage.DailyArchive.Keys | Sort-Object -Descending)) {
                if ($dk -eq $script:AppUsage.DailyDate) { continue }
                $dObj = $script:AppUsage.DailyArchive[$dk]
                $dTop = (Get-AppUsageSortedList $dObj.Apps 'Total') | Select-Object -First 1
                $dayEntries += [PSCustomObject]@{
                    DateKey = $dk
                    Label   = $dk
                    Rx      = [long]$dObj.TotalRx
                    Tx      = [long]$dObj.TotalTx
                    Total   = [long]$dObj.TotalRx + [long]$dObj.TotalTx
                    TopApp  = if ($dTop) { "$($dTop.Name) ($(Format-DataSize $dTop.Total))" } else { '--' }
                    IsToday = $false
                }
            }

            if ($filterText) {
                $dayEntries = @($dayEntries | Where-Object { $_.Label.ToLower().Contains($filterText) -or $_.TopApp.ToLower().Contains($filterText) })
            }

            $sumRx = 0L; $sumTx = 0L; $maxDay = 1L
            foreach ($de in $dayEntries) {
                $sumRx += $de.Rx; $sumTx += $de.Tx
                if ($de.Total -gt $maxDay) { $maxDay = $de.Total }
            }
            $sumTot = $sumRx + $sumTx
            $kpiTotal.Text   = Format-DataSize $sumTot
            $kpiCapNote.Text = "$($dayEntries.Count) recorded day(s)"
            $kpiDown.Text    = Format-DataSize $sumRx
            $kpiUp.Text      = Format-DataSize $sumTx
            $kpiDownPct.Text = if ($sumTot -gt 0) { '{0:0.0}% of total' -f (($sumRx / [double]$sumTot) * 100) } else { '0%' }
            $kpiUpPct.Text   = if ($sumTot -gt 0) { '{0:0.0}% of total' -f (($sumTx / [double]$sumTot) * 100) } else { '0%' }
            $peakDay = $dayEntries | Sort-Object Total -Descending | Select-Object -First 1
            $kpiTopApp.Text  = if ($peakDay -and $peakDay.Total -gt 0) { $peakDay.DateKey } else { '--' }
            $kpiTopVal.Text  = if ($peakDay -and $peakDay.Total -gt 0) { "Peak day: $(Format-DataSize $peakDay.Total)" } else { 'No daily archive yet' }
            $lblRowCount.Text = "$($dayEntries.Count) day(s)"

            foreach ($de in $dayEntries) {
                $card = New-Object System.Windows.Controls.Border
                $card.Background      = $bCardBg
                $card.BorderBrush     = $bCardBd
                $card.BorderThickness = New-Object System.Windows.Thickness(1)
                $card.CornerRadius    = New-Object System.Windows.CornerRadius(6)
                $card.Padding         = New-Object System.Windows.Thickness(12, 8, 12, 8)
                $card.Margin          = New-Object System.Windows.Thickness(2, 3, 2, 3)
                $card.Cursor          = [System.Windows.Input.Cursors]::Hand
                $card.Tag             = $de.DateKey

                $card.Add_MouseLeftButtonUp({
                    param($s, $e)
                    if ($script:histCtx) {
                        $script:histCtx.SelectedDay = [string]$s.Tag
                        if ($script:appHistoryRefreshAction) { & $script:appHistoryRefreshAction }
                    }
                })

                $sp = New-Object System.Windows.Controls.StackPanel
                $topGrid = New-Object System.Windows.Controls.Grid
                $topGrid.ColumnDefinitions.Add((New-Object System.Windows.Controls.ColumnDefinition))
                $cRight = New-Object System.Windows.Controls.ColumnDefinition; $cRight.Width = [System.Windows.GridLength]::Auto
                $topGrid.ColumnDefinitions.Add($cRight)

                $tbDay = New-Object System.Windows.Controls.TextBlock
                $tbDay.Text = $de.Label
                $tbDay.FontSize = 12.5
                $tbDay.FontWeight = [System.Windows.FontWeights]::SemiBold
                $tbDay.Foreground = $bWhite
                [System.Windows.Controls.Grid]::SetColumn($tbDay, 0)
                $topGrid.Children.Add($tbDay) | Out-Null

                $tbTot = New-Object System.Windows.Controls.TextBlock
                $tbTot.Text = Format-DataSize $de.Total
                $tbTot.FontSize = 12.5
                $tbTot.FontWeight = [System.Windows.FontWeights]::SemiBold
                $tbTot.Foreground = $bWhite
                [System.Windows.Controls.Grid]::SetColumn($tbTot, 1)
                $topGrid.Children.Add($tbTot) | Out-Null
                $sp.Children.Add($topGrid) | Out-Null

                # Dual bar
                $barTrack = New-Object System.Windows.Controls.Border
                $barTrack.Height = 5
                $barTrack.Background = $bTrackBg
                $barTrack.CornerRadius = New-Object System.Windows.CornerRadius(2.5)
                $barTrack.Margin = New-Object System.Windows.Thickness(0, 5, 0, 5)
                $barHost = New-Object System.Windows.Controls.StackPanel
                $barHost.Orientation = [System.Windows.Controls.Orientation]::Horizontal
                $rxW = [Math]::Max(0.0, ($de.Rx / [double]$maxDay) * 560.0)
                $txW = [Math]::Max(0.0, ($de.Tx / [double]$maxDay) * 560.0)
                if ($rxW -gt 0) {
                    $bRx = New-Object System.Windows.Controls.Border; $bRx.Width = $rxW; $bRx.Height = 5; $bRx.Background = $bDownBrush; $bRx.CornerRadius = New-Object System.Windows.CornerRadius(2.5,0,0,2.5)
                    $barHost.Children.Add($bRx) | Out-Null
                }
                if ($txW -gt 0) {
                    $bTx = New-Object System.Windows.Controls.Border; $bTx.Width = $txW; $bTx.Height = 5; $bTx.Background = $bUpBrush; $bTx.CornerRadius = New-Object System.Windows.CornerRadius(0,2.5,2.5,0)
                    $barHost.Children.Add($bTx) | Out-Null
                }
                $barTrack.Child = $barHost
                $sp.Children.Add($barTrack) | Out-Null

                $botGrid = New-Object System.Windows.Controls.Grid
                $botGrid.ColumnDefinitions.Add((New-Object System.Windows.Controls.ColumnDefinition))
                $cBr = New-Object System.Windows.Controls.ColumnDefinition; $cBr.Width = [System.Windows.GridLength]::Auto
                $botGrid.ColumnDefinitions.Add($cBr)

                $tbMeta = New-Object System.Windows.Controls.TextBlock
                $tbMeta.Text = "Top app: $($de.TopApp)"
                $tbMeta.FontSize = 10.5
                $tbMeta.Foreground = $bAccent
                [System.Windows.Controls.Grid]::SetColumn($tbMeta, 0)
                $botGrid.Children.Add($tbMeta) | Out-Null

                $tbBreakdown = New-Object System.Windows.Controls.TextBlock
                $tbBreakdown.Text = "$arrowDown $(Format-DataSize $de.Rx)   $arrowUp $(Format-DataSize $de.Tx)"
                $tbBreakdown.FontSize = 10.5
                $tbBreakdown.Foreground = $bMuted
                [System.Windows.Controls.Grid]::SetColumn($tbBreakdown, 1)
                $botGrid.Children.Add($tbBreakdown) | Out-Null
                $sp.Children.Add($botGrid) | Out-Null

                $card.Child = $sp
                $usageListPanel.Children.Add($card) | Out-Null
            }
            return
        }

        # Per-App Ranked List (Today, This Month, or Selected Archived Day)
        $sortPanel.Visibility = [System.Windows.Visibility]::Visible
        $activeMap = @{}
        if ($state.Tab -eq 'Days' -and $state.SelectedDay) {
            $btnBackToDays.Visibility  = [System.Windows.Visibility]::Visible
            $btnResetPeriod.Visibility = [System.Windows.Visibility]::Collapsed
            $histSubtitle.Text         = "Per-App Breakdown for $($state.SelectedDay)"
            if ($state.SelectedDay -eq $script:AppUsage.DailyDate) {
                $activeMap = $script:AppUsage.Daily
            } elseif ($script:AppUsage.DailyArchive.ContainsKey($state.SelectedDay)) {
                $activeMap = $script:AppUsage.DailyArchive[$state.SelectedDay].Apps
            }
        } elseif ($state.Tab -eq 'Daily') {
            $btnBackToDays.Visibility  = [System.Windows.Visibility]::Collapsed
            $btnResetPeriod.Visibility = [System.Windows.Visibility]::Visible
            $btnResetPeriod.Content    = "Reset Today"
            $histSubtitle.Text         = "Today ($($script:AppUsage.DailyDate))"
            $activeMap                 = $script:AppUsage.Daily
        } else {
            $btnBackToDays.Visibility  = [System.Windows.Visibility]::Collapsed
            $btnResetPeriod.Visibility = [System.Windows.Visibility]::Visible
            $btnResetPeriod.Content    = "Reset Month"
            $monthTitle = [DateTime]::Now.ToString('MMMM yyyy')
            $histSubtitle.Text         = "This Month ($monthTitle)"
            $activeMap                 = $script:AppUsage.Monthly
        }

        $rows = Get-AppUsageSortedList $activeMap $state.SortBy
        $sumRx = 0L; $sumTx = 0L
        foreach ($r in $rows) { $sumRx += $r.Rx; $sumTx += $r.Tx }
        $sumTot = $sumRx + $sumTx

        $kpiTotal.Text   = Format-DataSize $sumTot
        $kpiDown.Text    = Format-DataSize $sumRx
        $kpiUp.Text      = Format-DataSize $sumTx
        $kpiDownPct.Text = if ($sumTot -gt 0) { '{0:0.0}% of total' -f (($sumRx / [double]$sumTot) * 100) } else { '0%' }
        $kpiUpPct.Text   = if ($sumTot -gt 0) { '{0:0.0}% of total' -f (($sumTx / [double]$sumTot) * 100) } else { '0%' }

        $capBytes = Get-DataCapBytes
        if ($capBytes -gt 0 -and (($state.Tab -eq 'Monthly' -and $script:Config.DataCapPeriod -ne 'Daily') -or ($state.Tab -eq 'Daily' -and $script:Config.DataCapPeriod -eq 'Daily'))) {
            $capPct = ($sumTot / $capBytes) * 100.0
            $kpiCapNote.Text = ('{0:0.1}% of {1} cap' -f $capPct, (Get-DataCapDisplay))
        } else {
            $kpiCapNote.Text = "$($rows.Count) tracked app(s)"
        }

        $topRow = $rows | Select-Object -First 1
        if ($topRow) {
            $kpiTopApp.Text = $topRow.Name
            $kpiTopVal.Text = ('{0} ({1:0.1}%)' -f (Format-DataSize $topRow.Total), $topRow.Pct)
        } else {
            $kpiTopApp.Text = '--'
            $kpiTopVal.Text = 'Collecting traffic...'
        }

        if ($filterText) {
            $rows = @($rows | Where-Object { $_.Name.ToLower().Contains($filterText) -or $_.Exe.ToLower().Contains($filterText) })
        }

        $lblRowCount.Text = "$($rows.Count) application(s)"

        if ($rows.Count -eq 0) {
            $emptyTb = New-Object System.Windows.Controls.TextBlock
            $emptyTb.Text = "No per-app network usage recorded for this period yet.`nKeep NetSpeedTaskbar running and usage will populate automatically."
            $emptyTb.Foreground = $bMuted
            $emptyTb.FontSize = 12
            $emptyTb.TextAlignment = [System.Windows.TextAlignment]::Center
            $emptyTb.Margin = New-Object System.Windows.Thickness(20, 60, 20, 20)
            $usageListPanel.Children.Add($emptyTb) | Out-Null
            return
        }

        $maxTotal = [Math]::Max(1L, ($rows | Measure-Object -Property Total -Maximum).Maximum)
        $rank = 0
        foreach ($r in $rows) {
            $rank++
            $card = New-Object System.Windows.Controls.Border
            $card.Background      = $bCardBg
            $card.BorderBrush     = $bCardBd
            $card.BorderThickness = New-Object System.Windows.Thickness(1)
            $card.CornerRadius    = New-Object System.Windows.CornerRadius(6)
            $card.Padding         = New-Object System.Windows.Thickness(12, 8, 12, 8)
            $card.Margin          = New-Object System.Windows.Thickness(2, 3, 2, 3)

            $sp = New-Object System.Windows.Controls.StackPanel

            # Top Row: Rank + App Name + Exe on left; Total + Share % on right
            $topGrid = New-Object System.Windows.Controls.Grid
            $topGrid.ColumnDefinitions.Add((New-Object System.Windows.Controls.ColumnDefinition))
            $cR = New-Object System.Windows.Controls.ColumnDefinition; $cR.Width = [System.Windows.GridLength]::Auto
            $topGrid.ColumnDefinitions.Add($cR)

            $leftSp = New-Object System.Windows.Controls.StackPanel
            $leftSp.Orientation = [System.Windows.Controls.Orientation]::Horizontal
            $tbRank = New-Object System.Windows.Controls.TextBlock
            $tbRank.Text = "#$rank"
            $tbRank.FontSize = 11
            $tbRank.Foreground = $bSubtle
            $tbRank.VerticalAlignment = [System.Windows.VerticalAlignment]::Center
            $tbRank.Margin = New-Object System.Windows.Thickness(0, 0, 8, 0)
            $leftSp.Children.Add($tbRank) | Out-Null

            $tbName = New-Object System.Windows.Controls.TextBlock
            $tbName.Text = $r.Name
            $tbName.FontSize = 12.5
            $tbName.FontWeight = [System.Windows.FontWeights]::SemiBold
            $tbName.Foreground = $bWhite
            $tbName.VerticalAlignment = [System.Windows.VerticalAlignment]::Center
            $leftSp.Children.Add($tbName) | Out-Null

            if ($r.Exe -and $r.Exe.ToLower() -ne $r.Name.ToLower()) {
                $tbExe = New-Object System.Windows.Controls.TextBlock
                $tbExe.Text = "  ($($r.Exe))"
                $tbExe.FontSize = 10.5
                $tbExe.Foreground = $bSubtle
                $tbExe.VerticalAlignment = [System.Windows.VerticalAlignment]::Center
                $leftSp.Children.Add($tbExe) | Out-Null
            }
            [System.Windows.Controls.Grid]::SetColumn($leftSp, 0)
            $topGrid.Children.Add($leftSp) | Out-Null

            $rightSp = New-Object System.Windows.Controls.StackPanel
            $rightSp.Orientation = [System.Windows.Controls.Orientation]::Horizontal
            $tbTot = New-Object System.Windows.Controls.TextBlock
            $tbTot.Text = Format-DataSize $r.Total
            $tbTot.FontSize = 12.5
            $tbTot.FontWeight = [System.Windows.FontWeights]::SemiBold
            $tbTot.Foreground = $bWhite
            $rightSp.Children.Add($tbTot) | Out-Null

            $tbPct = New-Object System.Windows.Controls.TextBlock
            $tbPct.Text = ('  ({0:0.1}%)' -f $r.Pct)
            $tbPct.FontSize = 11
            $tbPct.Foreground = $bMuted
            $tbPct.VerticalAlignment = [System.Windows.VerticalAlignment]::Center
            $rightSp.Children.Add($tbPct) | Out-Null
            [System.Windows.Controls.Grid]::SetColumn($rightSp, 1)
            $topGrid.Children.Add($rightSp) | Out-Null
            $sp.Children.Add($topGrid) | Out-Null

            # Middle Row: Proportional Dual-Color Bar (Download Mint + Upload Amber)
            $barTrack = New-Object System.Windows.Controls.Border
            $barTrack.Height = 5
            $barTrack.Background = $bTrackBg
            $barTrack.CornerRadius = New-Object System.Windows.CornerRadius(2.5)
            $barTrack.Margin = New-Object System.Windows.Thickness(0, 5, 0, 5)
            $barHost = New-Object System.Windows.Controls.StackPanel
            $barHost.Orientation = [System.Windows.Controls.Orientation]::Horizontal
            $maxBarW = 560.0
            $rxW = if ($r.Rx -gt 0) { [Math]::Max(2.0, ($r.Rx / [double]$maxTotal) * $maxBarW) } else { 0.0 }
            $txW = if ($r.Tx -gt 0) { [Math]::Max(2.0, ($r.Tx / [double]$maxTotal) * $maxBarW) } else { 0.0 }
            if ($rxW -gt 0) {
                $bRx = New-Object System.Windows.Controls.Border; $bRx.Width = $rxW; $bRx.Height = 5; $bRx.Background = $bDownBrush
                $bRx.CornerRadius = if ($txW -gt 0) { New-Object System.Windows.CornerRadius(2.5,0,0,2.5) } else { New-Object System.Windows.CornerRadius(2.5) }
                $barHost.Children.Add($bRx) | Out-Null
            }
            if ($txW -gt 0) {
                $bTx = New-Object System.Windows.Controls.Border; $bTx.Width = $txW; $bTx.Height = 5; $bTx.Background = $bUpBrush
                $bTx.CornerRadius = if ($rxW -gt 0) { New-Object System.Windows.CornerRadius(0,2.5,2.5,0) } else { New-Object System.Windows.CornerRadius(2.5) }
                $barHost.Children.Add($bTx) | Out-Null
            }
            $barTrack.Child = $barHost
            $sp.Children.Add($barTrack) | Out-Null

            # Bottom Row: Download & Upload exact values
            $botSp = New-Object System.Windows.Controls.StackPanel
            $botSp.Orientation = [System.Windows.Controls.Orientation]::Horizontal
            $tbDown = New-Object System.Windows.Controls.TextBlock
            $tbDown.Text = "$arrowDown $(Format-DataSize $r.Rx)"
            $tbDown.FontSize = 10.5
            $tbDown.Foreground = $bDownBrush
            $tbDown.Margin = New-Object System.Windows.Thickness(0, 0, 16, 0)
            $botSp.Children.Add($tbDown) | Out-Null

            $tbUp = New-Object System.Windows.Controls.TextBlock
            $tbUp.Text = "$arrowUp $(Format-DataSize $r.Tx)"
            $tbUp.FontSize = 10.5
            $tbUp.Foreground = $bUpBrush
            $botSp.Children.Add($tbUp) | Out-Null
            $sp.Children.Add($botSp) | Out-Null

            $card.Child = $sp
            $usageListPanel.Children.Add($card) | Out-Null
        }
    }

    $script:histCtx.BtnTabToday.Add_Click({   if ($script:histCtx) { $script:histCtx.Tab = 'Daily';   $script:histCtx.SelectedDay = $null; & $script:appHistoryRefreshAction } })
    $script:histCtx.BtnTabMonth.Add_Click({   if ($script:histCtx) { $script:histCtx.Tab = 'Monthly'; $script:histCtx.SelectedDay = $null; & $script:appHistoryRefreshAction } })
    $script:histCtx.BtnTabDays.Add_Click({    if ($script:histCtx) { $script:histCtx.Tab = 'Days';    $script:histCtx.SelectedDay = $null; & $script:appHistoryRefreshAction } })
    $script:histCtx.BtnBackToDays.Add_Click({ if ($script:histCtx) { $script:histCtx.SelectedDay = $null; & $script:appHistoryRefreshAction } })

    $script:histCtx.BtnSortTotal.Add_Click({ if ($script:histCtx) { $script:histCtx.SortBy = 'Total';    & $script:appHistoryRefreshAction } })
    $script:histCtx.BtnSortDown.Add_Click({  if ($script:histCtx) { $script:histCtx.SortBy = 'Download'; & $script:appHistoryRefreshAction } })
    $script:histCtx.BtnSortUp.Add_Click({    if ($script:histCtx) { $script:histCtx.SortBy = 'Upload';   & $script:appHistoryRefreshAction } })

    $script:histCtx.TxtSearch.Add_TextChanged({ if ($script:appHistoryRefreshAction) { & $script:appHistoryRefreshAction } })
    $script:histCtx.BtnRefreshHist.Add_Click({ if ($script:appHistoryRefreshAction) { & $script:appHistoryRefreshAction } })
    $script:histCtx.BtnExportCsv.Add_Click({
        if ($script:histCtx) {
            $expPeriod = if ($script:histCtx.Tab -eq 'Daily') { 'Daily' } else { 'Monthly' }
            Export-AppUsageCsv $expPeriod
        }
    })
    $script:histCtx.BtnResetPeriod.Add_Click({
        if (-not $script:histCtx) { return }
        $label = if ($script:histCtx.Tab -eq 'Daily') { "today's" } else { "this month's" }
        $ans = [System.Windows.MessageBox]::Show("Reset $label per-app usage history?", "NetSpeedTaskbar", [System.Windows.MessageBoxButton]::YesNo, [System.Windows.MessageBoxImage]::Question)
        if ($ans -eq [System.Windows.MessageBoxResult]::Yes) {
            if ($script:histCtx.Tab -eq 'Daily') { $script:AppUsage.Daily = @{} } else { $script:AppUsage.Monthly = @{} }
            Save-AppUsage
            if ($script:appHistoryRefreshAction) { & $script:appHistoryRefreshAction }
        }
    })
    $script:histCtx.BtnCloseHist.Add_Click({ if ($script:histCtx -and $script:histCtx.Win) { $script:histCtx.Win.Close() } })
    $hWin.Add_Closed({
        $script:appHistoryWindow = $null
        $script:appHistoryRefreshAction = $null
        $script:histCtx = $null
    })

    $hWin.Show()
    & $script:appHistoryRefreshAction
}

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

function Apply-UnifiedTheme([string]$themeName) {
    $ctx = $script:dashCtx
    if (-not $ctx -or -not $ctx.Win) { return }
    $isDark = ($themeName -ne 'Light')
    $res = $ctx.Win.Resources
    if ($isDark) {
        $res['BgRoot']      = $brushConverter.ConvertFromString('#181818')
        $res['BgSidebar']   = $brushConverter.ConvertFromString('#141414')
        $res['BgCard']      = $brushConverter.ConvertFromString('#222222')
        $res['BgCardAlt']   = $brushConverter.ConvertFromString('#1C1C1C')
        $res['BgInput']     = $brushConverter.ConvertFromString('#141414')
        $res['BdSubtle']    = $brushConverter.ConvertFromString('#24FFFFFF')
        $res['FgPrimary']   = $brushConverter.ConvertFromString('#F3F3F3')
        $res['FgSecondary'] = $brushConverter.ConvertFromString('#A6B7C9')
        $res['FgMuted']     = $brushConverter.ConvertFromString('#76889B')
        $res['NavHover']    = $brushConverter.ConvertFromString('#1AFFFFFF')
        $res['NavActive']   = $brushConverter.ConvertFromString('#2660CDFF')
        $ctx.BtnThemeToggle.Content = 'Light Mode'
    } else {
        $res['BgRoot']      = $brushConverter.ConvertFromString('#F3F4F6')
        $res['BgSidebar']   = $brushConverter.ConvertFromString('#EAECEF')
        $res['BgCard']      = $brushConverter.ConvertFromString('#FFFFFF')
        $res['BgCardAlt']   = $brushConverter.ConvertFromString('#F8FAFC')
        $res['BgInput']     = $brushConverter.ConvertFromString('#FFFFFF')
        $res['BdSubtle']    = $brushConverter.ConvertFromString('#1E000000')
        $res['FgPrimary']   = $brushConverter.ConvertFromString('#1A1A1A')
        $res['FgSecondary'] = $brushConverter.ConvertFromString('#475569')
        $res['FgMuted']     = $brushConverter.ConvertFromString('#64748B')
        $res['NavHover']    = $brushConverter.ConvertFromString('#12000000')
        $res['NavActive']   = $brushConverter.ConvertFromString('#220078D4')
        $ctx.BtnThemeToggle.Content = 'Dark Mode'
    }
}

function Show-UnifiedDashboardWindow {
    param(
        [string]$Page = '',
        [string]$DiagTest = '',
        [string]$DiagTarget = ''
    )

    $validPages = @('Overview','Diagnostics','Traffic','Connections','Adapters','Events','Alerts','Settings','About')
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
        Title="NetSpeedTaskbar"
        Width="980" Height="660"
        MinWidth="820" MinHeight="540"
        WindowStartupLocation="CenterScreen"
        Background="{DynamicResource BgRoot}"
        Foreground="{DynamicResource FgPrimary}"
        FontFamily="Segoe UI Variable Text, Segoe UI"
        SnapsToDevicePixels="True">
    <Window.Resources>
        <SolidColorBrush x:Key="BgRoot"      Color="#181818"/>
        <SolidColorBrush x:Key="BgSidebar"   Color="#141414"/>
        <SolidColorBrush x:Key="BgCard"      Color="#222222"/>
        <SolidColorBrush x:Key="BgCardAlt"   Color="#1C1C1C"/>
        <SolidColorBrush x:Key="BgInput"     Color="#141414"/>
        <SolidColorBrush x:Key="BdSubtle"    Color="#24FFFFFF"/>
        <SolidColorBrush x:Key="FgPrimary"   Color="#F3F3F3"/>
        <SolidColorBrush x:Key="FgSecondary" Color="#A6B7C9"/>
        <SolidColorBrush x:Key="FgMuted"     Color="#76889B"/>
        <SolidColorBrush x:Key="NavHover"    Color="#1AFFFFFF"/>
        <SolidColorBrush x:Key="NavActive"   Color="#2660CDFF"/>

        <Style x:Key="NavBtn" TargetType="Button">
            <Setter Property="Background" Value="Transparent"/>
            <Setter Property="Foreground" Value="{DynamicResource FgSecondary}"/>
            <Setter Property="BorderThickness" Value="0"/>
            <Setter Property="HorizontalContentAlignment" Value="Left"/>
            <Setter Property="Padding" Value="12,8"/>
            <Setter Property="Margin" Value="8,2"/>
            <Setter Property="FontSize" Value="12.5"/>
            <Setter Property="Cursor" Value="Hand"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="Button">
                        <Border Name="Bd" Background="{TemplateBinding Background}" CornerRadius="6" Padding="{TemplateBinding Padding}">
                            <ContentPresenter HorizontalAlignment="{TemplateBinding HorizontalContentAlignment}" VerticalAlignment="Center"/>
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

        <Style x:Key="FluentBtn" TargetType="Button">
            <Setter Property="Background" Value="{DynamicResource BgCard}"/>
            <Setter Property="Foreground" Value="{DynamicResource FgPrimary}"/>
            <Setter Property="BorderBrush" Value="{DynamicResource BdSubtle}"/>
            <Setter Property="BorderThickness" Value="1"/>
            <Setter Property="Padding" Value="11,5"/>
            <Setter Property="FontSize" Value="11.5"/>
            <Setter Property="Cursor" Value="Hand"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="Button">
                        <Border Name="Bd" Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="{TemplateBinding BorderThickness}" CornerRadius="6" Padding="{TemplateBinding Padding}">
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

        <Style x:Key="AccentBtn" TargetType="Button" BasedOn="{StaticResource FluentBtn}">
            <Setter Property="Background" Value="#2563EB"/>
            <Setter Property="Foreground" Value="#FFFFFF"/>
            <Setter Property="BorderBrush" Value="#60CDFF"/>
        </Style>

        <Style x:Key="CardBorder" TargetType="Border">
            <Setter Property="Background" Value="{DynamicResource BgCard}"/>
            <Setter Property="BorderBrush" Value="{DynamicResource BdSubtle}"/>
            <Setter Property="BorderThickness" Value="1"/>
            <Setter Property="CornerRadius" Value="8"/>
            <Setter Property="Padding" Value="13,10"/>
        </Style>

        <Style x:Key="InputBox" TargetType="TextBox">
            <Setter Property="Background" Value="{DynamicResource BgInput}"/>
            <Setter Property="Foreground" Value="{DynamicResource FgPrimary}"/>
            <Setter Property="CaretBrush" Value="{DynamicResource FgPrimary}"/>
            <Setter Property="BorderBrush" Value="{DynamicResource BdSubtle}"/>
            <Setter Property="BorderThickness" Value="1"/>
            <Setter Property="Padding" Value="7,4"/>
            <Setter Property="FontSize" Value="12"/>
        </Style>
    </Window.Resources>

    <Grid>
        <Grid.ColumnDefinitions>
            <ColumnDefinition Width="206"/>
            <ColumnDefinition Width="*"/>
        </Grid.ColumnDefinitions>
        <Grid.RowDefinitions>
            <RowDefinition Height="*"/>
            <RowDefinition Height="28"/>
        </Grid.RowDefinitions>

        <!-- PERSISTENT LEFT NAVIGATION SIDEBAR -->
        <Border Grid.Column="0" Grid.Row="0" Background="{DynamicResource BgSidebar}" BorderBrush="{DynamicResource BdSubtle}" BorderThickness="0,0,1,0">
            <Grid>
                <Grid.RowDefinitions>
                    <RowDefinition Height="Auto"/>
                    <RowDefinition Height="*"/>
                    <RowDefinition Height="Auto"/>
                </Grid.RowDefinitions>

                <StackPanel Grid.Row="0" Margin="16,16,14,12">
                    <TextBlock Text="NetSpeedTaskbar" FontSize="15.5" FontWeight="SemiBold" Foreground="{DynamicResource FgPrimary}"/>
                    <TextBlock Text="Network Monitor &amp; Diagnostics" FontSize="10" Foreground="{DynamicResource FgMuted}" Margin="0,2,0,0"/>
                </StackPanel>

                <ScrollViewer Grid.Row="1" VerticalScrollBarVisibility="Auto">
                    <StackPanel>
                        <Button Name="NavOverview"     Content="Overview"          Style="{StaticResource NavBtn}"/>
                        <Button Name="NavDiagnostics"  Content="Diagnostics"       Style="{StaticResource NavBtn}"/>
                        <Button Name="NavTraffic"      Content="Traffic Analytics" Style="{StaticResource NavBtn}"/>
                        <Button Name="NavConnections"  Content="Connections"       Style="{StaticResource NavBtn}"/>
                        <Button Name="NavAdapters"     Content="Wi-Fi &amp; Adapters" Style="{StaticResource NavBtn}"/>
                        <Button Name="NavEvents"       Content="Event History"     Style="{StaticResource NavBtn}"/>
                        <Rectangle Height="1" Fill="{DynamicResource BdSubtle}" Margin="14,6"/>
                        <Button Name="NavAlerts"       Content="Alerts"            Style="{StaticResource NavBtn}"/>
                        <Button Name="NavSettings"     Content="Settings"          Style="{StaticResource NavBtn}"/>
                        <Button Name="NavAbout"        Content="About"             Style="{StaticResource NavBtn}"/>
                    </StackPanel>
                </ScrollViewer>

                <Border Grid.Row="2" Margin="10,8,10,10" Background="{DynamicResource BgCard}" BorderBrush="{DynamicResource BdSubtle}" BorderThickness="1" CornerRadius="6" Padding="10,7">
                    <StackPanel>
                        <TextBlock Name="SideAdapterLbl" Text="Checking adapter..." FontSize="10.5" FontWeight="SemiBold" Foreground="{DynamicResource FgPrimary}" TextTrimming="CharacterEllipsis"/>
                        <TextBlock Name="SideSpeedLbl"   Text="0.0 KB/s / 0.0 KB/s" FontSize="10" Foreground="{DynamicResource FgSecondary}" Typography.NumeralAlignment="Tabular" Margin="0,2,0,0"/>
                    </StackPanel>
                </Border>
            </Grid>
        </Border>

        <!-- MAIN CONTENT AREA (HEADER + DYNAMIC PAGE HOST) -->
        <Grid Grid.Column="1" Grid.Row="0">
            <Grid.RowDefinitions>
                <RowDefinition Height="Auto"/>
                <RowDefinition Height="*"/>
            </Grid.RowDefinitions>

            <!-- CONSISTENT TOP HEADER -->
            <Border Grid.Row="0" Background="{DynamicResource BgRoot}" BorderBrush="{DynamicResource BdSubtle}" BorderThickness="0,0,0,1" Padding="20,13">
                <Grid>
                    <Grid.ColumnDefinitions>
                        <ColumnDefinition Width="*"/>
                        <ColumnDefinition Width="Auto"/>
                    </Grid.ColumnDefinitions>
                    <StackPanel Grid.Column="0">
                        <TextBlock Name="HdrPageTitle"    Text="Overview" FontSize="18" FontWeight="SemiBold" Foreground="{DynamicResource FgPrimary}"/>
                        <TextBlock Name="HdrPageSubtitle" Text="Live network throughput, latency, and bandwidth summary" FontSize="11" Foreground="{DynamicResource FgMuted}" Margin="0,1,0,0"/>
                    </StackPanel>
                    <StackPanel Grid.Column="1" Orientation="Horizontal" VerticalAlignment="Center">
                        <Border Name="HdrStatusPill" Background="#2638E1B0" BorderBrush="#8038E1B0" BorderThickness="1" CornerRadius="10" Padding="10,3" Margin="0,0,10,0">
                            <TextBlock Name="HdrStatusText" Text="Healthy" FontSize="11" FontWeight="SemiBold" Foreground="#38E1B0"/>
                        </Border>
                        <Button Name="BtnThemeToggle" Content="Light Mode" Style="{StaticResource FluentBtn}"/>
                    </StackPanel>
                </Grid>
            </Border>

            <!-- DYNAMIC CONTENT PAGES -->
            <Grid Grid.Row="1" Margin="18,14">

                <!-- 1. OVERVIEW PAGE -->
                <ScrollViewer Name="PageOverview" VerticalScrollBarVisibility="Auto" Visibility="Visible">
                    <StackPanel>
                        <Grid Margin="0,0,0,12">
                            <Grid.ColumnDefinitions>
                                <ColumnDefinition Width="*"/><ColumnDefinition Width="*"/><ColumnDefinition Width="*"/><ColumnDefinition Width="*"/>
                            </Grid.ColumnDefinitions>
                            <Border Grid.Column="0" Style="{StaticResource CardBorder}" Margin="0,0,8,0">
                                <StackPanel>
                                    <TextBlock Text="DOWNLOAD" FontSize="9.5" Foreground="{DynamicResource FgMuted}" FontWeight="SemiBold"/>
                                    <TextBlock Name="OvDown" Text="0.0 KB/s" FontSize="18" FontWeight="SemiBold" Foreground="#38E1B0" Typography.NumeralAlignment="Tabular" Margin="0,3,0,0"/>
                                    <TextBlock Name="OvToday" Text="Today: 0 B" FontSize="10" Foreground="{DynamicResource FgSecondary}" Margin="0,2,0,0"/>
                                </StackPanel>
                            </Border>
                            <Border Grid.Column="1" Style="{StaticResource CardBorder}" Margin="0,0,8,0">
                                <StackPanel>
                                    <TextBlock Text="UPLOAD" FontSize="9.5" Foreground="{DynamicResource FgMuted}" FontWeight="SemiBold"/>
                                    <TextBlock Name="OvUp" Text="0.0 KB/s" FontSize="18" FontWeight="SemiBold" Foreground="#FFA447" Typography.NumeralAlignment="Tabular" Margin="0,3,0,0"/>
                                    <TextBlock Name="OvMonth" Text="Month: 0 B" FontSize="10" Foreground="{DynamicResource FgSecondary}" Margin="0,2,0,0"/>
                                </StackPanel>
                            </Border>
                            <Border Grid.Column="2" Style="{StaticResource CardBorder}" Margin="0,0,8,0">
                                <StackPanel>
                                    <TextBlock Text="LATENCY &amp; LOSS" FontSize="9.5" Foreground="{DynamicResource FgMuted}" FontWeight="SemiBold"/>
                                    <TextBlock Name="OvPing" Text="-- ms" FontSize="18" FontWeight="SemiBold" Foreground="#60CDFF" Typography.NumeralAlignment="Tabular" Margin="0,3,0,0"/>
                                    <TextBlock Name="OvLoss" Text="Loss: 0%  |  Jitter: --" FontSize="10" Foreground="{DynamicResource FgSecondary}" Margin="0,2,0,0"/>
                                </StackPanel>
                            </Border>
                            <Border Grid.Column="3" Style="{StaticResource CardBorder}">
                                <StackPanel>
                                    <TextBlock Text="QUALITY SCORE" FontSize="9.5" Foreground="{DynamicResource FgMuted}" FontWeight="SemiBold"/>
                                    <TextBlock Name="OvQuality" Text="--/100" FontSize="18" FontWeight="SemiBold" Foreground="#38E1B0" Typography.NumeralAlignment="Tabular" Margin="0,3,0,0"/>
                                    <TextBlock Name="OvAdapter" Text="Adapter: --" FontSize="10" Foreground="{DynamicResource FgSecondary}" TextTrimming="CharacterEllipsis" Margin="0,2,0,0"/>
                                </StackPanel>
                            </Border>
                        </Grid>

                        <Border Style="{StaticResource CardBorder}" Margin="0,0,0,12">
                            <StackPanel>
                                <Grid Margin="0,0,0,6">
                                    <TextBlock Text="Real-Time Bandwidth" FontSize="12.5" FontWeight="SemiBold" Foreground="{DynamicResource FgPrimary}"/>
                                    <TextBlock Name="OvGraphScale" Text="Scale: 0 - 10 KB/s" FontSize="10.5" Foreground="{DynamicResource FgMuted}" HorizontalAlignment="Right"/>
                                </Grid>
                                <Border Background="{DynamicResource BgCardAlt}" BorderBrush="{DynamicResource BdSubtle}" BorderThickness="1" CornerRadius="6" Height="165" Padding="4">
                                    <Canvas Name="OvBwCanvas" ClipToBounds="True">
                                        <Polygon  Name="OvBwDownArea" Fill="#2238E1B0"/>
                                        <Polygon  Name="OvBwUpArea"   Fill="#22FFA447"/>
                                        <Polyline Name="OvBwDownLine" Stroke="#38E1B0" StrokeThickness="2"/>
                                        <Polyline Name="OvBwUpLine"   Stroke="#FFA447" StrokeThickness="2"/>
                                    </Canvas>
                                </Border>
                            </StackPanel>
                        </Border>

                        <Border Style="{StaticResource CardBorder}">
                            <StackPanel>
                                <Grid Margin="0,0,0,6">
                                    <TextBlock Text="Top Bandwidth-Consuming Applications" FontSize="12.5" FontWeight="SemiBold" Foreground="{DynamicResource FgPrimary}"/>
                                    <Button Name="BtnOvGoTraffic" Content="View Full Traffic Analytics" Style="{StaticResource FluentBtn}" HorizontalAlignment="Right" Padding="8,3" FontSize="10.5"/>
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
                                <TextBlock Text="TODAY'S USAGE" FontSize="9.5" Foreground="{DynamicResource FgMuted}" FontWeight="SemiBold"/>
                                <TextBlock Name="TrTodayVal" Text="0 B" FontSize="16" FontWeight="SemiBold" Foreground="{DynamicResource FgPrimary}" Typography.NumeralAlignment="Tabular" Margin="0,2,0,0"/>
                                <TextBlock Name="TrTodaySub" Text="Down: 0 B | Up: 0 B" FontSize="10" Foreground="{DynamicResource FgSecondary}"/>
                            </StackPanel>
                        </Border>
                        <Border Grid.Column="1" Style="{StaticResource CardBorder}" Margin="0,0,8,0">
                            <StackPanel>
                                <TextBlock Text="MONTHLY USAGE" FontSize="9.5" Foreground="{DynamicResource FgMuted}" FontWeight="SemiBold"/>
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

        <!-- BOTTOM STATUS BAR -->
        <Border Grid.Column="0" Grid.ColumnSpan="2" Grid.Row="1" Background="{DynamicResource BgSidebar}" BorderBrush="{DynamicResource BdSubtle}" BorderThickness="0,1,0,0" Padding="14,0">
            <Grid>
                <TextBlock Name="StatusLeft"  Text="Adapter: Checking..." FontSize="10.5" Foreground="{DynamicResource FgSecondary}" VerticalAlignment="Center"/>
                <TextBlock Name="StatusRight" Text="Live: -- / --  |  Ping: -- ms  |  Quality: --" FontSize="10.5" Foreground="{DynamicResource FgSecondary}" HorizontalAlignment="Right" VerticalAlignment="Center" Typography.NumeralAlignment="Tabular"/>
            </Grid>
        </Border>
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
            Events      = $uWin.FindName('PageEvents')
            Alerts      = $uWin.FindName('PageAlerts')
            Settings    = $uWin.FindName('PageSettings')
            About       = $uWin.FindName('PageAbout')
        }
        # Header / Sidebar / Status
        HdrPageTitle     = $uWin.FindName('HdrPageTitle')
        HdrPageSubtitle  = $uWin.FindName('HdrPageSubtitle')
        HdrStatusPill    = $uWin.FindName('HdrStatusPill')
        HdrStatusText    = $uWin.FindName('HdrStatusText')
        BtnThemeToggle   = $uWin.FindName('BtnThemeToggle')
        SideAdapterLbl   = $uWin.FindName('SideAdapterLbl')
        SideSpeedLbl     = $uWin.FindName('SideSpeedLbl')
        StatusLeft       = $uWin.FindName('StatusLeft')
        StatusRight      = $uWin.FindName('StatusRight')
        # Overview
        OvDown           = $uWin.FindName('OvDown'); OvUp = $uWin.FindName('OvUp')
        OvToday          = $uWin.FindName('OvToday'); OvMonth = $uWin.FindName('OvMonth')
        OvPing           = $uWin.FindName('OvPing'); OvLoss = $uWin.FindName('OvLoss')
        OvQuality        = $uWin.FindName('OvQuality'); OvAdapter = $uWin.FindName('OvAdapter')
        OvGraphScale     = $uWin.FindName('OvGraphScale'); OvBwCanvas = $uWin.FindName('OvBwCanvas')
        OvBwDownArea     = $uWin.FindName('OvBwDownArea'); OvBwUpArea = $uWin.FindName('OvBwUpArea')
        OvBwDownLine     = $uWin.FindName('OvBwDownLine'); OvBwUpLine = $uWin.FindName('OvBwUpLine')
        OvTopAppsPanel   = $uWin.FindName('OvTopAppsPanel')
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
        SetSavedLbl      = $uWin.FindName('SetSavedLbl')
        # About
        AbConfigDir      = $uWin.FindName('AbConfigDir')
    }

    $script:dashCtx.AbConfigDir.Text = "Config Path: $configDir"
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
        $ctx.StatusLeft.Text     = "Adapter: $adpTxt"
        $pingStr = if ($qObj -and $qObj.LatencyMs -ge 0) { "$($qObj.LatencyMs) ms" } else { '-- ms' }
        $qStr    = if ($qObj) { "$($qObj.Score)/100 ($($qObj.Label))" } else { '--' }
        $ctx.StatusRight.Text    = "$aD $downTxt   $aU $upTxt   |   Ping: $pingStr   |   Quality: $qStr"

        # Header Status Pill
        if ($script:Config.HealthMonitorEnabled -and $script:healthData) {
            $ctx.HdrStatusText.Text = $script:healthData.ShortStatus
            $pillCol = if ($script:healthData.OverallState -eq 'Healthy') { '#38E1B0' } elseif ($script:healthData.OverallState -eq 'Warn') { '#FFA447' } else { '#FF4D4D' }
            $ctx.HdrStatusText.Foreground  = $brushConverter.ConvertFromString($pillCol)
            $ctx.HdrStatusPill.BorderBrush = $brushConverter.ConvertFromString($pillCol)
        }

        $isDark = ($script:Config.DashboardTheme -ne 'Light')
        $fgMain = $brushConverter.ConvertFromString($(if ($isDark) { '#F3F3F3' } else { '#1A1A1A' }))
        $fgSub  = $brushConverter.ConvertFromString($(if ($isDark) { '#A6B7C9' } else { '#475569' }))
        $rowBg  = $brushConverter.ConvertFromString($(if ($isDark) { '#1C1C1C' } else { '#F8FAFC' }))
        $bMint  = $brushConverter.ConvertFromString('#38E1B0')
        $bAmber = $brushConverter.ConvertFromString('#FFA447')
        $bRed   = $brushConverter.ConvertFromString('#FF6B7A')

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

            # Real-time bandwidth graph
            $hist = $script:analyticsHistory; $cnt = $hist.Count
            $w = if ($ctx.OvBwCanvas.ActualWidth -gt 20) { $ctx.OvBwCanvas.ActualWidth } else { 680.0 }
            $h = if ($ctx.OvBwCanvas.ActualHeight -gt 20) { $ctx.OvBwCanvas.ActualHeight } else { 155.0 }
            $maxY = 10240.0
            foreach ($pt in $hist) { if ($pt.DownBps -gt $maxY) { $maxY = $pt.DownBps }; if ($pt.UpBps -gt $maxY) { $maxY = $pt.UpBps } }
            $maxY = $maxY * 1.15
            $fm = Format-Speed $maxY
            $ctx.OvGraphScale.Text = "Scale: 0 - $($fm.Val)$($fm.Unit)"
            if ($cnt -ge 2) {
                $pD = New-Object System.Windows.Media.PointCollection; $pU = New-Object System.Windows.Media.PointCollection
                $aDA = New-Object System.Windows.Media.PointCollection; $aUA = New-Object System.Windows.Media.PointCollection
                $aDA.Add((New-Object System.Windows.Point(0, $h))); $aUA.Add((New-Object System.Windows.Point(0, $h)))
                for ($i = 0; $i -lt $cnt; $i++) {
                    $x  = ($i / [Math]::Max(1, $cnt - 1)) * $w
                    $yD = [Math]::Max(3.0, $h - (($hist[$i].DownBps / $maxY) * ($h - 6.0)) - 2.0)
                    $yU = [Math]::Max(3.0, $h - (($hist[$i].UpBps   / $maxY) * ($h - 6.0)) - 2.0)
                    $pD.Add((New-Object System.Windows.Point($x, $yD))); $pU.Add((New-Object System.Windows.Point($x, $yU)))
                    $aDA.Add((New-Object System.Windows.Point($x, $yD))); $aUA.Add((New-Object System.Windows.Point($x, $yU)))
                }
                $aDA.Add((New-Object System.Windows.Point($w, $h))); $aUA.Add((New-Object System.Windows.Point($w, $h)))
                $ctx.OvBwDownLine.Points = $pD; $ctx.OvBwUpLine.Points = $pU
                $ctx.OvBwDownArea.Points = $aDA; $ctx.OvBwUpArea.Points = $aUA
            }

            if ($forceStatic -or ($script:tickCounter % 3 -eq 0)) {
                $ctx.OvTopAppsPanel.Children.Clear()
                $topApps = @(Get-AppUsageSortedList $script:AppUsage.Monthly 'Total' | Select-Object -First 5)
                if ($topApps.Count -eq 0) {
                    $tb = New-Object System.Windows.Controls.TextBlock; $tb.Text = 'Collecting per-app usage data...'; $tb.Foreground = $fgSub; $tb.FontSize = 11
                    $ctx.OvTopAppsPanel.Children.Add($tb) | Out-Null
                } else {
                    foreach ($ap in $topApps) {
                        $g = New-Object System.Windows.Controls.Grid; $g.Margin = New-Object System.Windows.Thickness(0, 3, 0, 3)
                        $t1 = New-Object System.Windows.Controls.TextBlock; $t1.Text = $ap.Name; $t1.Foreground = $fgMain; $t1.FontSize = 11.5; $t1.FontWeight = [System.Windows.FontWeights]::SemiBold
                        $t2 = New-Object System.Windows.Controls.TextBlock; $t2.Text = ("{0}  ({1}{2} / {3}{4})" -f (Format-DataSize $ap.Total), $aD, (Format-DataSize $ap.Rx), $aU, (Format-DataSize $ap.Tx)); $t2.Foreground = $fgSub; $t2.FontSize = 11; $t2.HorizontalAlignment = [System.Windows.HorizontalAlignment]::Right
                        $g.Children.Add($t1) | Out-Null; $g.Children.Add($t2) | Out-Null
                        $ctx.OvTopAppsPanel.Children.Add($g) | Out-Null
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
                $u4 = ($ipp.UnicastAddresses | Where-Object { $_.Address.AddressFamily -eq [System.Net.Sockets.AddressFamily]::InterNetwork } | Select-Object -First 1).Address.ToString()
                $gw = ($ipp.GatewayAddresses | Where-Object { $_.Address.ToString() -ne '0.0.0.0' -and $_.Address.ToString() -ne '::' } | Select-Object -First 1).Address.ToString()
                $dns = @($ipp.DnsAddresses | Where-Object { $_.AddressFamily -eq [System.Net.Sockets.AddressFamily]::InterNetwork } | ForEach-Object { $_.ToString() }) -join ', '
                $kvPairs = @(
                    @('Active Adapter', "$($ifc.Name) - $($ifc.Description)"),
                    @('Status', $ifc.OperationalStatus.ToString()),
                    @('Local IPv4', $(if ($u4) { $u4 } else { '--' })),
                    @('Default Gateway', $(if ($gw) { $gw } else { '--' })),
                    @('DNS Servers', $(if ($dns) { $dns } else { '--' })),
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

            $allIfs = [Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces() | Where-Object { $_.NetworkInterfaceType -notin 'Loopback','Tunnel' } | Sort-Object OperationalStatus, Name -Descending
            foreach ($ni in $allIfs) {
                $bd = New-Object System.Windows.Controls.Border; $bd.Background = $rowBg; $bd.CornerRadius = New-Object System.Windows.CornerRadius(5); $bd.Padding = New-Object System.Windows.Thickness(10,6,10,6); $bd.Margin = New-Object System.Windows.Thickness(0,2,0,2)
                $g = New-Object System.Windows.Controls.Grid
                $t1 = New-Object System.Windows.Controls.TextBlock; $t1.Text = "$($ni.Name)  ($($ni.Description))"; $t1.Foreground = $fgMain; $t1.FontSize = 11.5; $t1.FontWeight = [System.Windows.FontWeights]::SemiBold
                $t2 = New-Object System.Windows.Controls.TextBlock; $t2.Text = "$($ni.OperationalStatus)  |  $($ni.NetworkInterfaceType)"; $t2.Foreground = $(if ($ni.OperationalStatus -eq 'Up') { $bMint } else { $fgSub }); $t2.FontSize = 11; $t2.HorizontalAlignment = 'Right'
                $g.Children.Add($t1)|Out-Null; $g.Children.Add($t2)|Out-Null; $bd.Child = $g; $ctx.AdpListPanel.Children.Add($bd) | Out-Null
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
            Events      = 'Timestamped log of disconnections, outages, adapter changes, and alerts'
            Alerts      = 'Configure latency, packet loss, speed, outage, and data cap alert thresholds'
            Settings    = 'Appearance, taskbar widget behaviour, multi-monitor docking, and startup'
            About       = 'Application version, publisher, licence, and configuration details'
        }
        $titles = @{
            Overview = 'Overview'; Diagnostics = 'Diagnostics'; Traffic = 'Traffic Analytics'
            Connections = 'Connections'; Adapters = 'Wi-Fi & Adapters'; Events = 'Event History'
            Alerts = 'Alerts'; Settings = 'Settings'; About = 'About NetSpeedTaskbar'
        }
        $ctx.HdrPageTitle.Text    = $titles[$pgName]
        $ctx.HdrPageSubtitle.Text = $subtitles[$pgName]

        $actBg = $ctx.Win.Resources['NavActive']
        $fgAct = $ctx.Win.Resources['FgPrimary']
        $fgDef = $ctx.Win.Resources['FgSecondary']
        foreach ($k in $ctx.NavMap.Keys) {
            $isAct = ($k -eq $pgName)
            $ctx.NavMap[$k].Background = if ($isAct) { $actBg } else { [System.Windows.Media.Brushes]::Transparent }
            $ctx.NavMap[$k].Foreground = if ($isAct) { $fgAct } else { $fgDef }
            $ctx.NavMap[$k].FontWeight = if ($isAct) { [System.Windows.FontWeights]::SemiBold } else { [System.Windows.FontWeights]::Normal }
            $ctx.PageMap[$k].Visibility = if ($isAct) { [System.Windows.Visibility]::Visible } else { [System.Windows.Visibility]::Collapsed }
        }

        if ($pgName -eq 'Connections') { Start-TcpConnectionsSnapshot }
        if ($pgName -in 'Alerts','Settings') { & $script:dashPopulateFormsAct }
        & $script:dashRefreshAct $true
    }

    # Wire Sidebar Navigation Buttons
    foreach ($nk in @('Overview','Diagnostics','Traffic','Connections','Adapters','Events','Alerts','Settings','About')) {
        $btn = $script:dashCtx.NavMap[$nk]
        $btn.Tag = $nk
        $btn.Add_Click({
            param($s, $e)
            if ($script:dashSwitchPageAct) { & $script:dashSwitchPageAct ([string]$s.Tag) }
        })
    }

    # Header Theme Toggle
    $script:dashCtx.BtnThemeToggle.Add_Click({
        $script:Config.DashboardTheme = if ($script:Config.DashboardTheme -eq 'Light') { 'Dark' } else { 'Light' }
        Save-Config
        Apply-UnifiedTheme $script:Config.DashboardTheme
        if ($script:dashSwitchPageAct -and $script:dashCtx) { & $script:dashSwitchPageAct $script:dashCtx.ActivePage }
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
$hdrStatus.Header    = 'NetSpeedTaskbar  ·  Checking...'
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
$ciType    = New-Object System.Windows.Controls.MenuItem; $ciType.IsEnabled    = $false
$ciSsid    = New-Object System.Windows.Controls.MenuItem; $ciSsid.IsEnabled    = $false
$ciLocalIp = New-Object System.Windows.Controls.MenuItem; $ciLocalIp.Tag       = ''
$ciPublic  = New-Object System.Windows.Controls.MenuItem; $ciPublic.Header     = 'Public IP: Click to Fetch...' ; $ciPublic.Tag = 'NoDismiss'
$ciGateway = New-Object System.Windows.Controls.MenuItem; $ciGateway.Tag       = ''
$ciDns     = New-Object System.Windows.Controls.MenuItem; $ciDns.Tag           = ''
$ciLink    = New-Object System.Windows.Controls.MenuItem; $ciLink.IsEnabled    = $false

$copyTagHandler = [System.Windows.RoutedEventHandler]{
    param($s, $e)
    if ($s.Tag -and $s.Tag -ne '--') {
        try { [System.Windows.Clipboard]::SetText([string]$s.Tag) } catch { }
    }
}
$ciLocalIp.Add_Click($copyTagHandler)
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
            $ipProps = $ifc.GetIPProperties()
            if ($ifc.NetworkInterfaceType -eq 'Wireless80211') {
                $w = Get-CachedWifiDetails $ifc.Id
                $bInfo = if ($w -and $w.Band -and $w.Band -ne '--') { " ($($w.Band), Ch $($w.Channel))" } else { '' }
                $ciType.Header = "Connection Type: Wi-Fi$bInfo"
                $ssidName = if ($w -and $w.Ssid) { $w.Ssid } else { Get-WifiSsid }
                $ciSsid.Header = "Wi-Fi SSID: $(if ($ssidName) { $ssidName } else { '--' })"
                $ciSsid.Visibility = [System.Windows.Visibility]::Visible
                $linkTxt = if ($w -and $w.RxMbps -gt 0) { "$([int]$w.RxMbps) / $([int]$w.TxMbps) Mbps (Signal $($w.SignalQuality)%)" } elseif ($ifc.Speed -gt 0) { "$([int]($ifc.Speed / 1000000)) Mbps" } else { '--' }
                $ciLink.Header = "Adapter Link Speed: $linkTxt"
            } else {
                $ciType.Header = "Connection Type: Ethernet ($($ifc.Name))"
                $ciSsid.Header = 'Wi-Fi SSID: N/A (Wired)'
                $ciSsid.Visibility = [System.Windows.Visibility]::Collapsed
                $linkTxt = if ($ifc.Speed -gt 0) { "$([int]($ifc.Speed / 1000000)) Mbps" } else { '--' }
                $ciLink.Header = "Adapter Link Speed: $linkTxt"
            }

            $u4 = $ipProps.UnicastAddresses | Where-Object { $_.Address.AddressFamily -eq [System.Net.Sockets.AddressFamily]::InterNetwork }
            $locIp = if ($u4) { $u4[0].Address.ToString() } else { '--' }
            $ciLocalIp.Header = "Local IPv4: $locIp  (Click to Copy)"
            $ciLocalIp.Tag    = $locIp

            $gw = $ipProps.GatewayAddresses | Where-Object { $_.Address.ToString() -ne '0.0.0.0' -and $_.Address.ToString() -ne '::' }
            $gwStr = if ($gw) { $gw[0].Address.ToString() } else { '--' }
            $ciGateway.Header = "Default Gateway: $gwStr  (Click to Copy)"
            $ciGateway.Tag    = $gwStr

            $dnsList = @($ipProps.DnsAddresses | Where-Object { $_.AddressFamily -eq [System.Net.Sockets.AddressFamily]::InterNetwork } | Select-Object -First 2 | ForEach-Object { $_.ToString() })
            $dnsStr  = if ($dnsList.Count -gt 0) { $dnsList -join ', ' } else { '--' }
            $ciDns.Header = "DNS Servers: $dnsStr  (Click to Copy)"
            $ciDns.Tag    = $dnsStr
        } else {
            $ciType.Header    = 'Connection Type: Disconnected'
            $ciSsid.Visibility = [System.Windows.Visibility]::Collapsed
            $ciLocalIp.Header = 'Local IPv4: --';      $ciLocalIp.Tag = ''
            $ciGateway.Header = 'Default Gateway: --'; $ciGateway.Tag = ''
            $ciDns.Header     = 'DNS Servers: --';     $ciDns.Tag     = ''
            $ciLink.Header    = 'Adapter Link Speed: --'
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
$catConnInfo.Items.Add($ciType)    | Out-Null
$catConnInfo.Items.Add($ciSsid)    | Out-Null
$catConnInfo.Items.Add($ciLocalIp) | Out-Null
$catConnInfo.Items.Add($ciPublic)  | Out-Null
$catConnInfo.Items.Add($ciGateway) | Out-Null
$catConnInfo.Items.Add($ciDns)     | Out-Null
$catConnInfo.Items.Add($ciLink)    | Out-Null
$menu.Items.Add($catConnInfo) | Out-Null

# --- 5. NETWORK TOOLS ---
$catTools = New-Object System.Windows.Controls.MenuItem
$catTools.Header = 'Network Tools'

$toolFlushDns = New-Object System.Windows.Controls.MenuItem
$toolFlushDns.Header = 'Flush DNS Cache'
$toolFlushDns.Add_Click({ Invoke-FlushDnsCache })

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
        if ($script:hwndSource -and $script:wndProcHook) {
            try { $script:hwndSource.RemoveHook($script:wndProcHook) } catch { }
        }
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

    # Hook WM_DISPLAYCHANGE (0x007E) & WM_DPICHANGED (0x02E0) for instant multi-monitor & scaling auto-reposition
    try {
        $script:hwndSource = [System.Windows.Interop.HwndSource]::FromHwnd($script:hwnd)
        if ($script:hwndSource) {
            $script:wndProcHook = [System.Windows.Interop.HwndSourceHook]{
                param([IntPtr]$hwnd, [int]$msg, [IntPtr]$wParam, [IntPtr]$lParam, [ref]$handled)
                if ($msg -eq 0x007E -or $msg -eq 0x02E0) {
                    Schedule-MonitorReconcile
                }
                return [IntPtr]::Zero
            }
            $script:hwndSource.AddHook($script:wndProcHook)
        }
    } catch { }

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
    
    # 1. 'All' mode: sum across all active non-loopback/tunnel interfaces
    if ($script:Config.Adapter -eq 'All') {
        return @($all | Where-Object { $_.OperationalStatus -eq 'Up' -and $_.NetworkInterfaceType -notin 'Loopback', 'Tunnel' })
    }

    # 2. Specific adapter selected by name or ID
    if ($script:Config.Adapter -and $script:Config.Adapter -ne 'Auto') {
        $matched = @($all | Where-Object { ($_.Name -eq $script:Config.Adapter -or $_.Id -eq $script:Config.Adapter) -and $_.OperationalStatus -eq 'Up' })
        if ($matched.Count -gt 0) { return $matched }
        return @()
    }

    # 3. 'Auto' mode: intelligent active internet adapter discovery
    # Exclude common virtual adapters (Hyper-V, WSL, VMware, VirtualBox, TAP, Tailscale, ZeroTier, etc.)
    $candidates = @()
    foreach ($n in $all) {
        if ($n.OperationalStatus -eq 'Up' -and $n.NetworkInterfaceType -notin 'Loopback', 'Tunnel') {
            $isVirtual = $n.Description -match 'Virtual|vEthernet|Hyper-V|VMware|VirtualBox|WSL|TAP|Tailscale|ZeroTier|Npcap|WFP'
            try {
                $gw = $n.GetIPProperties().GatewayAddresses | Where-Object { 
                    $_.Address.ToString() -ne '0.0.0.0' -and $_.Address.ToString() -ne '::' 
                }
                if ($gw -and -not $isVirtual) {
                    # Optimal: active physical adapter with an active gateway
                    return @($n)
                }
                if ($gw) {
                    $candidates += @{ Iface = $n; Priority = 2 }
                } elseif (-not $isVirtual) {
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
    foreach ($n in $interfaces) {
        try {
            $s = $n.GetIPStatistics()
            $rx += $s.BytesReceived
            $tx += $s.BytesSent
        } catch {
            try {
                $s = $n.GetIPv4Statistics()
                $rx += $s.BytesReceived
                $tx += $s.BytesSent
            } catch { }
        }
    }
    return @($rx, $tx)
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
    if ($deltaRx -le 0 -and $deltaTx -le 0) { return }

    $todayNow = [DateTime]::Now.ToString('yyyy-MM-dd')
    $monthNow = [DateTime]::Now.ToString('yyyy-MM')

    # Rollover Daily if day rolled over
    if ($script:Config.DailyUsageDate -ne $todayNow) {
        $script:Config.DailyUsageDate  = $todayNow
        $script:Config.DailyRxBytes    = 0L
        $script:Config.DailyTxBytes    = 0L
        if ($script:Config.DataCapPeriod -eq 'Daily') {
            $script:alertWarnTriggered     = $false
            $script:alertExceededTriggered = $false
        }
    }

    # Rollover Monthly if month rolled over
    if ($script:Config.MonthlyUsageMonth -ne $monthNow) {
        $script:Config.MonthlyUsageMonth = $monthNow
        $script:Config.MonthlyRxBytes    = 0L
        $script:Config.MonthlyTxBytes    = 0L
        if ($script:Config.DataCapPeriod -ne 'Daily') {
            $script:alertWarnTriggered     = $false
            $script:alertExceededTriggered = $false
        }
    }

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

$timer = New-Object System.Windows.Threading.DispatcherTimer
$timer.Interval = [TimeSpan]::FromMilliseconds($script:Config.IntervalMs)

$timer.Add_Tick({
    $now = Get-NetworkTotals
    $elapsedSec = $script:stopwatch.Elapsed.TotalSeconds
    $script:stopwatch.Restart()

    if ($elapsedSec -le 0) { $elapsedSec = 1.0 }

    # Compute delta bytes transferred in this interval
    $deltaRx = [Math]::Max(0L, ($now[0] - $script:prevTotals[0]))
    $deltaTx = [Math]::Max(0L, ($now[1] - $script:prevTotals[1]))
    $script:sessionRxBytes += $deltaRx
    $script:sessionTxBytes += $deltaTx
    $script:appWindowRx    += $deltaRx
    $script:appWindowTx    += $deltaTx

    Update-DataUsage $deltaRx $deltaTx

    $dRx = [Math]::Max(0, $deltaRx / $elapsedSec)
    $dTx = [Math]::Max(0, $deltaTx / $elapsedSec)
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

    # Check Top Consumer, Internet Health & Per-App Usage async background results
    Check-TopConsumerSample
    Check-HealthMonitorSample
    Check-AppUsageSnapshot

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
