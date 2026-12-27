namespace Microsoft.PowerShell.Mxc;

/// <summary>
/// What a container can replace (docs/design.md D34). A rule protects files, not the name they have: a container that
/// can rename a folder above them can make its own at the same path. Tested in real containers: a granted folder whose
/// parent is not writable, a denied folder and a read-only rule cannot be renamed themselves; folders between a
/// read-write grant and such a rule can. A read-write grant inside another can be renamed: it is not sent to MXC (D41).
/// </summary>
internal static class HostFolders
{
    /// <summary>The first registered folder whose contents the container could change or replace, or null.</summary>
    public static MxcHostFolder? FindWritable(MxcPolicy policy)
    {
        // Whatever the disk, another case counts as the same folder here (D42).
        var rules = new FileRuleSet(policy, grantsInAnyCase: true);
        return MxcHostFolders.All.FirstOrDefault(f => Exposes(policy, rules, f.Path));
    }

    /// <summary>
    /// True when the folder is writable, has a writable folder anywhere above it or above a link on the way to it, or
    /// has a read-write grant below it. What cannot be resolved counts as writable, and so does a device path or a share
    /// of this machine: no rule can be written that way, so none can be compared with it.
    /// </summary>
    public static bool Exposes(MxcPolicy policy, FileRuleSet rules, string folder)
    {
        if (!Path.IsPathFullyQualified(folder) || PathRules.IsDevicePath(folder)) return true;
        // Windows resolves '..' as text. Elsewhere the walk climbs from where the links lead, as the kernel does.
        var full = Path.TrimEndingDirectorySeparator(OperatingSystem.IsWindows() ? Path.GetFullPath(folder) : folder);
        if (full.StartsWith(@"\\", StringComparison.Ordinal) && PathRules.ShareProblem(full) is not null) return true;
        var links = new List<string>();
        if (PathRules.Physical(full, links) is not { } physical) return true;
        bool Writable(string path) => rules.Evaluate(path).Level == FileAccessLevel.Write;
        if (Writable(physical) || links.Append(physical).SelectMany(Above).Any(Writable)) return true;

        foreach (var written in policy.ReadWritePaths)
        {
            if (PathRules.Problem(written, out var normalized, allowRoot: true) is not null) continue;
            var grant = PathRules.Physical(normalized) ?? normalized;
            var (level, denied) = rules.Evaluate(grant);
            // A read-only rule on the same folder wins; a grant that cannot be resolved has no rule of its own.
            if (!denied && level != FileAccessLevel.Read && PathRules.IsUnder(grant, physical, StringComparison.OrdinalIgnoreCase)) return true;
        }
        return false;
    }

    /// <summary>A warning for each deny and read-only rule whose path the container can take over.</summary>
    public static IEnumerable<string> RenameWarnings(MxcPolicy policy, FileRuleSet rules)
    {
        var protect = policy.DeniedPaths.Select(p => (Path: p, Kind: "deny"))
            .Concat(policy.ReadOnlyPaths.Select(p => (Path: p, Kind: "read-only rule")));
        foreach (var (path, kind) in protect)
        {
            if (PathRules.Problem(path, out var normalized) is not null) continue;
            if (PathRules.Physical(normalized) is not { } physical) continue;
            // A link that could be replaced needs no warning: the policy is refused for it (D41).
            var renamable = Above(physical).FirstOrDefault(rules.CanRename);
            if (renamable is not null)
                yield return $"The {kind} on '{path}' protects the files there now, not the path: the container can rename '{renamable}' and put its own files at that path.";
        }
    }

    /// <summary>The folders above a path, nearest first.</summary>
    public static IEnumerable<string> Above(string path)
    {
        for (var up = Path.GetDirectoryName(path); !string.IsNullOrEmpty(up); up = Path.GetDirectoryName(up))
            yield return up;
    }
}
