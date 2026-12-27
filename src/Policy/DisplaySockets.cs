namespace Microsoft.PowerShell.Mxc;

/// <summary>
/// docs/design.md D19. Bubblewrap has no UI policy, but a container without a display socket has no display,
/// clipboard or input to reach. A broad grant that happens to cover a socket folder gets that folder denied; a grant
/// that names the folder, or something inside it, is taken as meant and reported as a UI gap.
/// </summary>
internal static class DisplaySockets
{
    /// <returns>Folders to deny in the request, and folders the policy grants by name.</returns>
    public static (List<string> Deny, List<string> Named) Analyze(MxcPolicy policy)
    {
        var deny = new List<string>();
        var named = new List<string>();
        var restricted = policy.UiDisable || policy.Clipboard != MxcClipboard.All || !policy.UiInjection;
        if (!OperatingSystem.IsLinux() || !restricted
            || Backends.Resolve(policy.Containment, Backends.Current) != Backends.Bubblewrap)
            return (deny, named);

        var folders = new List<string> { "/tmp/.X11-unix", "/run/user", "/mnt/wslg" };
        var runtime = Environment.GetEnvironmentVariable("XDG_RUNTIME_DIR");
        if (!string.IsNullOrEmpty(runtime)) folders.Add(runtime);

        var rules = new FileRuleSet(policy);
        foreach (var folder in folders)
        {
            if (PathRules.Problem(folder, out var normalized) is not null || !Directory.Exists(normalized)) continue;
            if (PathRules.Physical(normalized) is not { } physical) continue;
            if (rules.Grants.Any(g => PathRules.IsUnder(g, physical) && rules.Evaluate(g).Level != FileAccessLevel.None))
                named.Add(physical);
            else if (rules.Evaluate(physical).Level != FileAccessLevel.None)
                deny.Add(physical);
        }
        return (deny.Distinct(PathRules.Comparer).ToList(), named.Distinct(PathRules.Comparer).ToList());
    }
}
