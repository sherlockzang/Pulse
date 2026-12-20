namespace Pulse.Windows.Services.Paths;

/// <summary>
/// Pure cross-platform WSL path helpers (unit-tested on any OS via linked compilation).
/// </summary>
public static class WslPathHelpers
{
    public sealed record WslDistroInfo(string Name, int Version, bool IsDefault, string? UserHome = null);

    public static IReadOnlyList<WslDistroInfo> ParseWslListVerbose(byte[] rawUtf16Output, bool runningOnly = true)
    {
        if (rawUtf16Output.Length == 0) return [];
        // wsl.exe -l -v emits UTF-16LE (often with BOM and NUL padding)
        var text = global::System.Text.Encoding.Unicode.GetString(rawUtf16Output)
            .Replace("\0", "")
            .TrimStart('\uFEFF');

        var list = new List<WslDistroInfo>();
        var lines = text.Split(['\r', '\n'], StringSplitOptions.RemoveEmptyEntries);
        foreach (var raw in lines)
        {
            var line = raw.Trim();
            if (string.IsNullOrEmpty(line)) continue;
            if (line.StartsWith("NAME", StringComparison.OrdinalIgnoreCase)) continue;

            var isDefault = line.StartsWith('*');
            if (isDefault) line = line[1..].TrimStart();
            var parts = line.Split([' ', '\t'], StringSplitOptions.RemoveEmptyEntries);
            if (parts.Length < 3) continue;
            var name = parts[0];
            // Never cold-boot Docker helper VMs or unrelated container runtimes
            if (name.Equals("docker-desktop", StringComparison.OrdinalIgnoreCase)
                || name.Equals("docker-desktop-data", StringComparison.OrdinalIgnoreCase)
                || name.StartsWith("rancher-desktop", StringComparison.OrdinalIgnoreCase)
                || name.StartsWith("podman-machine", StringComparison.OrdinalIgnoreCase))
            {
                continue;
            }
            var state = parts[1];
            if (runningOnly && !string.Equals(state, "Running", StringComparison.OrdinalIgnoreCase))
                continue;
            var version = int.TryParse(parts[^1], out var v) ? v : 2;
            list.Add(new WslDistroInfo(name, version, isDefault));
        }

        return list.OrderByDescending(d => d.IsDefault).ThenBy(d => d.Name, StringComparer.OrdinalIgnoreCase).ToList();
    }

    public static string BuildUncPath(WslDistroInfo distro, string posixPath, bool preferWslLocalhost = true)
    {
        var trimmed = posixPath.TrimStart('/').Replace('/', '\\');
        var host = preferWslLocalhost || distro.Version == 1 ? "wsl.localhost" : "wsl$";
        return $@"\\{host}\{distro.Name}\{trimmed}";
    }

    /// <summary>
    /// If a transcript comes from \\wsl.localhost\&lt;distro&gt;\... or \\wsl$\&lt;distro&gt;\...
    /// and records a POSIX cwd like /home/user/repo, re-anchors it to the matching UNC prefix.
    /// Leaves Windows drive paths (C:\..., /C:/...) untouched.
    /// </summary>
    public static string? MapWslCwdToUnc(string? rawCwd, string sourceFilePath)
    {
        if (string.IsNullOrWhiteSpace(rawCwd)) return rawCwd;
        var prefix = ExtractWslUncRoot(sourceFilePath);
        if (prefix is null) return rawCwd;

        var trimmed = rawCwd.Trim();
        // Map WSL /mnt/<drive>/... back to Windows <DRIVE>:\... so project analytics stay unified
        if (trimmed.StartsWith("/mnt/", StringComparison.OrdinalIgnoreCase) && trimmed.Length >= 7
            && char.IsAsciiLetter(trimmed[5]) && (trimmed[6] == '/' || trimmed.Length == 6))
        {
            var drive = char.ToUpperInvariant(trimmed[5]);
            var rest = trimmed.Length > 6 ? trimmed[6..].TrimStart('/').Replace('/', '\\') : "";
            return string.IsNullOrEmpty(rest) ? $"{drive}:\\" : $"{drive}:\\{rest}";
        }
        // Skip Windows drive-letter paths (e.g., C:\proj or /C:/proj)
        if (trimmed.Length >= 2 && char.IsAsciiLetter(trimmed[0]) && trimmed[1] == ':') return trimmed;
        if (trimmed.Length >= 3 && trimmed[0] == '/' && char.IsAsciiLetter(trimmed[1]) && trimmed[2] == ':')
            return trimmed[1..].Replace('/', '\\');

        if (!trimmed.StartsWith('/')) return trimmed;
        return prefix + trimmed.TrimStart('/').Replace('/', '\\');
    }

    public static string? ExtractWslUncRoot(string path)
    {
        var norm = path.Replace('/', '\\');
        foreach (var marker in new[] { @"\\wsl.localhost\", @"\\wsl$\" })
        {
            if (!norm.StartsWith(marker, StringComparison.OrdinalIgnoreCase)) continue;
            var rest = norm[marker.Length..];
            var slash = rest.IndexOf('\\');
            if (slash > 0)
                return marker + rest[..slash] + @"\";
        }
        return null;
    }

    public static bool IsUncPath(string path) =>
        path.StartsWith(@"\\", StringComparison.Ordinal) || path.StartsWith("//", StringComparison.Ordinal);
}
