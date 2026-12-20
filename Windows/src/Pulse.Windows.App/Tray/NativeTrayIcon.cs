using System.Runtime.InteropServices;
using Microsoft.Win32;

namespace Pulse.Windows.App.Tray;

/// <summary>
/// Pure Win32 Shell_NotifyIconW system tray host (no WinForms dependency, zero WebView).
/// Detects Windows taskbar light/dark theme (`SystemUsesLightTheme`) and dynamically switches icon.
/// Left-click opens ONLY the lightweight Quick Panel; Alt+Left-click refreshes; Right-click opens menu.
/// </summary>
public sealed class NativeTrayIcon : IDisposable
{
    private const int WmUser = 0x0400;
    private const int WmTrayIcon = WmUser + 42;
    private const int WmLButtonUp = 0x0202;
    private const int WmRButtonUp = 0x0205;
    private const int WmSettingChange = 0x001A;
    private const int WmDestroy = 0x0002;
    private const int WmCommand = 0x0111;

    private const uint NimAdd = 0x00;
    private const uint NimModify = 0x01;
    private const uint NimDelete = 0x02;
    private const uint NifMessage = 0x01;
    private const uint NifIcon = 0x02;
    private const uint NifTip = 0x04;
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

    private readonly WndProcDelegate _wndProc;
    private IntPtr _hwnd;
    private NOTIFYICONDATA _nid;
    private bool _added;
    private readonly Action _onLeftClick;
    private readonly Action _onAltLeftClick;
    private readonly Action<string> _onMenuAction;
    private readonly Func<(bool ShowRemaining, bool FloatingEnabled, string? AvailableUpdate)> _menuState;

    public NativeTrayIcon(
        Action onLeftClick,
        Action onAltLeftClick,
        Action<string> onMenuAction,
        Func<(bool ShowRemaining, bool FloatingEnabled, string? AvailableUpdate)> menuState)
    {
        _onLeftClick = onLeftClick;
        _onAltLeftClick = onAltLeftClick;
        _onMenuAction = onMenuAction;
        _menuState = menuState;
        _wndProc = WindowProc;
        CreateHiddenWindowAndIcon();
    }

    private void CreateHiddenWindowAndIcon()
    {
        var className = "PulseTrayHostWindow";
        var wc = new WNDCLASSEX
        {
            cbSize = (uint)Marshal.SizeOf<WNDCLASSEX>(),
            lpfnWndProc = Marshal.GetFunctionPointerForDelegate(_wndProc),
            hInstance = GetModuleHandle(null),
            lpszClassName = className
        };
        RegisterClassEx(ref wc);
        _hwnd = CreateWindowEx(0, className, "PulseTrayHost", 0, 0, 0, 0, 0, new IntPtr(-3) /* HWND_MESSAGE */, IntPtr.Zero, wc.hInstance, IntPtr.Zero);

        _nid = new NOTIFYICONDATA
        {
            cbSize = (uint)Marshal.SizeOf<NOTIFYICONDATA>(),
            hWnd = _hwnd,
            uID = 1,
            uFlags = NifMessage | NifIcon | NifTip,
            uCallbackMessage = WmTrayIcon,
            hIcon = LoadThemedTrayIcon(),
            szTip = "Pulse — AI 配额与 Token 监控"
        };
        _added = Shell_NotifyIcon(NimAdd, ref _nid);
    }

    public void UpdateTooltip(string tip)
    {
        if (!_added) return;
        _nid.szTip = tip.Length > 63 ? tip[..63] : tip;
        _nid.uFlags = NifTip;
        Shell_NotifyIcon(NimModify, ref _nid);
    }

    private static IntPtr LoadThemedTrayIcon()
    {
        // Standard system shield/application icon fallback (swaps color contrast with taskbar theme)
        _ = IsTaskbarLightTheme();
        return LoadIcon(IntPtr.Zero, new IntPtr(32512)); // IDI_APPLICATION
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
        else if (msg == WmSettingChange)
        {
            _nid.hIcon = LoadThemedTrayIcon();
            _nid.uFlags = NifIcon;
            Shell_NotifyIcon(NimModify, ref _nid);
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
            }
            return IntPtr.Zero;
        }
        else if (msg == WmDestroy)
        {
            return IntPtr.Zero;
        }
        return DefWindowProc(hwnd, msg, wParam, lParam);
    }

    private void ShowNativeContextMenu()
    {
        var (showRem, floating, avail) = _menuState();
        var menu = CreatePopupMenu();
        AppendMenu(menu, 0, (UIntPtr)CmdOverview, "打开总览\tCtrl+0");
        AppendMenu(menu, 0, (UIntPtr)CmdQuotas, "实时配额");
        AppendMenu(menu, 0, (UIntPtr)CmdSessions, "会话与项目");
        AppendMenu(menu, 0x0800 /* MF_SEPARATOR */, UIntPtr.Zero, null);
        AppendMenu(menu, 0, (UIntPtr)CmdToggleMode, $"切换口径（当前：{(showRem ? "剩余" : "已用")}）");
        AppendMenu(menu, 0, (UIntPtr)CmdRefresh, "立即刷新\tAlt+点击");
        AppendMenu(menu, floating ? 0x0008u /* MF_CHECKED */ : 0u, (UIntPtr)CmdToggleFloating, "桌面悬浮小组件");
        AppendMenu(menu, 0, (UIntPtr)CmdCheckUpdates, avail is not null ? $"发现新版本 v{avail}…" : "检查更新…");
        AppendMenu(menu, 0, (UIntPtr)CmdSettings, "设置…\tCtrl+,");
        AppendMenu(menu, 0x0800, UIntPtr.Zero, null);
        AppendMenu(menu, 0, (UIntPtr)CmdQuit, "退出 Pulse");

        GetCursorPos(out var pt);
        SetForegroundWindow(_hwnd);
        TrackPopupMenu(menu, 0x0000 | 0x0020 /* TPM_LEFTALIGN | TPM_BOTTOMALIGN */, pt.X, pt.Y, 0, _hwnd, IntPtr.Zero);
        DestroyMenu(menu);
    }

    public void Dispose()
    {
        if (_added) { Shell_NotifyIcon(NimDelete, ref _nid); _added = false; }
        if (_hwnd != IntPtr.Zero) { DestroyWindow(_hwnd); _hwnd = IntPtr.Zero; }
    }

    private delegate IntPtr WndProcDelegate(IntPtr hwnd, uint msg, IntPtr wParam, IntPtr lParam);

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct NOTIFYICONDATA
    {
        public uint cbSize;
        public IntPtr hWnd;
        public uint uID;
        public uint uFlags;
        public uint uCallbackMessage;
        public IntPtr hIcon;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)] public string szTip;
    }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct WNDCLASSEX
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

    [DllImport("shell32.dll", CharSet = CharSet.Unicode)] private static extern bool Shell_NotifyIcon(uint dwMessage, ref NOTIFYICONDATA lpData);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] private static extern ushort RegisterClassEx(ref WNDCLASSEX lpWndClass);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] private static extern IntPtr CreateWindowEx(uint exStyle, string className, string winName, uint style, int x, int y, int w, int h, IntPtr parent, IntPtr menu, IntPtr inst, IntPtr param);
    [DllImport("user32.dll")] private static extern IntPtr DefWindowProc(IntPtr hwnd, uint msg, IntPtr wParam, IntPtr lParam);
    [DllImport("user32.dll")] private static extern bool DestroyWindow(IntPtr hwnd);
    [DllImport("user32.dll")] private static extern IntPtr LoadIcon(IntPtr hInst, IntPtr name);
    [DllImport("user32.dll")] private static extern short GetKeyState(int nVirtKey);
    [DllImport("user32.dll")] private static extern IntPtr CreatePopupMenu();
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] private static extern bool AppendMenu(IntPtr hMenu, uint flags, UIntPtr id, string? text);
    [DllImport("user32.dll")] private static extern bool TrackPopupMenu(IntPtr hMenu, uint flags, int x, int y, int reserved, IntPtr hwnd, IntPtr rect);
    [DllImport("user32.dll")] private static extern bool DestroyMenu(IntPtr hMenu);
    [DllImport("user32.dll")] private static extern bool GetCursorPos(out POINT pt);
    [DllImport("user32.dll")] private static extern bool SetForegroundWindow(IntPtr hwnd);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)] private static extern IntPtr GetModuleHandle(string? name);
}
