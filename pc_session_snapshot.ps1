<#
.SYNOPSIS
    Save the open apps, window positions, folders and files on a Windows PC,
    and restore them after a planned restart.

.DESCRIPTION
    save     Record every visible app window (program, position, size,
             minimized/maximized, stacking order), every open File Explorer
             folder, and the files open in each app where they can be found.
    restore  Relaunch what is not already running, reopen files and folders,
             and move each window back where it was.
    list     Show the saved snapshots.
    show     Show what a snapshot contains.

    Snapshots are JSON files in Documents\PCSnapshots unless -SnapshotDir is given.

.EXAMPLE
    .\pc_session_snapshot.ps1 save -RestoreAtNextLogon
    Save now and restore automatically, once, the next time you sign in.

.EXAMPLE
    .\pc_session_snapshot.ps1 restore -WhatIf
    Show what restoring the newest snapshot would launch, without doing it.
#>
param(
    [Parameter(Position = 0)]
    [ValidateSet('save', 'restore', 'list', 'show')]
    [string]$Command,

    [Parameter(Position = 1)]
    [string]$Target,

    [string]$Name,
    [string]$SnapshotDir,
    [switch]$RestoreAtNextLogon,
    [int]$TimeoutSeconds = 45,
    [string[]]$Exclude = @(),
    [switch]$WhatIf
)

Set-StrictMode -Version 2.0

$script:SchemaVersion = 1
$script:ScriptPath = $MyInvocation.MyCommand.Path
$script:ScriptBaseName = 'pc_session_snapshot'
if ($script:ScriptPath) { $script:ScriptBaseName = [IO.Path]::GetFileNameWithoutExtension($script:ScriptPath) }

# ---------------------------------------------------------------------------
# Snapshot storage
# ---------------------------------------------------------------------------

function Get-DefaultSnapshotDir {
    $docs = [Environment]::GetFolderPath('MyDocuments')
    if (-not $docs) { $docs = $HOME }
    Join-Path $docs 'PCSnapshots'
}

function New-SnapshotFileName {
    param([datetime]$Time, [string]$Name)
    $stamp = $Time.ToString('yyyy-MM-dd_HHmmss')
    if ($Name) {
        $clean = ($Name -replace '[^A-Za-z0-9_-]', '-').Trim('-')
        if ($clean) { return "$stamp-$clean.json" }
    }
    "$stamp.json"
}

function Write-Snapshot {
    param([Parameter(Mandatory)][object]$Snapshot, [Parameter(Mandatory)][string]$Path)
    $dir = Split-Path -Parent $Path
    if ($dir -and -not (Test-Path -LiteralPath $dir)) {
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
    }
    $json = $Snapshot | ConvertTo-Json -Depth 8
    [IO.File]::WriteAllText($Path, $json, (New-Object System.Text.UTF8Encoding($false)))
}

function Read-Snapshot {
    param([Parameter(Mandatory)][string]$Path)
    $raw = [IO.File]::ReadAllText((Resolve-Path -LiteralPath $Path).ProviderPath)
    $snap = $raw | ConvertFrom-Json
    $version = $null
    if ($snap.PSObject.Properties['SchemaVersion']) { $version = $snap.SchemaVersion }
    if ($version -ne $script:SchemaVersion) {
        throw "Unsupported snapshot SchemaVersion '$version' in $Path (expected $script:SchemaVersion)."
    }
    foreach ($prop in 'Windows', 'Monitors') {
        if ($snap.PSObject.Properties[$prop]) { $snap.$prop = ConvertFrom-JsonArray $snap.$prop }
    }
    foreach ($w in @($snap.Windows)) {
        if ($w.PSObject.Properties['Files']) {
            $w.Files = @((ConvertFrom-JsonArray $w.Files) | Where-Object { $_ })
        }
    }
    $snap
}

function ConvertFrom-JsonArray {
    # Windows PowerShell 5.1 can write a list as {"value":[...],"Count":n}; ConvertFrom-Json can
    # also turn a one-item list into a scalar or an empty one into $null. Always return an array.
    param($Value)
    if ($null -eq $Value) { return , @() }
    if ($Value -is [System.Management.Automation.PSCustomObject]) {
        $names = @($Value.PSObject.Properties | ForEach-Object { $_.Name })
        if ($names.Count -eq 2 -and $names -contains 'value' -and $names -contains 'Count') {
            return , @($Value.value)
        }
    }
    , @($Value)
}

function Get-SnapshotFile {
    param([string]$Dir, [string]$Target)
    if (-not $Target) {
        $newest = $null
        if (Test-Path -LiteralPath $Dir) {
            $newest = Get-ChildItem -LiteralPath $Dir -Filter '*.json' -File |
                Sort-Object LastWriteTime -Descending | Select-Object -First 1
        }
        if (-not $newest) { throw "No snapshots found in $Dir" }
        return $newest.FullName
    }
    foreach ($candidate in @($Target, [IO.Path]::Combine($Dir, $Target), [IO.Path]::Combine($Dir, "$Target.json"))) {
        if (Test-Path -LiteralPath $candidate -PathType Leaf) {
            return (Resolve-Path -LiteralPath $candidate).ProviderPath
        }
    }
    if (Test-Path -LiteralPath $Dir) {
        # A name given with -Name when saving, e.g. "demo" for 2026-12-15_100000-demo.json
        $named = Get-ChildItem -LiteralPath $Dir -Filter "*-$Target.json" -File |
            Sort-Object LastWriteTime -Descending | Select-Object -First 1
        if ($named) { return $named.FullName }
    }
    throw "Snapshot not found: $Target"
}

function Format-SnapshotTime {
    param($Value)
    if ($Value -is [datetime]) { return $Value.ToString('yyyy-MM-dd HH:mm') }
    $parsed = [datetime]::MinValue
    if ([datetime]::TryParse([string]$Value, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::None, [ref]$parsed)) {
        return $parsed.ToString('yyyy-MM-dd HH:mm')
    }
    [string]$Value
}

function Format-Rect {
    param($Rect)
    if (-not $Rect) { return '' }
    '{0},{1} {2}x{3}' -f $Rect.Left, $Rect.Top, ($Rect.Right - $Rect.Left), ($Rect.Bottom - $Rect.Top)
}

function Show-SnapshotList {
    param([string]$Dir)
    $files = @()
    if (Test-Path -LiteralPath $Dir) {
        $files = @(Get-ChildItem -LiteralPath $Dir -Filter '*.json' -File | Sort-Object LastWriteTime -Descending)
    }
    if ($files.Count -eq 0) {
        Write-Host "No snapshots in $Dir yet. Run: pc_session_snapshot.ps1 save"
        return
    }
    $rows = foreach ($f in $files) {
        try {
            $s = Read-Snapshot -Path $f.FullName
            [pscustomobject]@{ Snapshot = $f.BaseName; Created = (Format-SnapshotTime $s.CreatedAt); Windows = @($s.Windows).Count }
        } catch {
            [pscustomobject]@{ Snapshot = $f.BaseName; Created = '(unreadable)'; Windows = '' }
        }
    }
    $rows | Format-Table -AutoSize | Out-String -Width 200 | Write-Host
}

function Show-Snapshot {
    param([string]$Path)
    $snap = Read-Snapshot -Path $Path
    $state = @{ 1 = 'normal'; 2 = 'minimized'; 3 = 'maximized' }
    Write-Host "Snapshot: $Path"
    Write-Host "Created:  $(Format-SnapshotTime $snap.CreatedAt) on $($snap.ComputerName)"
    Write-Host ''
    foreach ($w in @($snap.Windows) | Sort-Object ZOrder) {
        $showState = $state[[int]$w.ShowCmd]
        if (-not $showState) { $showState = 'normal' }
        Write-Host ('{0,-22} {1,-9} {2,-20} {3}' -f $w.ProcessName, $showState, (Format-Rect $w.NormalRect), $w.Title)
        if ($w.FolderPath) { Write-Host "    folder: $($w.FolderPath)" }
        foreach ($f in @($w.Files)) { Write-Host "    file:   $f" }
    }
}

# ---------------------------------------------------------------------------
# Command-line and window-title parsing
# ---------------------------------------------------------------------------

function Split-CommandLine {
    param([string]$CommandLine)
    $tokens = New-Object System.Collections.Generic.List[string]
    if (-not $CommandLine) { return @() }
    $current = New-Object System.Text.StringBuilder
    $inQuotes = $false
    $hasToken = $false
    foreach ($ch in $CommandLine.ToCharArray()) {
        if ($ch -eq '"') { $inQuotes = -not $inQuotes; $hasToken = $true; continue }
        if (-not $inQuotes -and [char]::IsWhiteSpace($ch)) {
            if ($hasToken) { $tokens.Add($current.ToString()); [void]$current.Clear(); $hasToken = $false }
            continue
        }
        [void]$current.Append($ch); $hasToken = $true
    }
    if ($hasToken) { $tokens.Add($current.ToString()) }
    $tokens.ToArray()
}

function Get-FileArgFromCommandLine {
    param(
        [string]$CommandLine,
        [scriptblock]$Exists = { param($p) Test-Path -LiteralPath $p -PathType Leaf }
    )
    $found = $null
    $tokens = @(Split-CommandLine $CommandLine)
    foreach ($token in ($tokens | Select-Object -Skip 1)) {
        if ($token -match '^[-/]') { continue }
        if ($token -notmatch '^([A-Za-z]:\\|\\\\[^\\]+\\)') { continue }
        $ext = [IO.Path]::GetExtension($token)
        if (-not $ext -or $ext -in @('.exe', '.dll')) { continue }
        if (& $Exists $token) { $found = $token }
    }
    $found
}

function Find-FileInTitle {
    param([string]$Title, [hashtable]$RecentMap)
    if (-not $Title -or -not $RecentMap) { return $null }
    $best = $null
    foreach ($name in $RecentMap.Keys) {
        if ($best -and $name.Length -le $best.Length) { continue }
        $pattern = '(?<![\w.])' + [regex]::Escape($name) + '(?![\w.])'
        if ([regex]::IsMatch($Title, $pattern, 'IgnoreCase')) { $best = $name }
    }
    if ($best) { return $RecentMap[$best] }
    $null
}

function Get-ArgumentString {
    param([string]$CommandLine)
    if (-not $CommandLine) { return '' }
    $s = $CommandLine.TrimStart()
    if ($s.StartsWith('"')) {
        $end = $s.IndexOf('"', 1)
        if ($end -lt 0) { return '' }
        $rest = $s.Substring($end + 1)
    } else {
        $m = [regex]::Match($s, '^\S+')
        $rest = $s.Substring($m.Length)
    }
    $rest.Trim()
}

# ---------------------------------------------------------------------------
# Win32 interop (C# 5 so it compiles in Windows PowerShell 5.1 too)
# ---------------------------------------------------------------------------

if (-not ('PcSnap.Native' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Text;

namespace PcSnap {
    [StructLayout(LayoutKind.Sequential)]
    public struct RECT { public int Left; public int Top; public int Right; public int Bottom; }

    [StructLayout(LayoutKind.Sequential)]
    public struct POINT { public int X; public int Y; }

    [StructLayout(LayoutKind.Sequential)]
    public struct WINDOWPLACEMENT {
        public int length; public int flags; public int showCmd;
        public POINT ptMinPosition; public POINT ptMaxPosition; public RECT rcNormalPosition;
    }

    public class MonitorInfo { public RECT Bounds; public RECT WorkArea; public bool Primary; }

    [StructLayout(LayoutKind.Sequential, Pack = 4)]
    public struct PROPERTYKEY { public Guid fmtid; public uint pid; }

    [StructLayout(LayoutKind.Sequential)]
    public struct PROPVARIANT {
        public ushort vt; public ushort r1; public ushort r2; public ushort r3;
        public IntPtr p; public IntPtr p2;
    }

    [ComImport, Guid("886D8EEB-8CF2-4446-8D02-CDBA1DBDCF99"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    public interface IPropertyStore {
        [PreserveSig] int GetCount(out uint count);
        [PreserveSig] int GetAt(uint index, out PROPERTYKEY key);
        [PreserveSig] int GetValue(ref PROPERTYKEY key, out PROPVARIANT value);
        [PreserveSig] int SetValue(ref PROPERTYKEY key, ref PROPVARIANT value);
        [PreserveSig] int Commit();
    }

    public static class Native {
        delegate bool EnumWindowsProc(IntPtr hWnd, IntPtr lParam);
        delegate bool MonitorEnumProc(IntPtr hMonitor, IntPtr hdc, IntPtr rect, IntPtr data);

        [StructLayout(LayoutKind.Sequential)]
        struct MONITORINFO { public int cbSize; public RECT rcMonitor; public RECT rcWork; public uint dwFlags; }

        [DllImport("user32.dll")] static extern bool EnumWindows(EnumWindowsProc cb, IntPtr lParam);
        [DllImport("user32.dll")] static extern bool EnumChildWindows(IntPtr parent, EnumWindowsProc cb, IntPtr lParam);
        [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetWindowText(IntPtr h, StringBuilder sb, int max);
        [DllImport("user32.dll")] static extern int GetWindowTextLength(IntPtr h);
        [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetClassName(IntPtr h, StringBuilder sb, int max);
        [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
        [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr h);
        [DllImport("user32.dll")] static extern IntPtr GetWindow(IntPtr h, uint cmd);
        [DllImport("user32.dll", EntryPoint = "GetWindowLongW")] static extern int GetWindowLong(IntPtr h, int index);
        [DllImport("user32.dll")] static extern bool GetWindowPlacement(IntPtr h, ref WINDOWPLACEMENT wp);
        [DllImport("user32.dll")] static extern bool SetWindowPlacement(IntPtr h, ref WINDOWPLACEMENT wp);
        [DllImport("user32.dll")] static extern bool SetWindowPos(IntPtr h, IntPtr after, int x, int y, int cx, int cy, uint flags);
        [DllImport("user32.dll")] static extern bool EnumDisplayMonitors(IntPtr hdc, IntPtr clip, MonitorEnumProc cb, IntPtr data);
        [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern bool GetMonitorInfo(IntPtr hMonitor, ref MONITORINFO mi);
        [DllImport("user32.dll")] static extern IntPtr SetThreadDpiAwarenessContext(IntPtr context);
        [DllImport("dwmapi.dll")] static extern int DwmGetWindowAttribute(IntPtr h, int attr, out int value, int size);
        [DllImport("kernel32.dll")] static extern IntPtr OpenProcess(uint access, bool inherit, uint pid);
        [DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr h);
        [DllImport("kernel32.dll", CharSet = CharSet.Unicode)] static extern bool QueryFullProcessImageName(IntPtr h, int flags, StringBuilder sb, ref int size);
        [DllImport("kernel32.dll", CharSet = CharSet.Unicode)] static extern int GetApplicationUserModelId(IntPtr h, ref int length, StringBuilder sb);
        [DllImport("shell32.dll")] static extern int SHGetPropertyStoreForWindow(IntPtr h, ref Guid iid, [MarshalAs(UnmanagedType.Interface)] out IPropertyStore store);
        [DllImport("ole32.dll")] static extern int PropVariantClear(ref PROPVARIANT pv);
        [DllImport("ole32.dll", CharSet = CharSet.Unicode)] static extern int CLSIDFromProgID(string progId, out Guid clsid);
        [DllImport("oleaut32.dll")] static extern int GetActiveObject(ref Guid clsid, IntPtr reserved, [MarshalAs(UnmanagedType.IUnknown)] out object obj);

        const uint GW_OWNER = 4;
        const int GWL_EXSTYLE = -20;
        const int WS_EX_TOOLWINDOW = 0x80;
        const int DWMWA_CLOAKED = 14;
        const uint PROCESS_QUERY_LIMITED_INFORMATION = 0x1000;
        const uint SWP_NOSIZE = 0x1, SWP_NOMOVE = 0x2, SWP_NOACTIVATE = 0x10;

        public static List<IntPtr> GetTopLevelWindows() {
            List<IntPtr> list = new List<IntPtr>();
            EnumWindows(delegate (IntPtr h, IntPtr l) { list.Add(h); return true; }, IntPtr.Zero);
            return list;
        }

        public static string GetTitle(IntPtr h) {
            int len = GetWindowTextLength(h);
            if (len <= 0) return "";
            StringBuilder sb = new StringBuilder(len + 1);
            GetWindowText(h, sb, sb.Capacity);
            return sb.ToString();
        }

        public static string GetClass(IntPtr h) {
            StringBuilder sb = new StringBuilder(256);
            GetClassName(h, sb, sb.Capacity);
            return sb.ToString();
        }

        public static int GetPid(IntPtr h) { uint pid; GetWindowThreadProcessId(h, out pid); return (int)pid; }
        public static bool IsVisible(IntPtr h) { return IsWindowVisible(h); }
        public static IntPtr GetOwner(IntPtr h) { return GetWindow(h, GW_OWNER); }
        public static bool IsToolWindow(IntPtr h) { return (GetWindowLong(h, GWL_EXSTYLE) & WS_EX_TOOLWINDOW) != 0; }

        public static bool IsCloaked(IntPtr h) {
            int cloaked = 0;
            try { if (DwmGetWindowAttribute(h, DWMWA_CLOAKED, out cloaked, 4) != 0) return false; }
            catch (DllNotFoundException) { return false; }
            return cloaked != 0;
        }

        public static WINDOWPLACEMENT GetPlacement(IntPtr h) {
            WINDOWPLACEMENT wp = new WINDOWPLACEMENT();
            wp.length = Marshal.SizeOf(typeof(WINDOWPLACEMENT));
            GetWindowPlacement(h, ref wp);
            return wp;
        }

        public static bool SetPlacement(IntPtr h, int showCmd, RECT normal) {
            WINDOWPLACEMENT wp = GetPlacement(h);
            wp.flags = 0;
            wp.showCmd = showCmd;
            wp.rcNormalPosition = normal;
            return SetWindowPlacement(h, ref wp);
        }

        public static void BringToTop(IntPtr h) {
            SetWindowPos(h, IntPtr.Zero, 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE);
        }

        public static string GetProcessPath(int pid) {
            IntPtr hp = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, false, (uint)pid);
            if (hp == IntPtr.Zero) return null;
            try {
                StringBuilder sb = new StringBuilder(1024);
                int size = sb.Capacity;
                return QueryFullProcessImageName(hp, 0, sb, ref size) ? sb.ToString() : null;
            } finally { CloseHandle(hp); }
        }

        public static string GetAppUserModelId(int pid) {
            IntPtr hp = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, false, (uint)pid);
            if (hp == IntPtr.Zero) return null;
            try {
                int len = 1024;
                StringBuilder sb = new StringBuilder(len);
                if (GetApplicationUserModelId(hp, ref len, sb) != 0) return null;
                string id = sb.ToString();
                return id.Length > 0 ? id : null;
            } catch (EntryPointNotFoundException) { return null; }
            finally { CloseHandle(hp); }
        }

        // The AppUserModelID a window advertises to the shell (used for Store app frames).
        public static string GetWindowAppId(IntPtr h) {
            Guid iid = new Guid("886D8EEB-8CF2-4446-8D02-CDBA1DBDCF99");
            IPropertyStore store;
            if (SHGetPropertyStoreForWindow(h, ref iid, out store) != 0 || store == null) return null;
            try {
                PROPERTYKEY key = new PROPERTYKEY();
                key.fmtid = new Guid("9F4C2855-9F79-4B39-A8D0-E1D42DE1D5F3");
                key.pid = 5;
                PROPVARIANT pv;
                if (store.GetValue(ref key, out pv) != 0) return null;
                try {
                    if (pv.vt != 31 || pv.p == IntPtr.Zero) return null; // VT_LPWSTR
                    string id = Marshal.PtrToStringUni(pv.p);
                    return string.IsNullOrEmpty(id) ? null : id;
                } finally { PropVariantClear(ref pv); }
            } finally { Marshal.ReleaseComObject(store); }
        }

        // For an ApplicationFrameHost window: the process id of the Store app it hosts.
        public static int GetHostedAppPid(IntPtr frame) {
            int framePid = GetPid(frame);
            int found = 0;
            EnumChildWindows(frame, delegate (IntPtr c, IntPtr l) {
                if (GetClass(c) == "Windows.UI.Core.CoreWindow") {
                    int pid = GetPid(c);
                    if (pid != framePid) { found = pid; return false; }
                }
                return true;
            }, IntPtr.Zero);
            return found;
        }

        public static List<MonitorInfo> GetMonitors() {
            List<MonitorInfo> list = new List<MonitorInfo>();
            EnumDisplayMonitors(IntPtr.Zero, IntPtr.Zero, delegate (IntPtr hm, IntPtr hdc, IntPtr r, IntPtr d) {
                MONITORINFO mi = new MONITORINFO();
                mi.cbSize = Marshal.SizeOf(typeof(MONITORINFO));
                if (GetMonitorInfo(hm, ref mi)) {
                    MonitorInfo m = new MonitorInfo();
                    m.Bounds = mi.rcMonitor; m.WorkArea = mi.rcWork; m.Primary = (mi.dwFlags & 1) != 0;
                    list.Add(m);
                }
                return true;
            }, IntPtr.Zero);
            return list;
        }

        public static void SetPerMonitorDpiAware() {
            try { SetThreadDpiAwarenessContext(new IntPtr(-4)); } catch (EntryPointNotFoundException) { }
        }

        public static object GetActiveComObject(string progId) {
            Guid clsid;
            if (CLSIDFromProgID(progId, out clsid) != 0) return null;
            object obj;
            if (GetActiveObject(ref clsid, IntPtr.Zero, out obj) != 0) return null;
            return obj;
        }
    }
}
'@
}

# ---------------------------------------------------------------------------
# Capture
# ---------------------------------------------------------------------------

$script:ExcludedClasses = @('Progman', 'WorkerW', 'Shell_TrayWnd', 'Shell_SecondaryTrayWnd')
$script:ExcludedProcesses = @('ShellExperienceHost', 'StartMenuExperienceHost', 'SearchHost', 'SearchApp',
    'TextInputHost', 'LockApp')
$script:OfficeApps = @{ winword = 'Word.Application'; excel = 'Excel.Application'; powerpnt = 'PowerPoint.Application' }

function Test-IsWindows { [Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT }

function Assert-Windows {
    if (-not (Test-IsWindows)) { throw 'This command needs Windows.' }
}

function Get-NormalizedProcessName {
    param([string]$Name)
    if (-not $Name) { return '' }
    ($Name -replace '\.exe$', '').ToLowerInvariant()
}

function Test-WindowIncluded {
    param([object]$Window, [string[]]$Exclude)
    if (-not $Window.Title) { return $false }
    if ($script:ExcludedClasses -contains $Window.ClassName) { return $false }
    $proc = Get-NormalizedProcessName $Window.ProcessName
    foreach ($x in @($script:ExcludedProcesses) + @($Exclude)) {
        if ($x -and $proc -eq (Get-NormalizedProcessName $x)) { return $false }
    }
    if ($proc -eq 'applicationframehost' -and -not $Window.AppUserModelId) { return $false }
    # The console running this script: replaying it would run save/restore again.
    if ($Window.CommandLine -and $Window.CommandLine -match [regex]::Escape($script:ScriptBaseName)) { return $false }
    $true
}

function ConvertTo-RectObject {
    param($Rect)
    [pscustomobject]@{ Left = $Rect.Left; Top = $Rect.Top; Right = $Rect.Right; Bottom = $Rect.Bottom }
}

function Get-LiveWindows {
    param([string[]]$Exclude = @())
    $procInfo = @{}
    foreach ($p in @(Get-CimInstance Win32_Process -Property ProcessId, Name, ExecutablePath, CommandLine -ErrorAction SilentlyContinue)) {
        $procInfo[[int]$p.ProcessId] = $p
    }
    $result = New-Object System.Collections.Generic.List[object]
    $z = 0
    foreach ($h in [PcSnap.Native]::GetTopLevelWindows()) {
        if (-not [PcSnap.Native]::IsVisible($h)) { continue }
        if ([PcSnap.Native]::IsCloaked($h)) { continue }
        if ([PcSnap.Native]::IsToolWindow($h)) { continue }
        if ([PcSnap.Native]::GetOwner($h) -ne [IntPtr]::Zero) { continue }

        $procId = [PcSnap.Native]::GetPid($h)
        $info = $procInfo[$procId]
        $procName = if ($info) { Get-NormalizedProcessName $info.Name } else { '' }
        $exePath = if ($info -and $info.ExecutablePath) { $info.ExecutablePath } else { [PcSnap.Native]::GetProcessPath($procId) }
        $cmdLine = if ($info) { $info.CommandLine } else { $null }
        if (-not $procName -and $exePath) { $procName = Get-NormalizedProcessName ([IO.Path]::GetFileName($exePath)) }

        $aumid = $null
        if ($procName -eq 'applicationframehost') {
            $aumid = [PcSnap.Native]::GetWindowAppId($h)
            $hosted = [PcSnap.Native]::GetHostedAppPid($h)
            if (-not $aumid -and $hosted) { $aumid = [PcSnap.Native]::GetAppUserModelId($hosted) }
            $exePath = $null; $cmdLine = $null
            if ($hosted) { $exePath = [PcSnap.Native]::GetProcessPath($hosted) }
        } else {
            $aumid = [PcSnap.Native]::GetAppUserModelId($procId)
        }

        $wp = [PcSnap.Native]::GetPlacement($h)
        $window = [pscustomobject]@{
            ZOrder         = $z
            Hwnd           = $h.ToInt64()
            Title          = [PcSnap.Native]::GetTitle($h)
            ClassName      = [PcSnap.Native]::GetClass($h)
            ProcessId      = $procId
            ProcessName    = $procName
            ExePath        = $exePath
            CommandLine    = $cmdLine
            AppUserModelId = $aumid
            FolderPath     = $null
            Files          = @()
            ShowCmd        = [int]$wp.showCmd
            NormalRect     = ConvertTo-RectObject $wp.rcNormalPosition
        }
        if (-not (Test-WindowIncluded $window $Exclude)) { continue }
        $result.Add($window)
        $z++
    }
    $result.ToArray()
}

function Get-ExplorerFolders {
    $map = @{}
    try { $shell = New-Object -ComObject Shell.Application } catch { return $map }
    foreach ($w in @($shell.Windows())) {
        try {
            if ($w.FullName -notmatch '(?i)\\explorer\.exe$') { continue }
            $path = $w.Document.Folder.Self.Path
            if (-not $path) { continue }
            $key = [int64]$w.HWND
            if (-not $map.ContainsKey($key)) { $map[$key] = New-Object System.Collections.Generic.List[string] }
            $map[$key].Add($path)
        } catch { }
    }
    $map
}

function Get-OfficeDocuments {
    $result = @{}
    foreach ($exe in $script:OfficeApps.Keys) {
        if (-not (Get-Process -Name $exe -ErrorAction SilentlyContinue)) { continue }
        try {
            $app = [PcSnap.Native]::GetActiveComObject($script:OfficeApps[$exe])
            if (-not $app) { continue }
            $docs = switch ($exe) {
                'winword' { $app.Documents }
                'excel' { $app.Workbooks }
                'powerpnt' { $app.Presentations }
            }
            $paths = @(foreach ($d in $docs) {
                $full = $d.FullName
                if ($full -match '^([A-Za-z]:\\|\\\\|https?://)') { $full }
            })
            if ($paths.Count) { $result[$exe] = $paths }
        } catch { }
    }
    $result
}

function Get-RecentFileMap {
    $map = @{}
    $recent = [Environment]::GetFolderPath('Recent')
    if (-not $recent -or -not (Test-Path -LiteralPath $recent)) { return $map }
    try { $wsh = New-Object -ComObject WScript.Shell } catch { return $map }
    $links = Get-ChildItem -LiteralPath $recent -Filter '*.lnk' -File -ErrorAction SilentlyContinue |
        Sort-Object LastWriteTime | Select-Object -Last 300
    # Oldest first, so the most recent file with a given name wins.
    foreach ($lnk in @($links)) {
        try {
            $target = $wsh.CreateShortcut($lnk.FullName).TargetPath
            if ($target -and (Test-Path -LiteralPath $target -PathType Leaf)) {
                $map[[IO.Path]::GetFileName($target)] = $target
            }
        } catch { }
    }
    $map
}

function Get-WindowFiles {
    param([object]$Window, [hashtable]$RecentMap, [hashtable]$OfficeDocs)
    $proc = Get-NormalizedProcessName $Window.ProcessName
    if ($OfficeDocs.ContainsKey($proc)) {
        $docMap = @{}
        foreach ($d in $OfficeDocs[$proc]) { $docMap[[IO.Path]::GetFileName($d)] = $d }
        $f = Find-FileInTitle $Window.Title $docMap
        if ($f) { return @($f) }
        return @()
    }
    $f = $null
    # Browser tab titles name web pages, not local files.
    if ($script:Browsers -notcontains $proc) { $f = Find-FileInTitle $Window.Title $RecentMap }
    if (-not $f) { $f = Get-FileArgFromCommandLine $Window.CommandLine }
    if ($f) { return @($f) }
    @()
}

function Get-RunOnceCommand {
    param([string]$SnapshotPath)
    'powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "{0}" restore "{1}"' -f $script:ScriptPath, $SnapshotPath
}

function Save-Snapshot {
    param([string]$Dir, [string]$Name, [switch]$RestoreAtNextLogon, [string[]]$Exclude = @())
    Assert-Windows
    [PcSnap.Native]::SetPerMonitorDpiAware()

    $live = @(Get-LiveWindows -Exclude $Exclude)
    $folders = Get-ExplorerFolders
    $office = Get-OfficeDocuments
    $recent = Get-RecentFileMap

    $windows = New-Object System.Collections.Generic.List[object]
    foreach ($w in $live) {
        $paths = $folders[[int64]$w.Hwnd]
        if ($paths -and $paths.Count) {
            $w.FolderPath = $paths[0]
            $windows.Add($w)
            # Extra File Explorer tabs come back as their own windows at the same spot.
            foreach ($extra in @($paths | Select-Object -Skip 1)) {
                $copy = $w.PSObject.Copy()
                $copy.FolderPath = $extra
                $windows.Add($copy)
            }
            continue
        }
        $w.Files = @(Get-WindowFiles -Window $w -RecentMap $recent -OfficeDocs $office)
        $windows.Add($w)
    }

    # Office documents not matched to any window title still get reopened.
    foreach ($exe in $office.Keys) {
        $owner = $windows | Where-Object { (Get-NormalizedProcessName $_.ProcessName) -eq $exe } | Select-Object -First 1
        if (-not $owner) { continue }
        $claimed = @($windows | ForEach-Object { $_.Files })
        $missing = @($office[$exe] | Where-Object { $claimed -notcontains $_ })
        if ($missing.Count) { $owner.Files = @($owner.Files) + $missing }
    }

    $saved = foreach ($w in $windows) { $w | Select-Object * -ExcludeProperty Hwnd }
    $snapshot = [pscustomobject]@{
        SchemaVersion = $script:SchemaVersion
        CreatedAt     = (Get-Date).ToString('s')
        ComputerName  = $env:COMPUTERNAME
        Monitors      = @(foreach ($m in [PcSnap.Native]::GetMonitors()) {
            [pscustomobject]@{ Primary = $m.Primary; Bounds = (ConvertTo-RectObject $m.Bounds); WorkArea = (ConvertTo-RectObject $m.WorkArea) }
        })
        Windows       = @($saved)
    }

    if (-not $Dir) { $Dir = Get-DefaultSnapshotDir }
    $path = Join-Path $Dir (New-SnapshotFileName (Get-Date) $Name)
    Write-Snapshot -Snapshot $snapshot -Path $path

    $folderCount = @($windows | Where-Object { $_.FolderPath }).Count
    $fileCount = @($windows | ForEach-Object { $_.Files } | Where-Object { $_ }).Count
    Write-Host "Saved $($windows.Count) windows ($folderCount folders, $fileCount files) to $path"

    if ($RestoreAtNextLogon) {
        $cmd = Get-RunOnceCommand -SnapshotPath $path
        if ($cmd.Length -gt 260) {
            Write-Warning 'The restore command is longer than Windows allows for a one-time startup entry; move the script or snapshot folder to a shorter path.'
        } else {
            $key = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\RunOnce'
            if (-not (Test-Path $key)) { New-Item -Path $key -Force | Out-Null }
            Set-ItemProperty -Path $key -Name 'PCSessionSnapshotRestore' -Value $cmd
            Write-Host 'This snapshot will be restored automatically the next time you sign in.'
        }
    }
    $path
}

# ---------------------------------------------------------------------------
# Restore planning, matching and geometry
# ---------------------------------------------------------------------------

$script:ChromiumBrowsers = @('chrome', 'msedge', 'brave', 'vivaldi')
$script:Browsers = $script:ChromiumBrowsers + @('firefox', 'opera', 'iexplore')
$script:UnreadableReason = 'Program path unreadable (elevated or protected process)'

function Get-WindowMatchKey {
    param([object]$Window)
    if ($Window.AppUserModelId) { return 'aumid:' + $Window.AppUserModelId.ToLowerInvariant() }
    if ($Window.FolderPath) { return 'folder:' + $Window.FolderPath.ToLowerInvariant() }
    if ($Window.ExePath) { return 'exe:' + $Window.ExePath.ToLowerInvariant() }
    $null
}

function New-LaunchItem {
    param([string]$Kind, [string]$FilePath, [string]$Arguments, [string]$Key)
    [pscustomobject]@{
        Kind        = $Kind
        FilePath    = $FilePath
        Arguments   = $Arguments
        Key         = $Key
        Description = ("$FilePath $Arguments").Trim()
    }
}

function Get-LaunchPlan {
    param(
        [object[]]$Windows,
        [string[]]$RunningExePaths = @(),
        [string[]]$RunningAumids = @(),
        [string[]]$OpenFolders = @()
    )
    $lower = { param($list) @($list | Where-Object { $_ } | ForEach-Object { $_.ToLowerInvariant() }) }
    $runningExes = & $lower $RunningExePaths
    $runningApps = & $lower $RunningAumids
    $openFolders = & $lower $OpenFolders

    $seen = @{}
    $launches = New-Object System.Collections.Generic.List[object]
    $skipped = New-Object System.Collections.Generic.List[object]

    foreach ($w in @($Windows | Sort-Object ZOrder -Descending)) {
        if ($w.FolderPath) {
            $key = 'folder:' + $w.FolderPath.ToLowerInvariant()
            if ($seen.ContainsKey($key) -or $openFolders -contains $w.FolderPath.ToLowerInvariant()) { continue }
            $seen[$key] = $true
            $launches.Add((New-LaunchItem 'Folder' 'explorer.exe' ('"{0}"' -f $w.FolderPath) $key))
            continue
        }
        $files = @($w.Files | Where-Object { $_ })
        if ($files.Count -and ($w.AppUserModelId -or -not $w.ExePath)) {
            # Store apps can't be started by path; let Windows open each file with its default app.
            foreach ($f in $files) {
                $key = 'file:|' + $f.ToLowerInvariant()
                if ($seen.ContainsKey($key)) { continue }
                $seen[$key] = $true
                $launches.Add((New-LaunchItem 'File' $f '' $key))
            }
            continue
        }
        if ($w.AppUserModelId) {
            $key = 'aumid:' + $w.AppUserModelId.ToLowerInvariant()
            if ($seen.ContainsKey($key) -or $runningApps -contains $w.AppUserModelId.ToLowerInvariant()) { continue }
            $seen[$key] = $true
            $launches.Add((New-LaunchItem 'App' 'explorer.exe' ('shell:AppsFolder\' + $w.AppUserModelId) $key))
            continue
        }
        if (-not $w.ExePath) {
            $skipped.Add([pscustomobject]@{ Window = $w; Reason = $script:UnreadableReason })
            continue
        }
        if ($files.Count) {
            foreach ($f in $files) {
                $key = 'file:' + $w.ExePath.ToLowerInvariant() + '|' + $f.ToLowerInvariant()
                if ($seen.ContainsKey($key)) { continue }
                $seen[$key] = $true
                $launches.Add((New-LaunchItem 'File' $w.ExePath ('"{0}"' -f $f) $key))
            }
            continue
        }
        $key = 'exe:' + $w.ExePath.ToLowerInvariant()
        if ($seen.ContainsKey($key) -or $runningExes -contains $w.ExePath.ToLowerInvariant()) { continue }
        $seen[$key] = $true
        $arguments = Get-ArgumentString $w.CommandLine
        if ($script:ChromiumBrowsers -contains (Get-NormalizedProcessName $w.ProcessName)) {
            # The captured process may be a background one (--no-startup-window, Startup Boost):
            # keep only the profile and ask for a window with the last session.
            $kept = @(Split-CommandLine $w.CommandLine | Select-Object -Skip 1 |
                Where-Object { $_ -like '--profile-directory=*' } |
                ForEach-Object { '--profile-directory="{0}"' -f $_.Substring('--profile-directory='.Length) })
            $arguments = (@($kept) + '--restore-last-session') -join ' '
        }
        $launches.Add((New-LaunchItem 'Exe' $w.ExePath $arguments $key))
    }
    @{ Launches = $launches.ToArray(); Skipped = $skipped.ToArray() }
}

function Select-WindowMatches {
    param([object[]]$Saved, [object[]]$Live)
    $candidates = New-Object System.Collections.Generic.List[object]
    for ($s = 0; $s -lt @($Saved).Count; $s++) {
        $sw = $Saved[$s]
        $sKey = Get-WindowMatchKey $sw
        if (-not $sKey) { continue }
        for ($l = 0; $l -lt @($Live).Count; $l++) {
            $lw = $Live[$l]
            if ((Get-WindowMatchKey $lw) -ne $sKey) { continue }
            $score = 1
            if ($sw.Title -and $lw.Title) {
                if ($sw.Title -eq $lw.Title) { $score = 3 }
                elseif ($sw.Title.Contains($lw.Title) -or $lw.Title.Contains($sw.Title)) { $score = 2 }
            }
            $candidates.Add([pscustomobject]@{ S = $s; L = $l; Score = $score; Z = [int]$sw.ZOrder })
        }
    }
    $usedS = @{}; $usedL = @{}
    $pairs = New-Object System.Collections.Generic.List[object]
    foreach ($c in ($candidates | Sort-Object @{ Expression = 'Score'; Descending = $true }, @{ Expression = 'Z'; Descending = $false })) {
        if ($usedS.ContainsKey($c.S) -or $usedL.ContainsKey($c.L)) { continue }
        $usedS[$c.S] = $true; $usedL[$c.L] = $true
        $pairs.Add([pscustomobject]@{ Saved = $Saved[$c.S]; Live = $Live[$c.L] })
    }
    $pairs.ToArray()
}

function Resolve-TargetRect {
    param([object]$Rect, [object[]]$Monitors)
    $monitorList = @($Monitors | Where-Object { $_ })
    if (-not $monitorList.Count) { return $Rect }
    $cx = ($Rect.Left + $Rect.Right) / 2
    $cy = ($Rect.Top + $Rect.Bottom) / 2
    foreach ($m in $monitorList) {
        $b = $m.Bounds
        if ($cx -ge $b.Left -and $cx -lt $b.Right -and $cy -ge $b.Top -and $cy -lt $b.Bottom) { return $Rect }
    }
    $primary = $monitorList | Where-Object { $_.Primary } | Select-Object -First 1
    if (-not $primary) { $primary = $monitorList[0] }
    $wa = $primary.WorkArea
    $width = [Math]::Min($Rect.Right - $Rect.Left, ($wa.Right - $wa.Left) - 40)
    $height = [Math]::Min($Rect.Bottom - $Rect.Top, ($wa.Bottom - $wa.Top) - 40)
    $left = $wa.Left + 40
    $top = $wa.Top + 40
    [pscustomobject]@{ Left = $left; Top = $top; Right = $left + $width; Bottom = $top + $height }
}

# ---------------------------------------------------------------------------
# Restore
# ---------------------------------------------------------------------------

function Get-LiveWindowsWithFolders {
    param([string[]]$Exclude = @())
    $live = @(Get-LiveWindows -Exclude $Exclude)
    $folders = Get-ExplorerFolders
    foreach ($w in $live) {
        $paths = $folders[[int64]$w.Hwnd]
        if ($paths -and $paths.Count) { $w.FolderPath = $paths[0] }
    }
    @{ Windows = $live; Folders = @($folders.Values | ForEach-Object { $_ }) }
}

function Set-WindowFromSaved {
    param([object]$LiveWindow, [object]$SavedWindow, [object[]]$Monitors)
    $showCmds = @{ 1 = 4; 2 = 7; 3 = 3 }   # SW_SHOWNOACTIVATE, SW_SHOWMINNOACTIVE, SW_SHOWMAXIMIZED
    $show = $showCmds[[int]$SavedWindow.ShowCmd]
    if (-not $show) { $show = 4 }
    $target = Resolve-TargetRect $SavedWindow.NormalRect $Monitors
    $rect = New-Object PcSnap.RECT
    $rect.Left = [int]$target.Left; $rect.Top = [int]$target.Top
    $rect.Right = [int]$target.Right; $rect.Bottom = [int]$target.Bottom
    [void][PcSnap.Native]::SetPlacement([IntPtr][int64]$LiveWindow.Hwnd, $show, $rect)
}

function Get-VanishedPlacements {
    # Windows that were placed but have since closed, such as an app's splash screen.
    param([hashtable]$Placed, [int64[]]$LiveHwnds = @())
    @($Placed.Keys | Where-Object { $LiveHwnds -notcontains [int64]$_ })
}

function Restore-Snapshot {
    param([string]$Path, [int]$TimeoutSeconds = 45, [string[]]$Exclude = @(), [switch]$WhatIf)
    $snap = Read-Snapshot -Path $Path
    $saved = @($snap.Windows | Where-Object { Test-WindowIncluded $_ $Exclude })

    $runningExes = @(); $runningApps = @(); $openFolders = @()
    if (-not $WhatIf -or (Test-IsWindows)) {
        Assert-Windows
        [PcSnap.Native]::SetPerMonitorDpiAware()
        $state = Get-LiveWindowsWithFolders -Exclude $Exclude
        $runningExes = @($state.Windows | ForEach-Object { $_.ExePath } | Where-Object { $_ })
        $runningApps = @($state.Windows | ForEach-Object { $_.AppUserModelId } | Where-Object { $_ })
        $openFolders = @($state.Folders)
    }

    $plan = Get-LaunchPlan -Windows $saved -RunningExePaths $runningExes -RunningAumids $runningApps -OpenFolders $openFolders
    Write-Host "Restoring snapshot from $(Format-SnapshotTime $snap.CreatedAt) ($($saved.Count) windows)"
    foreach ($l in $plan.Launches) { Write-Host "  launch: $($l.Description)" }
    foreach ($s in $plan.Skipped) { Write-Host "  skip:   $($s.Window.Title) - $($s.Reason)" }
    if (-not @($plan.Launches).Count) { Write-Host '  (everything is already running)' }
    if ($WhatIf) {
        Write-Host 'WhatIf: nothing was launched or moved.'
        return
    }

    foreach ($l in $plan.Launches) {
        try {
            if ($l.Arguments) { Start-Process -FilePath $l.FilePath -ArgumentList $l.Arguments }
            else { Start-Process -FilePath $l.FilePath }
        } catch {
            Write-Warning "Could not start $($l.Description): $($_.Exception.Message)"
        }
        Start-Sleep -Milliseconds 300
    }

    $monitors = @(foreach ($m in [PcSnap.Native]::GetMonitors()) {
        [pscustomobject]@{ Primary = $m.Primary; Bounds = (ConvertTo-RectObject $m.Bounds); WorkArea = (ConvertTo-RectObject $m.WorkArea) }
    })
    $skippedSet = @($plan.Skipped | ForEach-Object { $_.Window })
    $pending = New-Object System.Collections.Generic.List[object]
    foreach ($w in $saved) { if ($skippedSet -notcontains $w) { $pending.Add($w) } }

    $placed = @{}      # hwnd -> @{ Saved; Live; At; Reapplied }
    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
    while ($true) {
        $live = @((Get-LiveWindowsWithFolders -Exclude $Exclude).Windows)
        foreach ($h in @(Get-VanishedPlacements -Placed $placed -LiveHwnds @($live | ForEach-Object { [int64]$_.Hwnd }))) {
            $pending.Add($placed[$h].Saved)
            $placed.Remove($h)
        }
        $free = @($live | Where-Object { -not $placed.ContainsKey([int64]$_.Hwnd) })
        foreach ($m in @(Select-WindowMatches -Saved $pending.ToArray() -Live $free)) {
            Set-WindowFromSaved -LiveWindow $m.Live -SavedWindow $m.Saved -Monitors $monitors
            $placed[[int64]$m.Live.Hwnd] = @{ Saved = $m.Saved; Live = $m.Live; At = Get-Date; Reapplied = $false }
            [void]$pending.Remove($m.Saved)
        }
        # Apps often resize themselves while starting up; put them back once more.
        foreach ($p in @($placed.Values)) {
            if (-not $p.Reapplied -and ((Get-Date) - $p.At).TotalSeconds -ge 2) {
                Set-WindowFromSaved -LiveWindow $p.Live -SavedWindow $p.Saved -Monitors $monitors
                $p.Reapplied = $true
            }
        }
        $allReapplied = -not @($placed.Values | Where-Object { -not $_.Reapplied }).Count
        if (($pending.Count -eq 0 -and $allReapplied) -or (Get-Date) -gt $deadline) { break }
        Start-Sleep -Seconds 1
    }

    # Stacking order: raise from the bottom up so the saved top window ends up on top.
    foreach ($p in @($placed.Values | Sort-Object { [int]$_.Saved.ZOrder } -Descending)) {
        if ([int]$p.Saved.ShowCmd -ne 2) { [PcSnap.Native]::BringToTop([IntPtr][int64]$p.Live.Hwnd) }
    }

    Write-Host "Restored $($placed.Count) of $($saved.Count) windows."
    foreach ($w in $pending) { Write-Host "  not found: $($w.ProcessName) - $($w.Title)" }
}

# ---------------------------------------------------------------------------
# Command-line entry point
# ---------------------------------------------------------------------------

function Invoke-Main {
    param([hashtable]$Params)
    $dir = $Params['SnapshotDir']
    if (-not $dir) { $dir = Get-DefaultSnapshotDir }
    switch ($Params['Command']) {
        'list' { Show-SnapshotList -Dir $dir }
        'show' { Show-Snapshot -Path (Get-SnapshotFile -Dir $dir -Target $Params['Target']) }
        'save' {
            [void](Save-Snapshot -Dir $dir -Name $Params['Name'] -RestoreAtNextLogon:([bool]$Params['RestoreAtNextLogon']) -Exclude @($Params['Exclude']))
        }
        'restore' {
            $file = Get-SnapshotFile -Dir $dir -Target $Params['Target']
            Restore-Snapshot -Path $file -TimeoutSeconds $Params['TimeoutSeconds'] -Exclude @($Params['Exclude']) -WhatIf:([bool]$Params['WhatIf'])
        }
        default {
            Get-Help $script:ScriptPath
        }
    }
}

if ($MyInvocation.InvocationName -ne '.') {
    try {
        Invoke-Main -Params @{
            Command = $Command; Target = $Target; Name = $Name; SnapshotDir = $SnapshotDir
            RestoreAtNextLogon = $RestoreAtNextLogon; TimeoutSeconds = $TimeoutSeconds
            Exclude = $Exclude; WhatIf = $WhatIf
        }
    } catch {
        Write-Host "Error: $($_.Exception.Message)" -ForegroundColor Red
        exit 1
    }
}
