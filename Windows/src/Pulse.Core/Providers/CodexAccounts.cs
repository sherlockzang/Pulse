using System.Text;
using System.Text.Json;
using Pulse.Core.Abstractions;
using Pulse.Core.Domain;

namespace Pulse.Core.Providers;

/// <summary>
/// A presentation identity for a signed-in Codex account.
/// Only the non-reversible PulseCrypto.AnonymousHash key is persisted by Pulse.
/// </summary>
public sealed record CodexAccount(
    string Id,
    string Name,
    string? Email,
    string? Color,
    IReadOnlyList<Guid> DesktopProfiles)
{
    public string ShortId => Id.Length >= 4 ? Id[^4..].ToUpperInvariant() : Id.ToUpperInvariant();

    public string FallbackName
    {
        get
        {
            if (!string.IsNullOrWhiteSpace(Name)) return Name;
            if (!string.IsNullOrWhiteSpace(Email))
            {
                var at = Email.IndexOf('@');
                if (at > 0)
                {
                    if (Email.EndsWith("@privaterelay.appleid.com", StringComparison.OrdinalIgnoreCase))
                        return $"Apple · {ShortId}";
                    var local = Email[..at];
                    return local.Length > 22 ? local[..22] : local;
                }
            }
            return $"账号 {ShortId}";
        }
    }

    public string DisplayName(IReadOnlyDictionary<string, string>? notes)
    {
        if (notes is not null && notes.TryGetValue(Id, out var note) && !string.IsNullOrWhiteSpace(note))
            return note;
        return FallbackName;
    }

    public static string CleanNote(string? input)
    {
        if (string.IsNullOrWhiteSpace(input)) return "";
        var parts = input.Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries);
        var joined = string.Join(" ", parts);
        return joined.Length > 32 ? joined[..32] : joined;
    }
}

public sealed record CodexAccountDirectory(
    IReadOnlyList<CodexAccount> Accounts,
    string? StandardId,
    string? RecentId,
    string? CustomId)
{
    public static readonly CodexAccountDirectory Empty = new([], null, null, null);

    public bool Contains(string? key) =>
        !string.IsNullOrEmpty(key) && Accounts.Any(a => string.Equals(a.Id, key, StringComparison.OrdinalIgnoreCase));

    /// <summary>Preference pin and fallback order are kept strictly separate from sign-in state.</summary>
    public string? SelectedId(string? pin, string? active)
    {
        foreach (var candidate in new[] { pin, active, StandardId, CustomId, RecentId })
        {
            if (Contains(candidate)) return candidate;
        }
        return Accounts.Count > 0 ? Accounts[0].Id : null;
    }
}

public sealed record CodexAccountReport(
    CodexAccountDirectory Directory,
    IReadOnlyDictionary<string, ProviderQuotaState> States);

public sealed record CodexLogin(string Token, string? AccountId)
{
    public string Id => PulseCrypto.AnonymousHash(AccountId ?? Token);
}

public sealed class CodexLogins
{
    private readonly List<CodexAccount> _accounts = [];
    public string? StandardId { get; set; }
    public string? RecentId { get; set; }
    public string? CustomId { get; set; }
    public Dictionary<string, CodexLogin> ById { get; } = new(StringComparer.OrdinalIgnoreCase);

    public CodexAccountDirectory Directory => new(_accounts.ToList(), StandardId, RecentId, CustomId);

    public void Add(CodexLogin login, string? email = null, string name = "", string? color = null, Guid? desktop = null, bool prefer = false)
    {
        var id = login.Id;
        if (prefer || !ById.ContainsKey(id))
            ById[id] = login;

        var idx = _accounts.FindIndex(a => string.Equals(a.Id, id, StringComparison.OrdinalIgnoreCase));
        if (idx >= 0)
        {
            var cur = _accounts[idx];
            var newEmail = cur.Email ?? email;
            var newName = cur.Name;
            var newColor = cur.Color;
            var profiles = cur.DesktopProfiles.ToList();
            if (desktop.HasValue)
            {
                if (!profiles.Contains(desktop.Value)) profiles.Add(desktop.Value);
                if (string.IsNullOrWhiteSpace(newName)) newName = name;
                if (string.IsNullOrWhiteSpace(newColor)) newColor = color;
            }
            else if (string.IsNullOrWhiteSpace(newName) && !string.IsNullOrWhiteSpace(name))
            {
                newName = name;
            }
            _accounts[idx] = cur with { Email = newEmail, Name = newName, Color = newColor, DesktopProfiles = profiles };
        }
        else
        {
            _accounts.Add(new CodexAccount(
                id,
                name,
                email,
                color,
                desktop.HasValue ? [desktop.Value] : []));
        }
    }
}

/// <summary>
/// Discovers all currently signed-in Codex accounts across standard/custom/WSL auth.json files,
/// AI Switcher managed profiles (if installed), and manual Credential Manager entries.
/// Tokens never leave the adapter; only non-reversible account hashes reach UI/SQLite.
/// </summary>
public static class CodexAccountSource
{
    private const int MaxJsonBytes = 128 * 1024;
    private const int MaxManifestBytes = 2 * 1024 * 1024;

    public static CodexLogins Discover(IProviderPathResolver paths, bool allowLocal, ICredentialStore? creds)
    {
        var result = new CodexLogins();
        if (allowLocal)
        {
            TryAddAiSwitcherProfiles(result);

            var visited = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            var authFiles = paths.GetCodexAuthFiles();
            var standardDir = Path.GetFullPath(Path.Combine(
                Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), ".codex"));

            foreach (var file in authFiles)
            {
                if (string.IsNullOrWhiteSpace(file)) continue;
                string full;
                try { full = Path.GetFullPath(file); } catch { full = file; }
                if (!visited.Add(full) || !File.Exists(file)) continue;
                var parsed = ReadAuthFile(file);
                if (parsed is null) continue;
                var isStandard = string.Equals(Path.GetDirectoryName(full), standardDir, StringComparison.OrdinalIgnoreCase);
                result.Add(parsed.Value.Login, parsed.Value.Email, prefer: isStandard);
                if (isStandard) result.StandardId = parsed.Value.Login.Id;
                else if (string.IsNullOrEmpty(result.CustomId)) result.CustomId = parsed.Value.Login.Id;
            }
        }

        var manualToken = CleanText(creds?.Read("codex.oauth.accessToken"));
        if (!string.IsNullOrEmpty(manualToken))
        {
            var claims = ReadJwtIdentity(manualToken);
            var acctId = CleanText(creds?.Read("codex.oauth.accountId")) ?? claims.AccountId;
            var email = claims.AccountId == null || string.Equals(claims.AccountId, acctId, StringComparison.OrdinalIgnoreCase)
                ? claims.Email
                : null;
            var login = new CodexLogin(manualToken, acctId);
            result.Add(login, email, name: "手动配置", prefer: true);
            if (string.IsNullOrEmpty(result.CustomId)) result.CustomId = login.Id;
        }

        return result;
    }

    public static (string? AccountId, string? Email) ReadJwtIdentity(string? token)
    {
        if (string.IsNullOrWhiteSpace(token)) return (null, null);
        var parts = token.Split('.');
        if (parts.Length != 3) return (null, null);
        try
        {
            var b64 = parts[1].Replace('-', '+').Replace('_', '/');
            var pad = (4 - (b64.Length % 4)) % 4;
            if (pad > 0) b64 += new string('=', pad);
            var bytes = Convert.FromBase64String(b64);
            using var doc = JsonDocument.Parse(bytes);
            var root = doc.RootElement;
            if (root.ValueKind != JsonValueKind.Object) return (null, null);
            string? acctId = null;
            if (root.TryGetProperty("https://api.openai.com/auth", out var auth) && auth.ValueKind == JsonValueKind.Object
                && auth.TryGetProperty("chatgpt_account_id", out var aidEl) && aidEl.ValueKind == JsonValueKind.String)
            {
                acctId = CleanText(aidEl.GetString());
            }
            string? email = null;
            if (root.TryGetProperty("email", out var emEl) && emEl.ValueKind == JsonValueKind.String)
                email = CleanText(emEl.GetString());
            return (acctId, email);
        }
        catch
        {
            return (null, null);
        }
    }

    public static (CodexLogin Login, string? Email)? ReadAuthFile(string authJsonPath)
    {
        try
        {
            var fi = new FileInfo(authJsonPath);
            if (!fi.Exists || fi.Length <= 0 || fi.Length > MaxJsonBytes) return null;
            using var doc = JsonDocument.Parse(File.ReadAllBytes(authJsonPath));
            var root = doc.RootElement;
            if (root.ValueKind != JsonValueKind.Object) return null;

            var tokens = root.TryGetProperty("tokens", out var tObj) && tObj.ValueKind == JsonValueKind.Object
                ? tObj
                : root;
            var access = GetStr(tokens, "access_token") ?? GetStr(root, "OPENAI_API_KEY");
            if (string.IsNullOrEmpty(access)) return null;

            var claims = ReadJwtIdentity(GetStr(tokens, "id_token"));
            var acctId = GetStr(tokens, "account_id") ?? claims.AccountId;
            var email = string.IsNullOrEmpty(claims.AccountId) || string.Equals(claims.AccountId, acctId, StringComparison.OrdinalIgnoreCase)
                ? claims.Email
                : null;
            return (new CodexLogin(access, acctId), email);
        }
        catch
        {
            return null;
        }
    }

    private static void TryAddAiSwitcherProfiles(CodexLogins result)
    {
        var userProfile = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
        var appData = Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData);
        var localAppData = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
        var profileRoot = Path.Combine(userProfile, ".aisw");
        if (!Directory.Exists(profileRoot)) return;

        string? switcherDir = null;
        foreach (var candidate in new[]
        {
            Path.Combine(appData, "AI Switcher"),
            Path.Combine(localAppData, "AI Switcher"),
            Path.Combine(userProfile, "Library", "Application Support", "AI Switcher")
        })
        {
            if (File.Exists(Path.Combine(candidate, "accounts.json")))
            {
                switcherDir = Path.GetFullPath(candidate);
                break;
            }
        }
        if (switcherDir is null) return;

        try
        {
            var manifestPath = Path.Combine(switcherDir, "accounts.json");
            var mfi = new FileInfo(manifestPath);
            if (!mfi.Exists || mfi.Length <= 0 || mfi.Length > MaxManifestBytes) return;

            var homes = new Dictionary<Guid, string>();
            foreach (var dir in Directory.EnumerateDirectories(profileRoot))
            {
                var markerPath = Path.Combine(dir, "ai-switcher-profile.json");
                if (!File.Exists(markerPath)) continue;
                try
                {
                    var markerFi = new FileInfo(markerPath);
                    if (markerFi.Length <= 0 || markerFi.Length > MaxJsonBytes) continue;
                    using var mDoc = JsonDocument.Parse(File.ReadAllBytes(markerPath));
                    var mr = mDoc.RootElement;
                    var rootStr = GetStr(mr, "root");
                    var idStr = GetStr(mr, "id");
                    if (rootStr is null || idStr is null || !Guid.TryParse(idStr, out var uuid)) continue;
                    if (!string.Equals(Path.GetFullPath(rootStr), switcherDir, StringComparison.OrdinalIgnoreCase)) continue;
                    homes[uuid] = dir;
                }
                catch { }
            }

            using var doc = JsonDocument.Parse(File.ReadAllBytes(manifestPath));
            var root = doc.RootElement;
            if (!root.TryGetProperty("accounts", out var accts) || accts.ValueKind != JsonValueKind.Array) return;
            Guid? lastOpened = Guid.TryParse(GetStr(root, "lastOpenedID"), out var lo) ? lo : null;

            foreach (var item in accts.EnumerateArray())
            {
                if (item.ValueKind != JsonValueKind.Object) continue;
                if (!Guid.TryParse(GetStr(item, "id"), out var uuid)) continue;
                if (!homes.TryGetValue(uuid, out var homeDir)) continue;
                if (item.TryGetProperty("desktopSignInPending", out var pend) && pend.ValueKind == JsonValueKind.True) continue;
                if (!item.TryGetProperty("desktopCodexConnection", out var conn) || conn.ValueKind != JsonValueKind.Object) continue;
                if (!conn.TryGetProperty("identity", out var ident) || ident.ValueKind != JsonValueKind.Object) continue;
                var confirmed = GetStr(ident, "accountId");
                if (string.IsNullOrEmpty(confirmed)) continue;

                var read = ReadAuthFile(Path.Combine(homeDir, "auth.json"));
                if (read is null || !string.Equals(read.Value.Login.AccountId, confirmed, StringComparison.OrdinalIgnoreCase))
                    continue;

                var label = CodexAccount.CleanNote(GetStr(item, "name"));
                var email = read.Value.Email ?? GetStr(ident, "email");
                var color = GetStr(item, "color");
                result.Add(read.Value.Login, email, label, color, uuid);
                if (lastOpened.HasValue && uuid == lastOpened.Value)
                    result.RecentId = read.Value.Login.Id;
            }
        }
        catch { }
    }

    private static string? GetStr(JsonElement obj, string prop) =>
        obj.TryGetProperty(prop, out var el) && el.ValueKind == JsonValueKind.String ? CleanText(el.GetString()) : null;

    private static string? CleanText(string? s)
    {
        if (string.IsNullOrWhiteSpace(s)) return null;
        var t = s.Trim();
        return t.Length == 0 ? null : t;
    }
}
