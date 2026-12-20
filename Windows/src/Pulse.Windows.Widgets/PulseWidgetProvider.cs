using System.Runtime.InteropServices;
using Microsoft.Windows.Widgets;
using Microsoft.Windows.Widgets.Providers;
using Pulse.Core.Widgets;

namespace Pulse.Windows.Widgets;

/// <summary>
/// Native Windows 11 Widgets Board provider serving all 6 Pulse widgets via Adaptive Cards v1.5.
/// Reads shared %LOCALAPPDATA%\Pulse\pulse-widget-snapshot.json ONLY (zero duplicate scans/API traffic).
/// </summary>
[ComVisible(true)]
[Guid("7F4E29B1-58D6-4E0A-A42B-9B7F509E2C11")]
[ClassInterface(ClassInterfaceType.None)]
public sealed class PulseWidgetProvider : IWidgetProvider
{
    private readonly Dictionary<string, (PulseWidgetKind Kind, string Size)> _active = new();

    public void CreateWidget(WidgetContext widgetContext)
    {
        var kind = PulseWidgetKindExtensions.Parse(widgetContext.DefinitionId);
        var size = MapSize(widgetContext.Size);
        _active[widgetContext.Id] = (kind, size);
        PushUpdate(widgetContext.Id, kind, size);
    }

    public void DeleteWidget(string widgetId, string customState) =>
        _active.Remove(widgetId);

    public void OnActionInvoked(WidgetActionInvokedArgs actionInvokedArgs)
    {
        var kind = PulseWidgetKindExtensions.Parse(actionInvokedArgs.WidgetContext.DefinitionId);
        var snap = PulseWidgetSnapshotStore.Read() ?? PulseWidgetSnapshot.Empty;
        var deepLink = kind.DeepLink(snap.TopModelsPeriodLabel);
        try
        {
            global::System.Diagnostics.Process.Start(new global::System.Diagnostics.ProcessStartInfo(deepLink)
            {
                UseShellExecute = true
            });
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

    private static void PushUpdate(string widgetId, PulseWidgetKind kind, string size)
    {
        var snap = PulseWidgetSnapshotStore.Read() ?? PulseWidgetSnapshot.Empty;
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

    [STAThread]
    private static void Main(string[] args)
    {
        WinRT.ComWrappersSupport.InitializeComWrappers();
        var clsid = typeof(PulseWidgetProvider).GUID;
        var factory = new WidgetClassFactory();
        var hr = CoRegisterClassObject(ref clsid, factory, 4 /* CLSCTX_LOCAL_SERVER */, 1 /* REGCLS_MULTIPLEUSE */, out var cookie);
        if (hr >= 0)
        {
            // Keep COM server alive until terminated by Windows Widgets Board host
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
            var instance = new PulseWidgetProvider();
            ppvObject = WinRT.MarshalInspectable<IWidgetProvider>.FromManaged(instance);
            return 0;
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
