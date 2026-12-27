using System.Runtime.CompilerServices;

namespace Microsoft.PowerShell.Mxc;

/// <summary>
/// What MXC runs on the host by looking along PATH (docs/design.md D34), which it does on Linux only as far as is
/// known. A container that can put a file of such a name in a folder searched first has it run outside any container.
/// </summary>
internal static class HostPrograms
{
    // Everything MXC 1.3.0 was seen to look up for a Bubblewrap launch; a test logs a launch and checks the list.
    // lxc-ls is not here: only listing the backends runs it, and that run of ours searches these folders alone.
    public static readonly string[] Names =
        { "bwrap", "slirp4netns", "iptables", "ip6tables", "iptables-restore", "ip6tables-restore", "ip", "nsenter", "unshare", "sh", "sleep" };

    // Where MXC looks for one that PATH does not have.
    private static readonly string[] s_system = { "/usr/local/sbin", "/usr/local/bin", "/usr/sbin", "/usr/bin", "/sbin", "/bin" };

    /// <param name="Folders">Every folder whose files could be run, in the order searched.</param>
    /// <param name="Programs">The files found, any of which may be a link.</param>
    /// <param name="Found">The folders of PATH up to the one with the last program found, and the system's.</param>
    /// <param name="Beyond">The rest of PATH, searched only because a program is missing.</param>
    /// <param name="Missing">The programs PATH does not have.</param>
    public sealed record Result(List<string> Folders, List<string> Programs, List<string> Found, List<string> Beyond, List<string> Missing);

    private static readonly ConditionalWeakTable<object, Result> s_shared = new();

    /// <summary>One search serves a whole call on the policy service.</summary>
    public static Result Search() => LinkLookups.Sharing is { } call ? s_shared.GetValue(call, _ => Look()) : Look();

    private static Result Look()
    {
        var folders = new List<string>();
        var programs = new List<string>();
        var missing = Names.ToList();
        if (!OperatingSystem.IsLinux()) return new(folders, programs, new(), new(), new());

        var needed = 0;
        // MXC passes over entries that are not full paths.
        foreach (var folder in (Environment.GetEnvironmentVariable("PATH") ?? "").Split(':', StringSplitOptions.RemoveEmptyEntries)
                     .Where(Path.IsPathFullyQualified))
        {
            if (missing.Count == 0) break;
            folders.Add(folder);
            foreach (var name in missing.ToList())
            {
                var file = Path.Combine(folder, name);
                if (!IsProgram(file)) continue;
                programs.Add(file);
                missing.Remove(name);
                needed = folders.Count;
            }
        }

        foreach (var name in missing)
            if (s_system.Select(f => Path.Combine(f, name)).FirstOrDefault(IsProgram) is { } file) programs.Add(file);
        var found = folders.Take(needed).Union(s_system, StringComparer.Ordinal).ToList();
        var beyond = folders.Skip(needed).Except(found, StringComparer.Ordinal).ToList();
        folders.AddRange(s_system.Except(folders, StringComparer.Ordinal).ToList());
        return new(folders, programs, found, beyond, missing);
    }

    // One that cannot be executed is passed over, and the search goes on.
    private static bool IsProgram(string file)
    {
        try
        {
            return !OperatingSystem.IsWindows() && File.Exists(file)
                && (File.GetUnixFileMode(file) & (UnixFileMode.UserExecute | UnixFileMode.GroupExecute | UnixFileMode.OtherExecute)) != 0;
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { return false; }
    }
}
