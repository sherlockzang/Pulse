using Microsoft.UI.Xaml;
using Pulse.Windows.Services.System;
using Velopack;

namespace Pulse.Windows.App;

public static class Program
{
    [STAThread]
    public static void Main(string[] args)
    {
        // Velopack MUST run first to handle install / update / uninstall hooks silently.
        VelopackApp.Build().Run();

        using var singleInstance = new SingleInstanceManager();
        if (!singleInstance.IsPrimary)
        {
            var deepLink = args.FirstOrDefault(a => a.StartsWith("pulse://", StringComparison.OrdinalIgnoreCase));
            SingleInstanceManager.NotifyPrimary(deepLink ?? "activate");
            return;
        }

        UrlProtocolRegistrar.EnsureRegistered("pulse");
        WinRT.ComWrappersSupport.InitializeComWrappers();

        Application.Start(p =>
        {
            var ctx = new Microsoft.UI.Dispatching.DispatcherQueueSynchronizationContext(
                Microsoft.UI.Dispatching.DispatcherQueue.GetForCurrentThread());
            SynchronizationContext.SetSynchronizationContext(ctx);
            _ = new App(args, singleInstance);
        });
    }
}
