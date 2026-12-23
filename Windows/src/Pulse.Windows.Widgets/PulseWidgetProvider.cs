using System.Collections.Concurrent;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Text.Json;
using Microsoft.Windows.Widgets;
using Microsoft.Windows.Widgets.Providers;
using Pulse.Core.Abstractions;
using Pulse.Core.Localization;
using Pulse.Core.Widgets;

namespace Pulse.Windows.Widgets;

/// <summary>
/// Native Windows 11 Widgets Board provider serving all 6 Pulse widgets via Adaptive Cards v1.5.
/// Reads shared %LOCALAPPDATA%\Pulse\pulse-widget-snapshot.json ONLY (zero duplicate scans/API traffic).
/// Watches the snapshot file with a debounced FileSystemWatcher and pushes live updates.
/// </summary>
[ComVisible(true)]
[Guid("7F4E29B1-58D6-4E0A-A42B-9B7F509E2C11")]
[ClassInterface(ClassInterfaceType.None)]
public sealed class PulseWidgetProvider : IWidgetProvider
{
    public static readonly PulseWidgetProvider Instance = new();
    private readonly ConcurrentDictionary<string, (PulseWidgetKind Kind, string Size)> _active = new(StringComparer.Ordinal);
    private FileSystemWatcher? _watcher;
    private Timer? _debounceTimer;
    private readonly object _watchLock = new();
    private PulseWidgetSnapshot? _lastValidSnapshot;
    private bool _started;

    public PulseWidgetProvider()
    {
        EnsureWatching();
    }

    public void HydrateActiveWidgets()
    {
        try
        {
            var infos = WidgetManager.GetDefault().GetWidgetInfos();
            if (infos is null) return;
            foreach (var info in infos)
            {
                var ctx = info.WidgetContext;
                if (ctx is null) continue;
                var kind = PulseWidgetKindExtensions.Parse(ctx.DefinitionId);
                var size = MapSize(ctx.Size);
                _active[ctx.Id] = (kind, size);
                PushUpdate(ctx.Id, kind, size);
            }
        }
        catch { }
    }

    private void EnsureWatching()
    {
        lock (_watchLock)
        {
            if (_started) return;
            _started = true;
            try
            {
                var snapPath = PulseDataPaths.WidgetSnapshotPath();
                var dir = Path.GetDirectoryName(snapPath);
                var file = Path.GetFileName(snapPath);
                if (string.IsNullOrEmpty(dir) || string.IsNullOrEmpty(file)) return;
                Directory.CreateDirectory(dir);
                _watcher = new FileSystemWatcher(dir, file)
                {
                    NotifyFilter = NotifyFilters.LastWrite | NotifyFilters.Size | NotifyFilters.FileName | NotifyFilters.CreationTime,
                    EnableRaisingEvents = true
                };
                _watcher.Changed += (_, _) => SchedulePushAll();
                _watcher.Created += (_, _) => SchedulePushAll();
                _watcher.Renamed += (_, _) => SchedulePushAll();
            }
            catch { }
        }
    }

    private void SchedulePushAll()
    {
        lock (_watchLock)
        {
            _debounceTimer?.Dispose();
            _debounceTimer = new Timer(_ => PushAllActive(), null, TimeSpan.FromMilliseconds(400), Timeout.InfiniteTimeSpan);
        }
    }

    private void PushAllActive()
    {
        foreach (var kv in _active)
            PushUpdate(kv.Key, kv.Value.Kind, kv.Value.Size);
    }

    public void CreateWidget(WidgetContext widgetContext)
    {
        var kind = PulseWidgetKindExtensions.Parse(widgetContext.DefinitionId);
        var size = MapSize(widgetContext.Size);
        _active[widgetContext.Id] = (kind, size);
        PushUpdate(widgetContext.Id, kind, size);
    }

    public void DeleteWidget(string widgetId, string customState)
    {
        _active.TryRemove(widgetId, out _);
        if (_active.IsEmpty)
        {
            try
            {
                var remaining = WidgetManager.GetDefault().GetWidgetInfos();
                if (remaining is null || remaining.Length == 0)
                    Program.SignalExit();
            }
            catch { }
        }
    }

    public void OnActionInvoked(WidgetActionInvokedArgs actionInvokedArgs)
    {
        string? deepLink = null;
        try
        {
            if (!string.IsNullOrWhiteSpace(actionInvokedArgs.Data))
            {
                using var doc = JsonDocument.Parse(actionInvokedArgs.Data);
                if (doc.RootElement.TryGetProperty("url", out var urlEl) && urlEl.ValueKind == JsonValueKind.String)
                {
                    var candidate = urlEl.GetString();
                    if (!string.IsNullOrEmpty(candidate) && candidate.StartsWith("pulse://", StringComparison.OrdinalIgnoreCase))
                        deepLink = candidate;
                }
            }
        }
        catch { }

        if (deepLink is null)
        {
            var kind = PulseWidgetKindExtensions.Parse(actionInvokedArgs.WidgetContext.DefinitionId);
            var snap = PulseWidgetSnapshotStore.Read() ?? PulseWidgetSnapshot.Empty;
            deepLink = kind.DeepLink(snap.TopModelsPeriodLabel);
        }

        try
        {
            Process.Start(new ProcessStartInfo(deepLink) { UseShellExecute = true });
        }
        catch { }
    }

    public void OnWidgetContextChanged(WidgetContextChangedArgs contextChangedArgs)
    {
        var ctx = contextChangedArgs.WidgetContext;
        var kind = PulseWidgetKindExtensions.Parse(ctx.DefinitionId);
        var size = MapSize(ctx.Size);
        _active[ctx.Id] = (kind, size);
        PushUpdate(ctx.Id, kind, size);
    }

    public void Activate(WidgetContext widgetContext)
    {
        var kind = PulseWidgetKindExtensions.Parse(widgetContext.DefinitionId);
        var size = MapSize(widgetContext.Size);
        _active[widgetContext.Id] = (kind, size);
        PushUpdate(widgetContext.Id, kind, size);
    }

    public void Deactivate(string widgetId)
    {
        // Keep registration metadata; Widgets Board stops requesting updates while hidden.
    }

    private static string MapSize(WidgetSize size) => size switch
    {
        WidgetSize.Small => "small",
        WidgetSize.Large => "large",
        _ => "medium"
    };

    private void PushUpdate(string widgetId, PulseWidgetKind kind, string size)
    {
        var fresh = PulseWidgetSnapshotStore.Read();
        if (fresh is not null) _lastValidSnapshot = fresh;
        var snap = fresh ?? _lastValidSnapshot ?? PulseWidgetSnapshot.Empty;
        PulseLocalization.Select(AppLanguageExtensions.Saved(snap.Language, hasEarlierData: true));
        var templateJson = AdaptiveCardTemplateBuilder.BuildCardJson(kind, snap, size);
        var opts = new WidgetUpdateRequestOptions(widgetId)
        {
            Template = templateJson,
            Data = "{}"
        };
        try
        {
            WidgetManager.GetDefault().UpdateWidget(opts);
        }
        catch { }
    }
}

internal static class Program
{
    private static readonly ManualResetEventSlim ExitEvent = new(false);

    public static void SignalExit() => ExitEvent.Set();

    [MTAThread]
    private static void Main(string[] args)
    {
        if (!args.Any(a => string.Equals(a, "-RegisterProcessAsComServer", StringComparison.OrdinalIgnoreCase)))
        {
            return;
        }

        WinRT.ComWrappersSupport.InitializeComWrappers();
        PulseWidgetProvider.Instance.HydrateActiveWidgets();

        var clsid = typeof(PulseWidgetProvider).GUID;
        var factory = new WidgetClassFactory();
        var hr = CoRegisterClassObject(ref clsid, factory, 4 /* CLSCTX_LOCAL_SERVER */, 1 /* REGCLS_MULTIPLEUSE */, out var cookie);
        if (hr >= 0)
        {
            // MTA server dispatches incoming out-of-process COM activations on RPC worker threads cleanly
            ExitEvent.Wait(Timeout.Infinite);
            CoRevokeClassObject(cookie);
        }
    }

    [ComImport, Guid("00000001-0000-0000-C000-000000000046"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IClassFactory
    {
        [PreserveSig] int CreateInstance(IntPtr pUnkOuter, ref Guid riid, out IntPtr ppvObject);
        [PreserveSig] int LockServer(bool fLock);
    }

    private sealed class WidgetClassFactory : IClassFactory
    {
        public int CreateInstance(IntPtr pUnkOuter, ref Guid riid, out IntPtr ppvObject)
        {
            ppvObject = IntPtr.Zero;
            if (pUnkOuter != IntPtr.Zero) return unchecked((int)0x80040110);

            var ccw = WinRT.MarshalInspectable<IWidgetProvider>.FromManaged(PulseWidgetProvider.Instance);
            try
            {
                return Marshal.QueryInterface(ccw, ref riid, out ppvObject);
            }
            finally
            {
                Marshal.Release(ccw);
            }
        }

        public int LockServer(bool fLock) => 0;
    }

    [DllImport("ole32.dll")]
    private static extern int CoRegisterClassObject(
        ref Guid rclsid,
        [MarshalAs(UnmanagedType.IUnknown)] object pUnk,
        uint dwClsContext,
        uint flags,
        out uint lpdwRegister);

    [DllImport("ole32.dll")]
    private static extern int CoRevokeClassObject(uint dwRegister);
}
