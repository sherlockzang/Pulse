namespace Pulse.Core.Domain;

/// <summary>Reads a project folder the way a person would name it. Same rules as macOS, plus the places Windows and WSL keep projects.</summary>
public static class ProjectFolder
{
    private static readonly HashSet<string> Generic = new(StringComparer.OrdinalIgnoreCase)
        { "app", "work", "src", "source", "repo", "code", "project", "workspace" };
    private static readonly HashSet<string> Shared = new(StringComparer.OrdinalIgnoreCase)
        { "documents", "desktop", "downloads", "developer", "projects", "codex", "repos", "github", "dev", "onedrive" };

    /// <summary>DeepSeek Harness keeps every session without a chosen project here.</summary>
    public static bool IsDefault(string path)
    {
        var parts = Parts(path);
        return parts.Length >= 2
            && string.Equals(parts[^1], "default-workspace", StringComparison.OrdinalIgnoreCase)
            && string.Equals(parts[^2], "deepseek-harness", StringComparison.OrdinalIgnoreCase);
    }

    /// <summary>The folder's own name. A folder such as <c>work\app</c> goes by the nearest parent that tells it apart, if there is one.</summary>
    public static string Name(string path)
    {
        var parts = Parts(path);
        if (parts.Length == 0) return path;
        var index = Array.FindLastIndex(parts, p => !Generic.Contains(p));
        return index >= FirstUsefulParent(parts) && index < parts.Length - 1
            && !Shared.Contains(parts[index]) && parts[index].Any(char.IsLetter) ? parts[index] : parts[^1];
    }

    /// <summary>Skips the drive, the WSL distribution and the name of the user, which say nothing about the project.</summary>
    private static int FirstUsefulParent(string[] parts)
    {
        var home = Array.FindIndex(parts, p => string.Equals(p, "Users", StringComparison.OrdinalIgnoreCase) || string.Equals(p, "home", StringComparison.OrdinalIgnoreCase));
        if (home >= 0) return home + 2;
        return parts[0].EndsWith(':') ? 1 : 2;
    }

    private static string[] Parts(string path) => path.Trim().Split(['/', '\\'], StringSplitOptions.RemoveEmptyEntries);
}
