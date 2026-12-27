namespace Microsoft.PowerShell.Mxc;

/// <summary>
/// What is a link, and where to. One call on the policy service walks the same folders several times, so it asks once
/// for each and keeps the answers until it returns, and no longer: a link can change between two calls.
/// </summary>
internal static class LinkLookups
{
    [ThreadStatic] private static Dictionary<string, (bool Known, string? Target)>? t_shared;

    /// <summary>
    /// Set by tests only: links to see where there are none, by path, for targets that no real test link may have, such
    /// as a whole disk. An answer is taken here as if read from the disk, so it is shared and forgotten like one.
    /// </summary>
    internal static IReadOnlyDictionary<string, string>? Pretended { get; set; }

    /// <summary>Shares the answers on this thread until disposed. Nested use joins the outer one.</summary>
    public static Scope Share()
    {
        if (t_shared is not null) return default;
        // Ordinal: two spellings are two questions, which is only slower, and a folder may tell case apart.
        t_shared = new(StringComparer.Ordinal);
        return new Scope(true);
    }

    /// <summary>Something that lasts as long as the shared answers, to keep other findings of one call by; or null.</summary>
    public static object? Sharing => t_shared;

    public readonly struct Scope : IDisposable
    {
        private readonly bool _owner;
        public Scope(bool owner) => _owner = owner;
        public void Dispose() { if (_owner) t_shared = null; }
    }

    /// <summary>
    /// False when it cannot be told. <paramref name="target"/> is null unless there is a link at the path; on Windows
    /// it is the link's next step as a full path, elsewhere the text the link holds. A Windows link that leads to a
    /// device other than a disk's volume gives a device path, which is not to be looked at.
    /// </summary>
    public static bool TryTarget(string path, out string? target)
    {
        if (t_shared is null || !t_shared.TryGetValue(path, out var found))
        {
            found = Look(path);
            if (t_shared is not null) t_shared[path] = found;
        }
        target = found.Target;
        return found.Known;
    }

    /// <summary>Whether one look at a drive path shows that nothing on it is another name. Call only on Windows.</summary>
    public static bool IsOwnName(string path)
    {
        // No path on Windows holds '*', so these answers cannot be taken for those about links.
        var key = "*" + path;
        if (t_shared is not null && t_shared.TryGetValue(key, out var found)) return found.Known;
        var own = WindowsPaths.IsOwnName(path);
        if (t_shared is not null) t_shared[key] = (own, null);
        return own;
    }

    /// <summary>The folder a subst drive such as 'X:' stands for, or null. Call only on Windows.</summary>
    public static string? Subst(string drive)
    {
        // No path asked about above is a bare drive, so the two cannot be taken for each other.
        if (t_shared is not null && t_shared.TryGetValue(drive, out var found)) return found.Target;
        var target = WindowsPaths.SubstTarget(drive);
        if (t_shared is not null) t_shared[drive] = (true, target);
        return target;
    }

    private static (bool Known, string? Target) Look(string path)
    {
        if (Pretended is { } links && links.TryGetValue(path, out var told)) return (true, told);
        try
        {
            if (!OperatingSystem.IsWindows()) return (true, new FileInfo(path).LinkTarget);
            // Reading a link target opens the file. The attributes are cheaper, and say whether there is one to read.
            var file = new FileInfo(path);
            var attributes = Attributes(file);
            if (attributes is { } known && (known & FileAttributes.ReparsePoint) == 0) return (true, null);
            FileSystemInfo info = attributes is { } a && (a & FileAttributes.Directory) != 0 || attributes is null && Directory.Exists(path)
                ? new DirectoryInfo(path) : file;
            if (info.LinkTarget is not { } text) return (true, null);
            // .NET takes the '\\?\' off a target. What is left of one that names a volume or a device then reads as a
            // name under the current folder, so the link itself is asked.
            if (!Path.IsPathFullyQualified(text) || PathRules.IsDevicePath(text))
            {
                if (!WindowsPaths.TryAbsoluteTarget(path, out var absolute)) return (false, null);
                if (absolute is not null) return Named(path, absolute);
            }
            // One step at a time, so that every link on the way is seen.
            var next = info.ResolveLinkTarget(returnFinalTarget: false);
            return (next is not null, next?.FullName);
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { return (false, null); }
    }

    /// <summary>The path that a link's own target, such as '\??\Volume{...}\folder', stands for.</summary>
    private static (bool Known, string? Target) Named(string link, string absolute)
    {
        var prefixed = absolute.StartsWith(@"\??\", StringComparison.Ordinal) || absolute.StartsWith(@"\\?\", StringComparison.Ordinal);
        var name = prefixed ? absolute[4..] : absolute.TrimStart('\\');
        if (!prefixed || PathRules.DriveOrVolume().Match(name) is not { Success: true } disk)
            return (true, @"\\?\" + name);

        var below = name[disk.Length..].TrimStart('\\');
        if (disk.Value.EndsWith(':')) return (true, disk.Value + @"\" + below);
        // A volume is another name for a drive or a mounted folder, and rules are compared by those.
        if (WindowsPaths.VolumeMount(@"\\?\" + disk.Value + @"\") is not { } mount) return (false, null);
        // Where a volume is mounted in a folder and has no drive letter, that folder is its name, and not a link.
        if (below.Length == 0 && string.Equals(Path.TrimEndingDirectorySeparator(mount), link, StringComparison.OrdinalIgnoreCase))
            return (true, null);
        return (true, mount + below);
    }

    /// <summary>Null when the attributes cannot be read; then only asking for the link tells.</summary>
    private static FileAttributes? Attributes(FileInfo file)
    {
        try
        {
            var attributes = file.Attributes;
            // All bits set: there is nothing there, so there is no link either.
            return (int)attributes == -1 ? 0 : attributes;
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { return null; }
    }
}
