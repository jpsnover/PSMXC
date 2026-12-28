using System.Text.Json.Nodes;

namespace Microsoft.PowerShell.Mxc.Runtime;

/// <summary>
/// What a folder of this computer is called in a WSL container, which has the granted ones under /mnt/&lt;drive&gt; with
/// the names as the disk spells them, and is Linux: there another case is another name (docs/design.md D58).
/// </summary>
internal static class WslcPaths
{
    internal static bool Applies(MxcPolicy policy) => OperatingSystem.IsWindows() && policy.Containment.Equals("wslc", StringComparison.OrdinalIgnoreCase);

    /// <summary>A path of the container's own, such as /opt.</summary>
    internal static bool IsInContainer(string path) => path.StartsWith('/') && !path.StartsWith("//", StringComparison.Ordinal);

    /// <summary>C:\work\a is /mnt/c/work/a.</summary>
    internal static string Mount(string path) =>
        path.Length > 1 && path[1] == ':' ? ("/mnt/" + char.ToLowerInvariant(path[0]) + path[2..].Replace('\\', '/')).TrimEnd('/') : path;

    /// <summary>
    /// A file or folder of this computer, as the container knows it. One that isn't granted by that name is not there
    /// either, and the container says so.
    /// </summary>
    internal static string ToContainer(MxcPolicy policy, string path)
    {
        var folder = Directory.Exists(path) ? path : Path.GetDirectoryName(path) ?? path;
        var spelled = folder;
        // The request has the spelling that the mounts are made with, and only that one is right.
        try { spelled = Folder(MxcServices.Get<IMxcPolicyService>().ToMxcJson(policy, new MxcProcessSpec(":", folder, new Dictionary<string, string>()))) ?? folder; }
        catch (MxcException) { /* The policy does not grant it or is not valid, and then the launch or the container says so. */ }
        if (folder != path)
        {
            var name = Path.GetFileName(path);
            try
            {
                var any = new EnumerationOptions { MatchType = MatchType.Simple, MatchCasing = MatchCasing.CaseInsensitive, AttributesToSkip = 0 };
                var found = Directory.EnumerateFileSystemEntries(spelled, name, any).Select(Path.GetFileName).ToList();
                if (!found.Contains(name) && found is [{ } only]) name = only;
            }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException) { /* The name stays as it was given. If it is wrong, the container does not find it and says so. */ }
            spelled = Path.Combine(spelled, name);
        }
        return Mount(spelled);
    }

    internal static string? Folder(string json) => (string?)JsonNode.Parse(json)?["process"]?["cwd"];

    /// <summary>
    /// The folder of this computer that a container's path is, or null when it is none. The path comes from the
    /// container, so a name that Windows would read as something else is none.
    /// </summary>
    internal static string? ToHost(string path)
    {
        if (!path.StartsWith("/mnt/", StringComparison.Ordinal) || path.Length < 6 || !char.IsAsciiLetterLower(path[5]) || (path.Length > 6 && path[6] != '/')) return null;
        var names = path.Length > 7 ? path[7..].Split('/') : Array.Empty<string>();
        if (names.Any(static n => n.Length == 0 || n[^1] is '.' or ' ' || n.Any(static c => c < ' ' || "\\:*?\"<>|".Contains(c)))) return null;
        return char.ToUpperInvariant(path[5]) + @":\" + string.Join('\\', names);
    }
}
