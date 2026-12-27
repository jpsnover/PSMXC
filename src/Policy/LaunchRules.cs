namespace Microsoft.PowerShell.Mxc;

/// <summary>
/// Links a container can leave behind (docs/design.md D41). MXC opens the paths of a policy at each launch and follows
/// what it finds, so a link put below a writable folder by one container would open its target for the next.
/// </summary>
internal static class LaunchRules
{
    /// <summary>
    /// Throws when a rule's path goes through a link that lies in a folder the policy makes writable. Nothing lifts
    /// this: the link may not be the user's own.
    /// </summary>
    public static void RefuseWritableLinks(MxcPolicy policy)
    {
        // Another case may be the same folder on this disk, and here that is reason enough.
        var rules = new FileRuleSet(policy, grantsInAnyCase: true);
        foreach (var (field, paths) in new[]
        {
            ("filesystem.deniedPaths", policy.DeniedPaths),
            ("filesystem.readonlyPaths", policy.ReadOnlyPaths),
            ("filesystem.readwritePaths", policy.ReadWritePaths),
        })
            foreach (var written in paths)
            {
                if (Follow(written, out var links) is null && links.Count == 0) continue;
                var link = links.FirstOrDefault(l => HostFolders.Above(l).Any(f => rules.Evaluate(f).Level == FileAccessLevel.Write));
                if (link is not null)
                    throw new MxcException("MxcRuleThroughWritableLink",
                        $"MXC policy '{policy}' is refused: the rule '{written}' ({field}) goes through the link '{link}', which is in a folder the policy makes writable, so a container could have made or changed it. " +
                        "Check where it leads. If that is what you meant, write the real path in the rule instead.", field, policy);
            }
    }

    /// <summary>
    /// The policy without the read-write grants that only repeat a wider one: no rule of another kind lies between,
    /// and the inner path brings no link the wider one does not. A folder inside the wider grant can be swapped for a
    /// link while the container runs, and a path that is not sent cannot then be followed.
    /// </summary>
    public static MxcPolicy WithoutRepeatedGrants(MxcPolicy policy)
    {
        if (policy.ReadWritePaths.Count < 2) return policy;
        var grants = policy.ReadWritePaths.Select(p => (Path: Follow(p, out var links), Links: links)).ToList();
        var others = policy.ReadOnlyPaths.Concat(policy.DeniedPaths)
            .Select(p => Follow(p, out _) ?? p).ToList();
        bool Repeats(int inner) => grants[inner] is ({ } path, var links) && grants.Any(wider =>
            wider.Path is { } folder && !string.Equals(path, folder, PathRules.Comparison) && PathRules.IsUnder(path, folder)
            && links.All(l => wider.Links.Contains(l, PathRules.Comparer))
            && !others.Any(other => PathRules.IsUnder(path, other) && PathRules.IsUnder(other, folder)));

        var repeated = Enumerable.Range(0, grants.Count).Where(Repeats).ToHashSet();
        if (repeated.Count == 0) return policy;
        var result = policy.Clone();
        result.ReadWritePaths.Clear();
        result.ReadWritePaths.AddRange(policy.ReadWritePaths.Where((_, i) => !repeated.Contains(i)));
        return result;
    }

    /// <summary>Where a rule's path leads, or null, and the links on the way there.</summary>
    private static string? Follow(string written, out List<string> links)
    {
        links = new List<string>();
        return PathRules.Problem(written, out var normalized, allowRoot: true) is null ? PathRules.Physical(normalized, links) : null;
    }
}
