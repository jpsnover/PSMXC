using System.Text.Json;

namespace Microsoft.PowerShell.Mxc;

/// <summary>
/// What each backend will not enforce. The Windows process container, Bubblewrap and WSL container rows were checked
/// against real MXC 1.3.0; the others come from MXC's backend documentation and are reported conservatively.
/// </summary>
internal static class Enforcement
{
    public static List<MxcEnforcementGap> Analyze(MxcPolicy policy, string backend)
    {
        var gaps = new List<MxcEnforcementGap>();
        void Gap(string field, string reason) => gaps.Add(new MxcEnforcementGap(backend, field, reason));

        var local = Backends.PlatformOf(backend) == Backends.Current;
        // The policy as it would be on this backend.
        var target = policy.Clone();
        target.Containment = backend;
        var hasRules = policy.EgressAllow.Count > 0 || policy.EgressDeny.Count > 0;

        SectionGaps(policy, backend, Gap);
        if (local) PathGaps(policy, Gap);
        switch (backend)
        {
            case Backends.ProcessContainer:
                if (local) ProbeGaps(policy, Gap);
                break;

            case Backends.Bubblewrap:
                if (policy.IngressDefaultAllow) Gap("network.ingress.default", "Bubblewrap rejects ingress 'allow': the sandbox has its own network namespace");
                if (policy.HostLoopbackAllow) Gap("network.ingress.hostLoopback", "Bubblewrap rejects host loopback 'allow': the sandbox's loopback is not the host's");
                if (hasRules && local)
                {
                    var missing = new[] { "slirp4netns", "iptables", "ip", "nsenter" }.Where(t => !OnPath(t)).ToList();
                    if (missing.Count > 0) Gap("network.egress", $"network rules need {string.Join(", ", missing)}, which this machine does not have");
                }
                // Bubblewrap has no UI policy. ToMxcJson keeps display sockets out of reach unless the policy
                // grants one by name, and only then is the UI policy not in force (docs/design.md D19).
                if (local && DisplaySockets.Analyze(target).Named is [var socket, ..])
                    UiGaps(policy, Gap, $"Bubblewrap has no UI policy and the file rules grant the display socket folder {socket}");
                break;

            case Backends.Lxc:
                UiGaps(policy, Gap, "LXC has no documented UI policy");
                if (hasRules) Gap("network.egress", "CIDR and port rules are not verified on LXC");
                if (policy.IngressDefaultAllow) Gap("network.ingress.default", "ingress is not verified on LXC");
                if (policy.HostLoopbackAllow) Gap("network.ingress.hostLoopback", "ingress is not verified on LXC");
                break;

            case Backends.Seatbelt:
                if (policy.EgressAllow.Count > 0) Gap("network.egress.allow", "Seatbelt rejects CIDR and port rules; only the default allow or deny applies");
                if (policy.EgressDeny.Count > 0) Gap("network.egress.deny", "Seatbelt rejects CIDR and port rules; only the default allow or deny applies");
                if (policy.IngressDefaultAllow) Gap("network.ingress.default", "Seatbelt enforces ingress only partly");
                if (policy.HostLoopbackAllow) Gap("network.ingress.hostLoopback", "Seatbelt enforces ingress only partly");
                LostGrants(policy, "filesystem.readonlyPaths", policy.ReadOnlyPaths, Gap);
                LostGrants(policy, "filesystem.readwritePaths", policy.ReadWritePaths, Gap);
                break;

            case Backends.IsolationSession:
                foreach (var (field, reason) in SessionRefusals(policy)) Gap(field, reason);
                UiGaps(policy, Gap, "a session container does not enforce the UI policy");
                break;

            case Backends.Wslc:
                foreach (var (field, reason) in WslcRules.Refusals(target, local)) Gap(field, reason);
                if (policy.IngressDefaultAllow) Gap("network.ingress.default", "a WSL container accepts connections only through port mappings");
                UiGaps(policy, Gap, "WSL containers do not enforce the UI policy");
                break;

            case Backends.MicroVm:
                // No UI gaps: the guest is a VM with no display, clipboard or input of this machine's.
                foreach (var (field, reason) in MicroVmRules.Refusals(target, local)) Gap(field, reason);
                foreach (var (field, reason) in MicroVmRules.Unverified(policy)) Gap(field, reason);
                break;
        }
        return gaps;
    }

    /// <summary>
    /// What MXC's isolation session backend does not start at all, checked with MXC 1.3.0's validation. Unlike what is
    /// merely not enforced, no launch can accept these.
    /// </summary>
    public static IEnumerable<(string Field, string Reason)> SessionRefusals(MxcPolicy policy)
    {
        const string Files = "a session container takes no file rules, and MXC does not start one that has any (-AllowUnenforced does not change that)";
        const string Network = "a session container cannot restrict networking, and MXC does not start one unless all of it is allowed (-AllowUnenforced does not change that)";
        if (policy.ReadOnlyPaths.Count > 0) yield return ("filesystem.readonlyPaths", Files);
        if (policy.ReadWritePaths.Count > 0) yield return ("filesystem.readwritePaths", Files);
        if (policy.DeniedPaths.Count > 0) yield return ("filesystem.deniedPaths", Files);
        if (!policy.EgressDefaultAllow) yield return ("network.egress.default", Network);
        if (policy.EgressDeny.Count > 0) yield return ("network.egress.deny", Network);
        if (policy.EgressAllow.Count > 0) yield return ("network.egress.allow", Network);
        if (!policy.IngressDefaultAllow) yield return ("network.ingress.default", Network);
        if (!policy.HostLoopbackAllow) yield return ("network.ingress.hostLoopback", Network);
    }

    /// <summary>
    /// A grant whose links cannot be followed may lead anywhere, a volume root included. A deny does not hold for what
    /// is reached through a network share; shares known to be this machine are refused, and of no other can we tell
    /// that it is not this machine under another name (docs/design.md D30).
    /// </summary>
    private static void PathGaps(MxcPolicy policy, Action<string, string> gap)
    {
        var grants = policy.ReadOnlyPaths.Select(p => (Field: "filesystem.readonlyPaths", Path: p, Place: PathRules.Locate(p, out _)))
            .Concat(policy.ReadWritePaths.Select(p => (Field: "filesystem.readwritePaths", Path: p, Place: PathRules.Locate(p, out _))))
            .ToList();
        foreach (var grant in grants.Where(g => g.Place == PathPlace.Unknown))
            gap(grant.Field, $"'{grant.Path}' cannot be followed to where it leads, so what it grants is not known");
        if (OperatingSystem.IsLinux()) CaseGaps(policy, gap);

        if (policy.DeniedPaths.Count == 0) return;
        foreach (var path in policy.DeniedPaths)
        {
            var place = PathRules.Locate(path, out _);
            if (place == PathPlace.Share) gap("filesystem.deniedPaths", $"'{path}' is on a network share, where a deny is not known to be enforced");
            if (place == PathPlace.Unknown) gap("filesystem.deniedPaths", $"'{path}' cannot be followed to where it leads, so a deny on it is not known to be enforced");
        }
        if (grants.FirstOrDefault(g => g.Place != PathPlace.Local) is { Path: { } other })
            gap("filesystem.deniedPaths", $"a deny is not known to hold for files reached through the grant '{other}', which is on a network share or cannot be followed");
    }
    /// <summary>A deny, or a read-only rule inside a read-write grant, where another spelling gets around it (D42).</summary>
    private static void CaseGaps(MxcPolicy policy, Action<string, string> gap)
    {
        static string? Resolve(string path) =>
            PathRules.Problem(path, out var normalized, allowRoot: true) is null ? PathRules.Physical(normalized) ?? normalized : null;
        var writable = policy.ReadWritePaths.Select(Resolve).OfType<string>().ToList();
        bool Restricts(string readOnly) => Resolve(readOnly) is { } path
            && writable.Any(folder => PathRules.IsUnder(path, folder, StringComparison.OrdinalIgnoreCase));

        var rules = policy.DeniedPaths.Select(p => (Field: "filesystem.deniedPaths", Path: p, Kind: "a deny"))
            .Concat(policy.ReadOnlyPaths.Where(Restricts).Select(p => (Field: "filesystem.readonlyPaths", Path: p, Kind: "a read-only rule")));
        foreach (var (field, path, kind) in rules)
            if (Resolve(path) is { } physical && CaseRules.MayIgnoreCase(physical))
                gap(field, $"'{path}' is on a disk that ignores case, or may be, where another spelling of the path gets around {kind}");
    }

    private static void UiGaps(MxcPolicy policy, Action<string, string> gap, string reason)
    {
        if (policy.UiDisable) gap("ui.disable", reason);
        if (policy.Clipboard != MxcClipboard.All) gap("ui.clipboard", reason);
        if (!policy.UiInjection) gap("ui.injection", reason);
    }

    private static void SectionGaps(MxcPolicy policy, string backend, Action<string, string> gap)
    {
        if (backend != Backends.ProcessContainer)
        {
            if (policy.Capabilities.Count > 0) gap("processContainer.capabilities", "capabilities exist only in the Windows process container");
            else if (policy.ExtensionJson.ContainsKey("processContainer")) gap("processContainer", "this section applies only to the Windows process container");
        }
        foreach (var section in new[] { "seatbelt", "lxc", "wslc", "microvm" })
            if (backend != section && policy.ExtensionJson.ContainsKey(section)) gap(section, $"this section applies only to {section}");
    }

    private static void ProbeGaps(MxcPolicy policy, Action<string, string> gap)
    {
        // A probe that failed is warned about in Warnings.
        if (Executor.Probe(out _) is not { ValueKind: JsonValueKind.Object } probe || !probe.TryGetProperty("probes", out var probes)) return;
        bool Lacks(string name) => probes.TryGetProperty(name, out var v) && v.ValueKind == JsonValueKind.False;
        if (policy.DeniedPaths.Count > 0 && Lacks("baseContainerSupportsDenyPaths"))
            gap("filesystem.deniedPaths", "this Windows build cannot deny paths");
        if (policy.HostLoopbackAllow && Lacks("baseContainerSupportsIngressHostLoopbackAllow"))
            gap("network.ingress.hostLoopback", "this Windows build cannot allow host loopback");
    }

    private static bool OnPath(string tool) =>
        (Environment.GetEnvironmentVariable("PATH") ?? "").Split(Path.PathSeparator, StringSplitOptions.RemoveEmptyEntries)
            .Concat(new[] { "/usr/sbin", "/sbin", "/usr/bin", "/bin" })
            .Any(d => Path.IsPathFullyQualified(d) && File.Exists(Path.Combine(d, tool)));

    // Seatbelt applies denies over everything, so a grant below a denied folder is lost.
    private static void LostGrants(MxcPolicy policy, string field, List<string> grants, Action<string, string> gap)
    {
        foreach (var grant in grants)
            foreach (var deny in policy.DeniedPaths)
                if (Below(grant, deny))
                    gap(field, $"Seatbelt denies win, so '{grant}' stays denied by '{deny}'");
    }

    private static bool Below(string path, string folder) =>
        PathRules.Problem(path, out var p) is null && PathRules.Problem(folder, out var f) is null
        && !string.Equals(p, f, PathRules.Comparison) && PathRules.IsUnder(p, f);

    /// <summary>Things that are enforced as written but are probably not what the author meant.</summary>
    public static List<string> Warnings(MxcPolicy policy, string backend, object? profile)
    {
        using var shared = LinkLookups.Share();
        var warnings = new List<string>();
        var target = policy.Clone();
        target.Containment = backend;
        var rules = new FileRuleSet(target);
        var denyWins = backend == Backends.Seatbelt;
        // A read-write grant on a share is allowed, with a warning, not a gap (docs/design.md D30, D34).
        if (OperatingSystem.IsWindows() && Backends.PlatformOf(backend) == MxcPlatform.Windows)
        {
            var readOnly = backend == Backends.ProcessContainer && policy.ReadOnlyPaths.Count > 0
                ? " A read-only rule does not hold for files reached that way." : "";
            foreach (var path in policy.ReadWritePaths.Where(p => PathRules.Locate(p, out _) == PathPlace.Share))
                warnings.Add($"'{path}' is a read-write grant on a network share. If that share is this machine under another name, contained code can change local files through it, including those in the folders this shell trusts.{readOnly}");
        }
        foreach (var grant in policy.ReadOnlyPaths.Concat(policy.ReadWritePaths))
            foreach (var deny in policy.DeniedPaths)
                if (!denyWins && Below(grant, deny))
                    warnings.Add($"'{grant}' is granted inside the denied path '{deny}': the more specific rule wins, so it is accessible.");

        if (Backends.Current == MxcPlatform.Linux && backend == Backends.Bubblewrap)
            foreach (var grant in policy.ReadOnlyPaths.Concat(policy.ReadWritePaths))
                if (!Path.Exists(grant))
                    warnings.Add($"'{grant}' does not exist: Bubblewrap refuses to start a container with a grant on a missing path.");

        if (OperatingSystem.IsWindows() && backend == Backends.Wslc)
            foreach (var grant in policy.ReadOnlyPaths.Concat(policy.ReadWritePaths))
                if (!grant.StartsWith(@"\\", StringComparison.Ordinal) && !Path.Exists(grant))
                    warnings.Add($"'{grant}' does not exist: a WSL container makes a folder of that name on this machine.");

        if (OperatingSystem.IsWindows() && backend == Backends.ProcessContainer && (policy.DeniedPaths.Count > 0 || policy.HostLoopbackAllow))
        {
            Executor.Probe(out var unprobed);
            if (unprobed is not null)
                warnings.Add($"Whether this Windows build can deny paths and allow host loopback was not checked: {unprobed}. The launch itself still refuses what it cannot do.");
        }

        warnings.AddRange(HostFolders.RenameWarnings(policy, rules));
        // The same view of the rules as the launch takes.
        var trusted = new FileRuleSet(target, grantsInAnyCase: true);
        foreach (var folder in MxcHostFolders.All.Where(f => HostFolders.Exposes(target, trusted, f.Path)))
            warnings.Add($"The policy lets contained code change or replace {folder.Name} '{folder.Path}', whose files this shell trusts, so a launch with it is refused (MxcHostFolderWritable).");
        warnings.AddRange(UserCode.Warnings(target, trusted, profile));
        return warnings;
    }
}
