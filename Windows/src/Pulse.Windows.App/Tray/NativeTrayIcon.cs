using System.Runtime.InteropServices;
using Microsoft.Win32;
using Pulse.Core.Localization;

namespace Pulse.Windows.App.Tray;

/// <summary>
/// Pure Win32 Shell_NotifyIconW system tray host (no WinForms dependency, zero WebView).
/// Uses a real hidden WS_POPUP top-level window so WM_SETTINGCHANGE, TaskbarCreated (Explorer restart),
/// and SetForegroundWindow + TrackPopupMenu + PostMessage(WM_NULL) dismissal all work reliably on Windows 11.
/// </summary>
public sealed class NativeTrayIcon : IDisposable
{
    private const int WmNull = 0x0000;
    private const int WmUser = 0x0400;
    private const int WmTrayIcon = WmUser + 42;
    private const int WmLButtonUp = 0x0202;
    private const int WmRButtonUp = 0x0205;
    private const int WmSettingChange = 0x001A;
    private const int WmDestroy = 0x0002;
    private const int WmCommand = 0x0111;

    private const uint WsPopup = 0x80000000;
    private const uint NimAdd = 0x00;
    private const uint NimModify = 0x01;
    private const uint NimDelete = 0x02;
    private const uint NifMessage = 0x01;
    private const uint NifIcon = 0x02;
    private const uint NifTip = 0x04;
    private const uint ImageIcon = 1;
    private const uint LrLoadFromFile = 0x0010;
    private const uint LrDefaultSize = 0x0040;
    private const int VkMenu = 0x12;

    private const int CmdOverview = 1001;
    private const int CmdQuotas = 1002;
    private const int CmdSessions = 1003;
    private const int CmdToggleMode = 1004;
    private const int CmdRefresh = 1005;
    private const int CmdToggleFloating = 1006;
    private const int CmdCheckUpdates = 1007;
    private const int CmdSettings = 1008;
    private const int CmdQuit = 1009;
    private const int CmdCodexAutoFollow = 1100;
    private const int CmdCodexAccountBase = 1101;
    private const int MaxCodexMenuAccounts = 20;
    private const uint MfPopup = 0x0010;
    private const uint MfChecked = 0x0008;
    private const uint MfSeparator = 0x0800;

    private readonly WndProcDelegate _wndProc;
    private readonly uint _taskbarCreatedMsg;
    private IntPtr _hwnd;
    private IntPtr _customIcon;
    private NOTIFYICONDATAW _nid;
    private bool _added;
    private readonly Action _onLeftClick;
    private readonly Action _onAltLeftClick;
    private readonly Action<string> _onMenuAction;
    private readonly Func<TrayMenuState> _menuState;
    private List<string> _menuCodexAccountIds = [];

    public sealed record TrayMenuState(
        bool ShowRemaining,
        bool FloatingEnabled,
        string? AvailableUpdate,
        IReadOnlyList<(string Id, string Label, bool IsPinned)> CodexAccounts,
        bool CodexAutoFollow);

    public NativeTrayIcon(
        Action onLeftClick,
        Action onAltLeftClick,
        Action<string> onMenuAction,
        Func<TrayMenuState> menuState)
    {
        _onLeftClick = onLeftClick;
        _onAltLeftClick = onAltLeftClick;
        _onMenuAction = onMenuAction;
        _menuState = menuState;
        _wndProc = WindowProc;
        _taskbarCreatedMsg = RegisterWindowMessageW("TaskbarCreated");
        CreateHiddenWindowAndIcon();
    }

    private void CreateHiddenWindowAndIcon()
    {
        var className = "PulseTrayHostWindow";
        var wc = new WNDCLASSEXW
        {
            cbSize = (uint)Marshal.SizeOf<WNDCLASSEXW>(),
            lpfnWndProc = Marshal.GetFunctionPointerForDelegate(_wndProc),
            hInstance = GetModuleHandleW(null),
            lpszClassName = className
        };
        RegisterClassExW(ref wc);

        // Real hidden top-level WS_POPUP window (NOT HWND_MESSAGE) so broadcast messages
        // (WM_SETTINGCHANGE, TaskbarCreated) and SetForegroundWindow work reliably.
        _hwnd = CreateWindowExW(0, className, "PulseTrayHost", WsPopup, 0, 0, 0, 0, IntPtr.Zero, IntPtr.Zero, wc.hInstance, IntPtr.Zero);

        _nid = new NOTIFYICONDATAW
        {
            cbSize = (uint)Marshal.SizeOf<NOTIFYICONDATAW>(),
            hWnd = _hwnd,
            uID = 1,
            uFlags = NifMessage | NifIcon | NifTip,
            uCallbackMessage = WmTrayIcon,
            hIcon = LoadTrayIcon(),
            szTip = "Pulse — AI 配额与 Token 监控",
            szInfo = "",
            szInfoTitle = ""
        };
        _added = Shell_NotifyIconW(NimAdd, ref _nid);
    }

    public void UpdateTooltip(string tip)
    {
        if (!_added || _hwnd == IntPtr.Zero) return;
        _nid.cbSize = (uint)Marshal.SizeOf<NOTIFYICONDATAW>();
        _nid.szTip = tip.Length > 127 ? tip[..127] : tip;
        _nid.uFlags = NifTip;
        Shell_NotifyIconW(NimModify, ref _nid);
    }

    private IntPtr LoadTrayIcon()
    {
        var icoPath = Path.Combine(AppContext.BaseDirectory, "Assets", "Pulse.ico");
        if (File.Exists(icoPath))
        {
            var h = LoadImageW(IntPtr.Zero, icoPath, ImageIcon, 0, 0, LrLoadFromFile | LrDefaultSize);
            if (h != IntPtr.Zero)
            {
                if (_customIcon != IntPtr.Zero) DestroyIcon(_customIcon);
                _customIcon = h;
                return h;
            }
        }
        return LoadIconW(IntPtr.Zero, new IntPtr(32512)); // IDI_APPLICATION fallback
    }

    public static bool IsTaskbarLightTheme()
    {
        try
        {
            using var key = Registry.CurrentUser.OpenSubKey(@"Software\Microsoft\Windows\CurrentVersion\Themes\Personalize", false);
            var val = key?.GetValue("SystemUsesLightTheme");
            return val is int i && i == 1;
        }
        catch { return false; }
    }

    private IntPtr WindowProc(IntPtr hwnd, uint msg, IntPtr wParam, IntPtr lParam)
    {
        if (msg == WmTrayIcon)
        {
            var eventMsg = (int)(lParam.ToInt64() & 0xFFFF);
            if (eventMsg == WmLButtonUp)
            {
                if ((GetKeyState(VkMenu) & 0x8000) != 0) _onAltLeftClick();
                else _onLeftClick();
                return IntPtr.Zero;
            }
            if (eventMsg == WmRButtonUp)
            {
                ShowNativeContextMenu();
                return IntPtr.Zero;
            }
        }
        else if (_taskbarCreatedMsg != 0 && msg == _taskbarCreatedMsg)
        {
            // Explorer restarted — re-register tray icon automatically
            _nid.cbSize = (uint)Marshal.SizeOf<NOTIFYICONDATAW>();
            _nid.uFlags = NifMessage | NifIcon | NifTip;
            _nid.hIcon = LoadTrayIcon();
            _added = Shell_NotifyIconW(NimAdd, ref _nid);
            return IntPtr.Zero;
        }
        else if (msg == WmSettingChange)
        {
            if (_added)
            {
                _nid.cbSize = (uint)Marshal.SizeOf<NOTIFYICONDATAW>();
                _nid.hIcon = LoadTrayIcon();
                _nid.uFlags = NifIcon;
                Shell_NotifyIconW(NimModify, ref _nid);
            }
        }
        else if (msg == WmCommand)
        {
            var id = (int)(wParam.ToInt64() & 0xFFFF);
            switch (id)
            {
                case CmdOverview: _onMenuAction("overview"); break;
                case CmdQuotas: _onMenuAction("quotas"); break;
                case CmdSessions: _onMenuAction("sessions"); break;
                case CmdToggleMode: _onMenuAction("toggle_mode"); break;
                case CmdRefresh: _onMenuAction("refresh"); break;
                case CmdToggleFloating: _onMenuAction("toggle_floating"); break;
                case CmdCheckUpdates: _onMenuAction("updates"); break;
                case CmdSettings: _onMenuAction("settings"); break;
                case CmdQuit: _onMenuAction("quit"); break;
                case CmdCodexAutoFollow: _onMenuAction("codex_pin:"); break;
                default:
                    if (id >= CmdCodexAccountBase && id < CmdCodexAccountBase + _menuCodexAccountIds.Count)
                        _onMenuAction($"codex_pin:{_menuCodexAccountIds[id - CmdCodexAccountBase]}");
                    break;
            }
            return IntPtr.Zero;
        }
        else if (msg == WmDestroy)
        {
            return IntPtr.Zero;
        }
        return DefWindowProcW(hwnd, msg, wParam, lParam);
    }

    private void ShowNativeContextMenu()
    {
        var st = _menuState();
        _menuCodexAccountIds = st.CodexAccounts.Take(MaxCodexMenuAccounts).Select(a => a.Id).ToList();

        var menu = CreatePopupMenu();
        AppendMenuW(menu, 0, (UIntPtr)CmdOverview, $"{PulseLocalization.L("打开总览")}\tCtrl+0");
        AppendMenuW(menu, 0, (UIntPtr)CmdQuotas, PulseLocalization.L("实时配额"));
        AppendMenuW(menu, 0, (UIntPtr)CmdSessions, PulseLocalization.L("会话与项目"));

        if (st.CodexAccounts.Count > 0)
        {
            var sub = CreatePopupMenu();
            AppendMenuW(sub, st.CodexAutoFollow ? MfChecked : 0u, (UIntPtr)CmdCodexAutoFollow, PulseLocalization.L("自动跟随"));
            AppendMenuW(sub, MfSeparator, UIntPtr.Zero, null);
            for (var i = 0; i < _menuCodexAccountIds.Count; i++)
            {
                var acct = st.CodexAccounts[i];
                AppendMenuW(sub, acct.IsPinned ? MfChecked : 0u, (UIntPtr)(CmdCodexAccountBase + i), acct.Label);
            }
            AppendMenuW(menu, MfPopup, new UIntPtr(unchecked((ulong)sub.ToInt64())), PulseLocalization.L("托盘 Codex 账号"));
        }

        AppendMenuW(menu, MfSeparator, UIntPtr.Zero, null);
        AppendMenuW(menu, 0, (UIntPtr)CmdToggleMode, PulseLocalization.L("切换口径（当前：%@）", st.ShowRemaining ? PulseLocalization.L("剩余") : PulseLocalization.L("已用")));
        AppendMenuW(menu, 0, (UIntPtr)CmdRefresh, $"{PulseLocalization.L("立即刷新")}\tAlt+Click");
        AppendMenuW(menu, st.FloatingEnabled ? MfChecked : 0u, (UIntPtr)CmdToggleFloating, PulseLocalization.L("桌面悬浮小组件"));
        AppendMenuW(menu, 0, (UIntPtr)CmdCheckUpdates, st.AvailableUpdate is not null ? PulseLocalization.L("发现新版本 v%@…", st.AvailableUpdate) : PulseLocalization.L("检查更新…"));
        AppendMenuW(menu, 0, (UIntPtr)CmdSettings, $"{PulseLocalization.L("设置…")}\tCtrl+,");
        AppendMenuW(menu, MfSeparator, UIntPtr.Zero, null);
        AppendMenuW(menu, 0, (UIntPtr)CmdQuit, PulseLocalization.L("退出 Pulse"));

        GetCursorPos(out var pt);
        SetForegroundWindow(_hwnd);
        TrackPopupMenu(menu, 0x0002 /* TPM_RIGHTBUTTON */ | 0x0020 /* TPM_BOTTOMALIGN */, pt.X, pt.Y, 0, _hwnd, IntPtr.Zero);
        // Classic Win32 KB135788 fix so clicking outside dismisses the popup menu cleanly
        PostMessageW(_hwnd, WmNull, IntPtr.Zero, IntPtr.Zero);
        DestroyMenu(menu);
    }

    public void Dispose()
    {
        if (_added) { Shell_NotifyIconW(NimDelete, ref _nid); _added = false; }
        if (_hwnd != IntPtr.Zero) { DestroyWindow(_hwnd); _hwnd = IntPtr.Zero; }
        if (_customIcon != IntPtr.Zero) { DestroyIcon(_customIcon); _customIcon = IntPtr.Zero; }
    }

    private delegate IntPtr WndProcDelegate(IntPtr hwnd, uint msg, IntPtr wParam, IntPtr lParam);

    // Full Win32 NOTIFYICONDATAW (V4 = 976 bytes on x64) so Shell_NotifyIconW accepts cbSize cleanly.
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct NOTIFYICONDATAW
    {
        public uint cbSize;
        public IntPtr hWnd;
        public uint uID;
        public uint uFlags;
        public uint uCallbackMessage;
        public IntPtr hIcon;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)] public string szTip;
        public uint dwState;
        public uint dwStateMask;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 256)] public string szInfo;
        public uint uTimeoutOrVersion;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 64)] public string szInfoTitle;
        public uint dwInfoFlags;
        public Guid guidItem;
        public IntPtr hBalloonIcon;
    }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct WNDCLASSEXW
    {
        public uint cbSize;
        public uint style;
        public IntPtr lpfnWndProc;
        public int cbClsExtra, cbWndExtra;
        public IntPtr hInstance, hIcon, hCursor, hbrBackground;
        public string? lpszMenuName;
        public string lpszClassName;
        public IntPtr hIconSm;
    }

    [StructLayout(LayoutKind.Sequential)] private struct POINT { public int X, Y; }

    [DllImport("shell32.dll", EntryPoint = "Shell_NotifyIconW", CharSet = CharSet.Unicode)] private static extern bool Shell_NotifyIconW(uint dwMessage, ref NOTIFYICONDATAW lpData);
    [DllImport("user32.dll", EntryPoint = "RegisterClassExW", CharSet = CharSet.Unicode)] private static extern ushort RegisterClassExW(ref WNDCLASSEXW lpWndClass);
    [DllImport("user32.dll", EntryPoint = "RegisterWindowMessageW", CharSet = CharSet.Unicode)] private static extern uint RegisterWindowMessageW(string lpString);
    [DllImport("user32.dll", EntryPoint = "CreateWindowExW", CharSet = CharSet.Unicode)] private static extern IntPtr CreateWindowExW(uint exStyle, string className, string winName, uint style, int x, int y, int w, int h, IntPtr parent, IntPtr menu, IntPtr inst, IntPtr param);
    [DllImport("user32.dll", EntryPoint = "DefWindowProcW")] private static extern IntPtr DefWindowProcW(IntPtr hwnd, uint msg, IntPtr wParam, IntPtr lParam);
    [DllImport("user32.dll", EntryPoint = "PostMessageW")] private static extern bool PostMessageW(IntPtr hwnd, uint msg, IntPtr wParam, IntPtr lParam);
    [DllImport("user32.dll")] private static extern bool DestroyWindow(IntPtr hwnd);
    [DllImport("user32.dll", EntryPoint = "LoadIconW")] private static extern IntPtr LoadIconW(IntPtr hInst, IntPtr name);
    [DllImport("user32.dll", EntryPoint = "LoadImageW", CharSet = CharSet.Unicode)] private static extern IntPtr LoadImageW(IntPtr hInst, string name, uint type, int cx, int cy, uint fuLoad);
    [DllImport("user32.dll")] private static extern bool DestroyIcon(IntPtr hIcon);
    [DllImport("user32.dll")] private static extern short GetKeyState(int nVirtKey);
    [DllImport("user32.dll")] private static extern IntPtr CreatePopupMenu();
    [DllImport("user32.dll", EntryPoint = "AppendMenuW", CharSet = CharSet.Unicode)] private static extern bool AppendMenuW(IntPtr hMenu, uint flags, UIntPtr id, string? text);
    [DllImport("user32.dll")] private static extern bool TrackPopupMenu(IntPtr hMenu, uint flags, int x, int y, int reserved, IntPtr hwnd, IntPtr rect);
    [DllImport("user32.dll")] private static extern bool DestroyMenu(IntPtr hMenu);
    [DllImport("user32.dll")] private static extern bool GetCursorPos(out POINT pt);
    [DllImport("user32.dll")] private static extern bool SetForegroundWindow(IntPtr hwnd);
    [DllImport("kernel32.dll", EntryPoint = "GetModuleHandleW", CharSet = CharSet.Unicode)] private static extern IntPtr GetModuleHandleW(string? name);
}
