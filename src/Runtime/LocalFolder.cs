namespace Microsoft.PowerShell.Mxc.Runtime;

/// <summary>
/// Tells whether a path that a container names is a folder on this machine, without ever touching one that is not: just
/// looking at a share or an automounted folder connects to a server of the container's choice, as the user. A link can
/// lead there too, so links are read one by one and never followed blindly.
/// </summary>
internal static class LocalFolder
{
    private const int MaxLinks = 40;
    private static readonly StringComparison s_paths = OperatingSystem.IsLinux() ? StringComparison.Ordinal : StringComparison.OrdinalIgnoreCase;

    // Replaced by tests, which cannot mount a share or, on Windows, make a link to one.
    internal static Func<string, string?> LinkTarget { get; set; } = static path => new DirectoryInfo(path).LinkTarget;
    internal static Func<string, string?> FileSystem { get; set; } = OperatingSystem.IsLinux() ? LinuxFileSystem : OtherFileSystem;

    internal static bool Exists(string path)
    {
        try { return Resolve(path) is { } real && Directory.Exists(real); }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or ArgumentException or NotSupportedException) { return false; }
    }

    /// <summary>The path without links; null when it leaves this machine or cannot be told.</summary>
    internal static string? Resolve(string path)
    {
        if (!IsLocalForm(path)) return null;
        var at = Path.GetPathRoot(path)!;
        if (IsRemote(at)) return null;
        var left = new Stack<string>(Parts(path[at.Length..]).Reverse());
        for (var links = 0; left.TryPop(out var name);)
        {
            if (name == ".") continue;
            if (name == "..") { at = Path.GetDirectoryName(at) ?? at; continue; }
            var next = Path.Combine(at, name);
            if (IsRemote(next)) return null;    // before the first look at it
            if (LinkTarget(next) is not { } target) { at = next; continue; }
            if (++links > MaxLinks) return null;
            // A junction can lead to \??\Volume{...}\folder or \??\UNC\server\share. .NET drops the prefix, and what is left
            // looks relative though Windows goes elsewhere. So on Windows a relative target is refused, a real one too.
            if (OperatingSystem.IsWindows() || Path.IsPathRooted(target))
            {
                if (!IsLocalForm(target)) return null;
                at = Path.GetPathRoot(target)!;
                if (IsRemote(at)) return null;
                target = target[at.Length..];
            }
            foreach (var part in Parts(target).Reverse()) left.Push(part);
        }
        return at;
    }

    private static string[] Parts(string path) =>
        path.Split(new[] { Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar }, StringSplitOptions.RemoveEmptyEntries);

    /// <summary>Not relative, not a share and not a device.</summary>
    private static bool IsLocalForm(string path) =>
        Path.IsPathFullyQualified(path) && !path.StartsWith("//", StringComparison.Ordinal) && !path.StartsWith('\\') && !path.Any(char.IsControl);

    /// <summary>
    /// True for file systems of other machines, for automounters, and for file systems a program provides, because any
    /// of those may be a remote one. 9p is not among them: it is how WSL shows the drives of this machine.
    /// </summary>
    private static bool IsRemote(string path) => FileSystem(path) is not { } type
        || type is "autofs" or "nfs" or "nfs4" or "cifs" or "smb" or "smb2" or "smb3" or "smbfs" or "afpfs" or "webdav" or "ftp" or "afs" or "ceph"
            or "coda" or "ncpfs" or "lustre" or "ocfs2" or "gfs2" or "macfuse" or "osxfuse"
        || type.StartsWith("fuse.", StringComparison.Ordinal);

    /// <summary>The type of the file system a path is on, from the kernel's list, so that nothing on it is touched.</summary>
    private static string? LinuxFileSystem(string path)
    {
        (string Point, string? Type) best = ("", null);
        foreach (var line in File.ReadLines("/proc/self/mountinfo"))
        {
            // id parent major:minor root point options [tags...] - type source options
            var fields = line.Split(' ');
            var dash = Array.IndexOf(fields, "-", 6);
            if (dash < 0 || dash + 1 >= fields.Length) continue;
            var point = Unescape(fields[4]);
            // The last one mounted on a folder hides the others.
            if (point.Length >= best.Point.Length && IsOn(path, point)) best = (point, fields[dash + 1]);
        }
        return best.Type;
    }

    /// <summary>The kernel writes a space, a tab, a line break and a backslash as three octal digits.</summary>
    internal static string Unescape(string field) =>
        field.Replace(@"\040", " ").Replace(@"\011", "\t").Replace(@"\012", "\n").Replace(@"\134", @"\");

    private static string? OtherFileSystem(string path)
    {
        if (OperatingSystem.IsWindows())
        {
            var type = new DriveInfo(path[..1]).DriveType;
            return type is DriveType.Network or DriveType.NoRootDirectory or DriveType.Unknown ? null : type.ToString();
        }
        // Asks only about the folder it is mounted on, which does not make an automounter connect.
        var on = Environment.GetLogicalDrives().Where(p => IsOn(path, p)).MaxBy(static p => p.Length);
        return on is null ? null : new DriveInfo(on).DriveFormat;
    }

    private static bool IsOn(string path, string point) =>
        path.StartsWith(point, s_paths) && (path.Length == point.Length || point.EndsWith('/') || path[point.Length] == '/');
}
