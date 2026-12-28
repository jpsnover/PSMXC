using System.Management.Automation;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace Microsoft.PowerShell.Mxc;

/// <summary>Turns denials into rules. It never removes a deny and never grants more than a denial names.</summary>
[Cmdlet(VerbsData.Update, "MxcPolicy", SupportsShouldProcess = true)]
[OutputType(typeof(MxcPolicy))]
public sealed partial class UpdateMxcPolicyCommand : MxcPolicyCmdlet
{
    private MxcPolicy _policy = null!;

    [Parameter(Mandatory = true, Position = 0)]
    public MxcPolicy Policy { get; set; } = null!;

    [Parameter(Mandatory = true, ValueFromPipeline = true)]
    [AllowEmptyCollection]
    [AllowNull]
    public MxcDenial[]? Denial { get; set; }

    [GeneratedRegex(@"^(?<scheme>tcp|udp)://(\[(?<v6>[0-9A-Fa-f:.]+)\]|(?<v4>[0-9.]+)):(?<port>\d{1,5})$")]
    private static partial Regex PortResource();

    [GeneratedRegex(@"^(?<scheme>icmp|icmpv6)://(\[(?<v6>[0-9A-Fa-f:.]+)\]|(?<v4>[0-9.]+))$")]
    private static partial Regex IcmpResource();

    protected override void BeginProcessing()
    {
        Guard(() => PolicyValidator.Validate(Policy), Policy);
        _policy = Policy.Clone();
    }

    protected override void ProcessRecord()
    {
        foreach (var denial in Denial ?? Array.Empty<MxcDenial>())
        {
            if (denial is null) continue;
            // Resource text comes from whatever the contained code touched: never echo control characters.
            if (denial.Resource is null || !Printable(denial.Resource)) { Skip("", "its resource is not printable text"); continue; }
            switch (denial.ResourceType?.ToLowerInvariant())
            {
                case "file": File(denial); break;
                case "network": Network(denial); break;
                case "capability": Capability(denial); break;
                default: Skip(denial.Resource, $"a policy has no rule for '{denial.ResourceType}' resources"); break;
            }
        }
    }

    protected override void EndProcessing() => WriteObject(_policy);

    // Both may quote the report, so neither reaches the terminal as it came.
    private void Skip(string resource, string reason) =>
        WriteWarning($"No rule for '{MxcTerminalText.Prompt(resource, 300)}': {MxcTerminalText.Prompt(reason, 500)}.");

    // Also the marks that reorder text, which would let a confirmation show another path than the one it grants.
    private static bool Printable(string text) =>
        !text.Any(c => char.IsControl(c) || c is '\u200E' or '\u200F' or (>= '\u202A' and <= '\u202E') or (>= '\u2066' and <= '\u2069'));

    private void File(MxcDenial denial)
    {
        var access = denial.AccessType?.ToLowerInvariant();
        if (access is not ("read" or "write" or "execute")) { Skip(denial.Resource, $"the access type '{denial.AccessType}' does not say what to grant"); return; }
        // Before anything looks at the path: a look at a share connects to a server that contained code chose.
        // A device path is refused below, by its text alone.
        if (!PathRules.IsDevicePath(denial.Resource) && PathRules.ReachesShare(denial.Resource))
        {
            var local = denial.Resource.StartsWith(@"\\", StringComparison.Ordinal) ? PathRules.ShareProblem(denial.Resource) : null;
            Skip(denial.Resource, local is null ? "it leads to a network share or a device, which is not looked into; add the rule yourself if you mean to grant it" : $"the path {local}");
            return;
        }
        var problem = PathRules.Problem(denial.Resource, out var path);
        if (problem is not null) { Skip(denial.Resource, $"the path {problem}"); return; }
        var physical = PathRules.Physical(path);
        if (physical is null) { Skip(denial.Resource, "its links cannot be resolved"); return; }
        // A link's target comes from whoever made the link, so it is checked like the resource itself.
        if (!Printable(physical)) { Skip(denial.Resource, "it is a link to a path that is not printable text"); return; }
        var share = PathRules.ShareProblem(path);
        if (share is not null) { Skip(denial.Resource, $"the path {share}"); return; }

        var write = access == "write";
        var (level, denied) = new FileRuleSet(_policy).Evaluate(physical);
        if (denied) { Skip(denial.Resource, "the policy denies it; remove that deny yourself if you mean to grant it"); return; }
        if (level >= (write ? FileAccessLevel.Write : FileAccessLevel.Read)) return;
        // The rule names the real file: what is approved is what is granted, even if the link is changed afterwards.
        var shown = string.Equals(path, physical, PathRules.Comparison) ? physical : $"{physical} (the real target of {path})";
        if (!ShouldProcess(shown, write ? "Add read-write file rule" : "Add read-only file rule")) return;
        if (write)
        {
            _policy.ReadOnlyPaths.RemoveAll(p => string.Equals(p, path, PathRules.Comparison) || string.Equals(p, physical, PathRules.Comparison));
            AddDistinct(_policy.ReadWritePaths, physical);
        }
        else AddDistinct(_policy.ReadOnlyPaths, physical);
    }

    private void Network(MxcDenial denial)
    {
        var match = PortResource().Match(denial.Resource);
        if (!match.Success) match = IcmpResource().Match(denial.Resource);
        const string Inexpressible = "it does not name a protocol, IP address and port that a rule can express exactly";
        if (!match.Success) { Skip(denial.Resource, Inexpressible); return; }

        var v6 = match.Groups["v6"].Success;
        var text = v6 ? match.Groups["v6"].Value + "/128" : match.Groups["v4"].Value + "/32";
        if (Cidr.Problem(text, out var cidr) is not null) { Skip(denial.Resource, Inexpressible); return; }
        var scheme = match.Groups["scheme"].Value;
        int? port = null;
        if (match.Groups["port"].Success)
        {
            port = int.Parse(match.Groups["port"].Value, System.Globalization.CultureInfo.InvariantCulture);
            if (port is < 1 or > 65535) { Skip(denial.Resource, Inexpressible); return; }
        }
        var protocol = scheme == "icmpv6" ? "icmp" : scheme;
        var rule = new MxcNetworkRule(cidr.ToString(), protocol, port);

        if (_policy.EgressDeny.Any(d => Covers(d, rule, cidr))) { Skip(denial.Resource, "the policy denies it, and a deny beats any allow"); return; }
        if (_policy.EgressDefaultAllow || _policy.EgressAllow.Any(a => Covers(a, rule, cidr))) return;
        if (!ShouldProcess(denial.Resource, "Add egress allow rule")) return;
        _policy.EgressAllow.Add(rule);
    }

    private static bool Covers(MxcNetworkRule existing, MxcNetworkRule wanted, Cidr cidr) =>
        Cidr.Problem(existing.Cidr, out var block) is null && block.Contains(cidr)
        && (existing.Protocol is null || existing.Protocol.Equals("any", StringComparison.OrdinalIgnoreCase)
            || existing.Protocol.Equals(wanted.Protocol, StringComparison.OrdinalIgnoreCase))
        && (existing.Port is null || existing.Port == wanted.Port);

    private void Capability(MxcDenial denial)
    {
        // A raw capability SID cannot be named in a policy.
        var name = denial.Resource;
        if (name.Length is 0 or > 255 || name.StartsWith("S-1-", StringComparison.OrdinalIgnoreCase) || !name.All(char.IsAsciiLetterOrDigit))
        {
            Skip(name, "it is not a capability name");
            return;
        }
        if (name.EndsWith("LearningMode", StringComparison.OrdinalIgnoreCase) || name.Equals("learningModeLogging", StringComparison.OrdinalIgnoreCase))
        {
            Skip(name, "learning-mode capabilities are reserved");
            return;
        }
        if (Backends.Resolve(_policy.Containment, Backends.Current) != Backends.ProcessContainer)
        {
            Skip(name, "capabilities exist only in the Windows process container");
            return;
        }
        if (_policy.Capabilities.Contains(name, StringComparer.OrdinalIgnoreCase)) return;
        if (ShouldProcess(name, "Add process container capability")) _policy.Capabilities.Add(name);
    }
}

/// <summary>A backend and what it can enforce on this machine.</summary>
public sealed class MxcBackendInfo
{
    public string Name { get; init; } = "";
    /// <summary>Null when it could not be probed: the MXC executor is needed for that.</summary>
    public bool? Available { get; init; }
    /// <summary>True for the backend that containment 'Process' resolves to here.</summary>
    public bool IsDefault { get; init; }
    public bool FileRules { get; init; }
    public bool DenyPaths { get; init; }
    public bool NetworkRules { get; init; }
    public bool Ingress { get; init; }
    public bool Ui { get; init; }
    public bool DenialCapture { get; init; }
    public string Notes { get; init; } = "";
}

[Cmdlet(VerbsCommon.Get, "MxcBackend")]
[OutputType(typeof(MxcBackendInfo))]
public sealed class GetMxcBackendCommand : MxcPolicyCmdlet
{
    /// <summary>Include backends this machine does not have.</summary>
    [Parameter]
    public SwitchParameter All { get; set; }

    protected override void ProcessRecord()
    {
        var executor = Executor.Find();
        if (executor is null)
            WriteWarning($"The MXC executor ({Executor.FileName}) was not found, so what this machine has could not be probed. Set MXC_EXEC_PATH to its path. Launching does not need it.");
        string? unprobed = null;
        var probe = executor is null ? null : Executor.Probe(out unprobed);
        if (unprobed is not null)
            WriteWarning($"Whether this machine has the backends that MXC is asked about is not known, so they are listed as not probed. {unprobed}. Run that command to see what is wrong, then start a new PowerShell session.");
        var platform = Backends.Current;
        var preferred = Backends.Resolve("process", platform);

        foreach (var backend in Backends.All)
        {
            bool? available = Backends.PlatformOf(backend) != platform ? false
                : executor is null ? null
                : backend == Backends.Wslc ? WslcRules.Available()
                : backend == Backends.MicroVm ? MicroVmRules.Available()
                // Not "no" when the probe failed: that was not found out. Seatbelt is not asked about.
                : unprobed is not null && backend != Backends.Seatbelt ? null : Present(backend, probe);
            // Unprobed, only the backend 'Process' means is worth listing.
            if (!All && !(available ?? backend == preferred)) continue;
            WriteObject(Describe(backend, available, backend == preferred, probe));
        }
    }

    private static bool Present(string backend, JsonElement? probe)
    {
        // macOS has no probe: the executor is what there is.
        if (backend == Backends.Seatbelt) return true;
        if (probe is not { } p) return false;
        if (p.ValueKind == JsonValueKind.Array)
            return p.EnumerateArray().Any(b => b.TryGetProperty("backend", out var n) && n.GetString() == backend);
        if (!p.TryGetProperty("probes", out var probes)) return false;
        bool Is(string name) => probes.TryGetProperty(name, out var v) && v.ValueKind == JsonValueKind.True;
        return backend switch
        {
            Backends.ProcessContainer => p.TryGetProperty("tier", out var tier) && tier.ValueKind == JsonValueKind.String,
            Backends.IsolationSession => Is("isolationSessionAvailable"),
            _ => false,
        };
    }

    private static MxcBackendInfo Describe(string backend, bool? available, bool isDefault, JsonElement? probe)
    {
        var denyPaths = !(probe is { ValueKind: JsonValueKind.Object } p && p.TryGetProperty("probes", out var probes)
            && probes.TryGetProperty("baseContainerSupportsDenyPaths", out var v) && v.ValueKind == JsonValueKind.False);
        var (files, deny, rules, ingress, ui, capture, notes) = backend switch
        {
            Backends.ProcessContainer => (true, denyPaths, true, true, true, true, "Lightweight process isolation."),
            Backends.Bubblewrap => (true, true, true, false, false, false, "No ingress or UI policy; network rules need slirp4netns and iptables."),
            Backends.Seatbelt => (true, true, false, false, true, false, "Untested. Network rules are default allow or deny only."),
            Backends.Lxc => (true, true, false, false, false, false, "Network and UI behaviour not verified."),
            Backends.IsolationSession => (false, false, false, false, false, false,
                "No file rules, network restrictions or UI policy. This module cannot start commands or sessions in it, because a launch needs a granted working directory. Non-interactive."),
            Backends.MicroVm => (true, true, true, false, false, false,
                "Experimental. A Linux VM; granted folders appear under /mnt/<drive>. One-off commands only: no input, sessions or contained modules. Address rules only."),
            _ => (true, false, true, false, false, false,
                "Linux container; granted folders appear under /mnt/<drive>. Network rules are TCP over IPv4, through a proxy unless everything is allowed; connections in only through port mappings. No UI policy, and no deny inside a grant."),
        };
        return new MxcBackendInfo
        {
            Name = backend, Available = available, IsDefault = isDefault, FileRules = files, DenyPaths = deny,
            NetworkRules = rules, Ingress = ingress, Ui = ui, DenialCapture = capture, Notes = notes,
        };
    }
}
