using System.IO.Pipes;
using System.Text;

namespace Pulse.Windows.Services.System;

public sealed class SingleInstanceManager : IDisposable
{
    private const string MutexName = @"Local\Pulse.Windows.SingleInstance";
    private const string PipeName = "Pulse.Windows.DeepLink";
    private readonly Mutex _mutex;
    private readonly bool _isPrimary;
    private CancellationTokenSource? _cts;
    private Action<string>? _onMessage;

    public bool IsPrimary => _isPrimary;

    public SingleInstanceManager()
    {
        _mutex = new Mutex(true, MutexName, out var createdNew);
        _isPrimary = createdNew;
    }

    public static void NotifyPrimary(string payload)
    {
        try
        {
            using var client = new NamedPipeClientStream(".", PipeName, PipeDirection.Out);
            client.Connect(1500);
            var bytes = Encoding.UTF8.GetBytes(payload);
            client.Write(bytes, 0, bytes.Length);
            client.Flush();
        }
        catch { }
    }

    public void StartServer(Action<string> onMessage)
    {
        if (!_isPrimary) return;
        _onMessage = onMessage;
        _cts = new CancellationTokenSource();
        var token = _cts.Token;
        _ = Task.Run(async () =>
        {
            while (!token.IsCancellationRequested)
            {
                try
                {
                    await using var server = new NamedPipeServerStream(PipeName, PipeDirection.In, 1, PipeTransmissionMode.Byte, PipeOptions.Asynchronous);
                    await server.WaitForConnectionAsync(token).ConfigureAwait(false);
                    using var sr = new StreamReader(server, Encoding.UTF8);
                    var msg = await sr.ReadToEndAsync(token).ConfigureAwait(false);
                    if (!string.IsNullOrWhiteSpace(msg))
                        _onMessage?.Invoke(msg.Trim());
                }
                catch (OperationCanceledException) { break; }
                catch { await Task.Delay(250, token).ConfigureAwait(false); }
            }
        }, token);
    }

    public void Dispose()
    {
        _cts?.Cancel();
        _cts?.Dispose();
        if (_isPrimary) { try { _mutex.ReleaseMutex(); } catch { } }
        _mutex.Dispose();
    }
}
