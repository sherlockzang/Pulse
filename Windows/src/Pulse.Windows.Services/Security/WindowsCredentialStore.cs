using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using Pulse.Core.Abstractions;

namespace Pulse.Windows.Services.Security;

/// <summary>
/// Secure credential store using Windows Credential Manager (CredWriteW/CredReadW/CredDeleteW)
/// with DPAPI (CurrentUser) encrypted fallback. Never stores plaintext secrets on disk.
/// </summary>
public sealed class WindowsCredentialStore : ICredentialStore
{
    private const string TargetPrefix = "Pulse:";
    private const int CredTypeGeneric = 1;
    private const int CredPersistLocalMachine = 2;
    private readonly string _dpapiPath;
    private readonly object _lock = new();

    public WindowsCredentialStore()
    {
        _dpapiPath = Path.Combine(PulseDataPaths.DefaultDataDirectory(), "secrets.dpapi");
    }

    public string? Read(string account)
    {
        if (string.IsNullOrWhiteSpace(account)) return null;
        if (OperatingSystem.IsWindows())
        {
            var target = TargetPrefix + account;
            if (CredRead(target, CredTypeGeneric, 0, out var credPtr))
            {
                try
                {
                    var cred = Marshal.PtrToStructure<CREDENTIAL>(credPtr);
                    if (cred.CredentialBlob != IntPtr.Zero && cred.CredentialBlobSize > 0)
                        return Marshal.PtrToStringUni(cred.CredentialBlob, (int)cred.CredentialBlobSize / 2);
                }
                finally
                {
                    CredFree(credPtr);
                }
            }
        }
        lock (_lock)
        {
            var map = ReadDpapiMap();
            return map.TryGetValue(account, out var val) ? val : null;
        }
    }

    public void Write(string account, string secret)
    {
        if (string.IsNullOrWhiteSpace(account)) return;
        if (string.IsNullOrEmpty(secret))
        {
            Delete(account);
            return;
        }

        if (OperatingSystem.IsWindows())
        {
            var bytes = Encoding.Unicode.GetBytes(secret);
            if (bytes.Length <= 2560) // Win32 generic credential blob size limit
            {
                var blob = Marshal.AllocHGlobal(bytes.Length);
                try
                {
                    Marshal.Copy(bytes, 0, blob, bytes.Length);
                    var cred = new CREDENTIAL
                    {
                        Type = CredTypeGeneric,
                        TargetName = TargetPrefix + account,
                        CredentialBlobSize = (uint)bytes.Length,
                        CredentialBlob = blob,
                        Persist = CredPersistLocalMachine,
                        UserName = account
                    };
                    if (CredWrite(ref cred, 0))
                    {
                        // Remove any stale DPAPI fallback copy so old secrets never shadow updates
                        lock (_lock)
                        {
                            var map = ReadDpapiMap();
                            if (map.Remove(account)) WriteDpapiMap(map);
                        }
                        return;
                    }
                }
                finally
                {
                    Marshal.FreeHGlobal(blob);
                }
            }
        }

        // Remove any stale Credential Manager copy so Read() returns the updated DPAPI value
        if (OperatingSystem.IsWindows())
        {
            try { CredDelete(TargetPrefix + account, CredTypeGeneric, 0); } catch { }
        }
        lock (_lock)
        {
            var map = ReadDpapiMap();
            map[account] = secret;
            WriteDpapiMap(map);
        }
    }

    public void Delete(string account)
    {
        if (string.IsNullOrWhiteSpace(account)) return;
        if (OperatingSystem.IsWindows())
        {
            try { CredDelete(TargetPrefix + account, CredTypeGeneric, 0); } catch { }
        }
        lock (_lock)
        {
            var map = ReadDpapiMap();
            if (map.Remove(account)) WriteDpapiMap(map);
        }
    }

    private Dictionary<string, string> ReadDpapiMap()
    {
        if (!File.Exists(_dpapiPath)) return new(StringComparer.Ordinal);
        try
        {
            var cipher = File.ReadAllBytes(_dpapiPath);
            var plain = ProtectedData.Unprotect(cipher, null, DataProtectionScope.CurrentUser);
            return JsonSerializer.Deserialize<Dictionary<string, string>>(plain) ?? new(StringComparer.Ordinal);
        }
        catch { return new(StringComparer.Ordinal); }
    }

    private void WriteDpapiMap(Dictionary<string, string> map)
    {
        Directory.CreateDirectory(Path.GetDirectoryName(_dpapiPath)!);
        var plain = JsonSerializer.SerializeToUtf8Bytes(map);
        var cipher = ProtectedData.Protect(plain, null, DataProtectionScope.CurrentUser);
        var tmp = _dpapiPath + ".tmp";
        File.WriteAllBytes(tmp, cipher);
        File.Move(tmp, _dpapiPath, true);
    }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct CREDENTIAL
    {
        public uint Flags;
        public uint Type;
        public string TargetName;
        public string? Comment;
        public global::System.Runtime.InteropServices.ComTypes.FILETIME LastWritten;
        public uint CredentialBlobSize;
        public IntPtr CredentialBlob;
        public uint Persist;
        public uint AttributeCount;
        public IntPtr Attributes;
        public string? TargetAlias;
        public string? UserName;
    }

    [DllImport("advapi32.dll", EntryPoint = "CredWriteW", SetLastError = true, CharSet = CharSet.Unicode)]
    private static extern bool CredWrite([In] ref CREDENTIAL userCredential, [In] uint flags);

    [DllImport("advapi32.dll", EntryPoint = "CredReadW", SetLastError = true, CharSet = CharSet.Unicode)]
    private static extern bool CredRead(string target, uint type, int reservedFlag, out IntPtr credentialPtr);

    [DllImport("advapi32.dll", EntryPoint = "CredDeleteW", SetLastError = true, CharSet = CharSet.Unicode)]
    private static extern bool CredDelete(string target, uint type, int flags);

    [DllImport("advapi32.dll", SetLastError = true)]
    private static extern void CredFree([In] IntPtr cred);
}
