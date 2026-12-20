using System.Diagnostics;
using System.Net;
using System.Net.NetworkInformation;
using System.Runtime.InteropServices;
using System.Text;
using Microsoft.Win32;
using Pulse.Core.Abstractions;

namespace Pulse.Windows.Services.System;

public sealed class PulseHttpClient : IPulseHttpClient
{
    private static readonly HttpClient Shared = new(new HttpClientHandler
    {
        UseCookies = false,
        AutomaticDecompression = DecompressionMethods.All,
        UseProxy = true // Respects system VPN / proxy for external APIs
    })
    {
        Timeout = Timeout.InfiniteTimeSpan
    };

    public async Task<PulseHttpResponse> SendAsync(PulseHttpRequest request, CancellationToken ct = default)
    {
        using var cts = CancellationTokenSource.CreateLinkedTokenSource(ct);
        cts.CancelAfter(TimeSpan.FromSeconds(Math.Max(2, request.TimeoutSeconds)));
        using var msg = new HttpRequestMessage(new HttpMethod(request.Method), request.Url);
        if (request.Headers is not null)
        {
            foreach (var (k, v) in request.Headers)
                msg.Headers.TryAddWithoutValidation(k, v);
        }
        if (request.Body is not null)
        {
            msg.Content = new ByteArrayContent(request.Body);
            if (request.Headers?.TryGetValue("Content-Type", out var ctHeader) == true)
                msg.Content.Headers.TryAddWithoutValidation("Content-Type", ctHeader);
        }

        using var resp = await Shared.SendAsync(msg, HttpCompletionOption.ResponseContentRead, cts.Token).ConfigureAwait(false);
        var body = await resp.Content.ReadAsByteArrayAsync(cts.Token).ConfigureAwait(false);
        var headers = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        foreach (var h in resp.Headers) headers[h.Key] = string.Join(",", h.Value);
        foreach (var h in resp.Content.Headers) headers[h.Key] = string.Join(",", h.Value);
        return new PulseHttpResponse((int)resp.StatusCode, headers, body);
    }
}

/// <summary>Job-Object-supervised subprocess runner preventing orphan child processes.</summary>
public sealed class JobObjectCommandRunner : ICommandRunner
{
    public string? FindExecutable(string name, IReadOnlyList<string>? extraDirectories = null)
    {
        var exts = OperatingSystem.IsWindows() ? new[] { ".exe", ".cmd", ".bat", "" } : new[] { "" };
        var dirs = new List<string>();
        if (extraDirectories is not null) dirs.AddRange(extraDirectories);
        var pathVar = Environment.GetEnvironmentVariable("PATH") ?? "";
        dirs.AddRange(pathVar.Split(Path.PathSeparator, StringSplitOptions.RemoveEmptyEntries));

        foreach (var dir in dirs)
        {
            if (string.IsNullOrWhiteSpace(dir)) continue;
            foreach (var ext in exts)
            {
                var full = Path.Combine(dir.Trim('"'), name + ext);
                if (File.Exists(full)) return full;
            }
        }
        return null;
    }

    public async Task<CommandResult> RunAsync(
        string executable,
        IReadOnlyList<string> arguments,
        IReadOnlyDictionary<string, string>? environment = null,
        double timeoutSeconds = 15.0,
        CancellationToken ct = default)
    {
        var isBatchShim = OperatingSystem.IsWindows()
            && (executable.EndsWith(".cmd", StringComparison.OrdinalIgnoreCase)
                || executable.EndsWith(".bat", StringComparison.OrdinalIgnoreCase));
        var psi = new ProcessStartInfo(isBatchShim ? "cmd.exe" : executable)
        {
            RedirectStandardOutput = true,
            RedirectStandardError = true,
            UseShellExecute = false,
            CreateNoWindow = true,
            StandardOutputEncoding = Encoding.UTF8,
            StandardErrorEncoding = Encoding.UTF8
        };
        if (isBatchShim)
        {
            psi.ArgumentList.Add("/d");
            psi.ArgumentList.Add("/c");
            psi.ArgumentList.Add(executable);
        }
        foreach (var a in arguments) psi.ArgumentList.Add(a);
        if (environment is not null)
        {
            foreach (var (k, v) in environment) psi.Environment[k] = v;
        }

        using var process = new Process { StartInfo = psi };
        if (!process.Start()) return new CommandResult(-1, "", "Failed to start process");

        using var job = OperatingSystem.IsWindows() ? WindowsJobObject.CreateKillOnClose(process) : null;
        using var cts = CancellationTokenSource.CreateLinkedTokenSource(ct);
        cts.CancelAfter(TimeSpan.FromSeconds(Math.Max(1, timeoutSeconds)));
        var outTask = process.StandardOutput.ReadToEndAsync(cts.Token);
        var errTask = process.StandardError.ReadToEndAsync(cts.Token);

        try
        {
            await process.WaitForExitAsync(cts.Token).ConfigureAwait(false);
            return new CommandResult(process.ExitCode, await outTask.ConfigureAwait(false), await errTask.ConfigureAwait(false));
        }
        catch (OperationCanceledException)
        {
            try { process.Kill(entireProcessTree: true); } catch { }
            return new CommandResult(-2, "", "Command timed out");
        }
    }
}

internal sealed class WindowsJobObject : IDisposable
{
    private IntPtr _handle;
    private WindowsJobObject(IntPtr h) => _handle = h;

    public static WindowsJobObject? CreateKillOnClose(Process p)
    {
        var handle = CreateJobObject(IntPtr.Zero, null);
        if (handle == IntPtr.Zero) return null;
        var info = new JOBOBJECT_EXTENDED_LIMIT_INFORMATION
        {
            BasicLimitInformation = new JOBOBJECT_BASIC_LIMIT_INFORMATION { LimitFlags = 0x2000 /* JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE */ }
        };
        var length = Marshal.SizeOf(info);
        var ptr = Marshal.AllocHGlobal(length);
        try
        {
            Marshal.StructureToPtr(info, ptr, false);
            if (SetInformationJobObject(handle, 9, ptr, (uint)length))
            {
                try { AssignProcessToJobObject(handle, p.Handle); }
                catch (InvalidOperationException) { /* Child already exited */ }
            }
        }
        finally { Marshal.FreeHGlobal(ptr); }
        return new WindowsJobObject(handle);
    }

    public void Dispose()
    {
        if (_handle != IntPtr.Zero) { CloseHandle(_handle); _handle = IntPtr.Zero; }
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct JOBOBJECT_BASIC_LIMIT_INFORMATION
    {
        public long PerProcessUserTimeLimit, PerJobUserTimeLimit;
        public uint LimitFlags;
        public UIntPtr MinimumWorkingSetSize, MaximumWorkingSetSize;
        public uint ActiveProcessLimit;
        public UIntPtr Affinity;
        public uint PriorityClass, SchedulingClass;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct IO_COUNTERS { public ulong ReadOperationCount, WriteOperationCount, OtherOperationCount, ReadTransferCount, WriteTransferCount, OtherTransferCount; }

    [StructLayout(LayoutKind.Sequential)]
    private struct JOBOBJECT_EXTENDED_LIMIT_INFORMATION
    {
        public JOBOBJECT_BASIC_LIMIT_INFORMATION BasicLimitInformation;
        public IO_COUNTERS IoInfo;
        public UIntPtr ProcessMemoryLimit, JobMemoryLimit, PeakProcessMemoryUsed, PeakJobMemoryUsed;
    }

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)] private static extern IntPtr CreateJobObject(IntPtr lpJobAttributes, string? lpName);
    [DllImport("kernel32.dll")] private static extern bool SetInformationJobObject(IntPtr hJob, int infoClass, IntPtr lpInfo, uint cbInfo);
    [DllImport("kernel32.dll")] private static extern bool AssignProcessToJobObject(IntPtr hJob, IntPtr hProcess);
    [DllImport("kernel32.dll")] private static extern bool CloseHandle(IntPtr hObject);
}

public sealed class DirectoryFileWatcher : IDisposable
{
    private readonly List<FileSystemWatcher> _watchers = [];
    private readonly Action _onChange;
    private readonly TimeSpan _debounce;
    private Timer? _timer;
    private readonly object _lock = new();

    public DirectoryFileWatcher(IEnumerable<string> directories, double debounceSeconds, Action onChange)
    {
        _onChange = onChange;
        _debounce = TimeSpan.FromSeconds(Math.Max(0.5, debounceSeconds));
        foreach (var dir in directories.Distinct(StringComparer.OrdinalIgnoreCase))
        {
            if (string.IsNullOrWhiteSpace(dir) || !Directory.Exists(dir)) continue;
            // Skip aggressive recursive watchers on slow WSL UNC paths; periodic cadence handles them cleanly.
            if (dir.StartsWith(@"\\", StringComparison.Ordinal)) continue;
            try
            {
                var w = new FileSystemWatcher(dir)
                {
                    IncludeSubdirectories = true,
                    NotifyFilter = NotifyFilters.LastWrite | NotifyFilters.Size | NotifyFilters.FileName,
                    EnableRaisingEvents = true
                };
                w.Changed += (_, _) => Schedule();
                w.Created += (_, _) => Schedule();
                w.Renamed += (_, _) => Schedule();
                _watchers.Add(w);
            }
            catch { }
        }
    }

    private void Schedule()
    {
        lock (_lock)
        {
            _timer?.Dispose();
            _timer = new Timer(_ => _onChange(), null, _debounce, Timeout.InfiniteTimeSpan);
        }
    }

    public void Dispose()
    {
        lock (_lock) { _timer?.Dispose(); _timer = null; }
        foreach (var w in _watchers) w.Dispose();
        _watchers.Clear();
    }
}

public sealed class SystemLifecycleMonitor : IDisposable
{
    private readonly Action _onWake;
    private readonly Action<bool> _onNetworkChanged;
    private bool _started;

    public SystemLifecycleMonitor(Action onWake, Action<bool> onNetworkChanged)
    {
        _onWake = onWake;
        _onNetworkChanged = onNetworkChanged;
    }

    public void Start()
    {
        if (_started) return;
        _started = true;
        if (OperatingSystem.IsWindows())
            SystemEvents.PowerModeChanged += HandlePower;
        NetworkChange.NetworkAvailabilityChanged += HandleNetwork;
    }

    private void HandlePower(object sender, PowerModeChangedEventArgs e)
    {
        if (e.Mode == PowerModes.Resume) _onWake();
    }

    private void HandleNetwork(object? sender, NetworkAvailabilityEventArgs e) =>
        _onNetworkChanged(e.IsAvailable);

    public void Dispose()
    {
        if (!_started) return;
        _started = false;
        if (OperatingSystem.IsWindows())
            SystemEvents.PowerModeChanged -= HandlePower;
        NetworkChange.NetworkAvailabilityChanged -= HandleNetwork;
    }
}

public static class LaunchAtStartupService
{
    private const string RunKey = @"Software\Microsoft\Windows\CurrentVersion\Run";
    private const string ValueName = "Pulse";

    public static bool IsEnabled
    {
        get
        {
            if (!OperatingSystem.IsWindows()) return false;
            try
            {
                using var key = Registry.CurrentUser.OpenSubKey(RunKey, false);
                var val = key?.GetValue(ValueName) as string;
                if (string.IsNullOrWhiteSpace(val)) return false;
                var exe = Environment.ProcessPath;
                if (string.IsNullOrEmpty(exe)) return false;
                var trimmed = val.Trim();
                var pathPart = trimmed.StartsWith('"')
                    ? trimmed[1..trimmed.IndexOf('"', 1)]
                    : trimmed.Split(' ')[0];
                return string.Equals(Path.GetFullPath(pathPart), Path.GetFullPath(exe), StringComparison.OrdinalIgnoreCase);
            }
            catch { return false; }
        }
    }

    public static void SetEnabled(bool enabled)
    {
        if (!OperatingSystem.IsWindows()) return;
        using var key = Registry.CurrentUser.OpenSubKey(RunKey, true) ?? Registry.CurrentUser.CreateSubKey(RunKey);
        if (enabled)
        {
            var exe = Environment.ProcessPath ?? throw new InvalidOperationException("Cannot resolve executable path.");
            key.SetValue(ValueName, $"\"{exe}\" --startup", RegistryValueKind.String);
        }
        else
        {
            key.DeleteValue(ValueName, false);
        }
    }
}

public static class UrlProtocolRegistrar
{
    public static void EnsureRegistered(string scheme = "pulse")
    {
        if (!OperatingSystem.IsWindows()) return;
        var exe = Environment.ProcessPath;
        if (string.IsNullOrEmpty(exe)) return;
        try
        {
            using var root = Registry.CurrentUser.CreateSubKey($@"Software\Classes\{scheme}");
            root.SetValue("", $"URL:{scheme} Protocol");
            root.SetValue("URL Protocol", "");
            using var cmd = root.CreateSubKey(@"shell\open\command");
            cmd.SetValue("", $"\"{exe}\" \"%1\"");
        }
        catch { }
    }
}

public static class MemoryReclaimer
{
    [DllImport("psapi.dll")] private static extern bool EmptyWorkingSet(IntPtr hProcess);

    public static void ReleaseUnusedMemory()
    {
        global::System.Runtime.GCSettings.LargeObjectHeapCompactionMode = global::System.Runtime.GCLargeObjectHeapCompactionMode.CompactOnce;
        GC.Collect(GC.MaxGeneration, GCCollectionMode.Forced, blocking: true, compacting: true);
        GC.WaitForPendingFinalizers();
        if (OperatingSystem.IsWindows())
        {
            try { EmptyWorkingSet(Process.GetCurrentProcess().Handle); } catch { }
        }
    }

    public static long GetWorkingSetBytes() => Process.GetCurrentProcess().WorkingSet64;
    public static long GetPrivateBytes() => Process.GetCurrentProcess().PrivateMemorySize64;
}

public static class WindowsFileSecurity
{
    public static void RestrictToCurrentUser(string filePath)
    {
        if (!OperatingSystem.IsWindows() || !File.Exists(filePath)) return;
        try
        {
            var identity = global::System.Security.Principal.WindowsIdentity.GetCurrent();
            if (identity.User is null) return;
            var fi = new FileInfo(filePath);
            var security = fi.GetAccessControl();
            security.SetAccessRuleProtection(isProtected: true, preserveInheritance: false);
            security.AddAccessRule(new global::System.Security.AccessControl.FileSystemAccessRule(
                identity.User,
                global::System.Security.AccessControl.FileSystemRights.FullControl,
                global::System.Security.AccessControl.AccessControlType.Allow));
            fi.SetAccessControl(security);
        }
        catch
        {
            // Non-NTFS or restricted environments fall back to inherited user profile ACLs.
        }
    }
}
