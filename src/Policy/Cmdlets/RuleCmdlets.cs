using System.Collections;
using System.Management.Automation;
using System.Net;
using System.Net.Sockets;
using System.Runtime.InteropServices;
using System.Text.Json.Nodes;

namespace Microsoft.PowerShell.Mxc;

[Cmdlet(VerbsCommon.New, "MxcPolicy")]
[OutputType(typeof(MxcPolicy))]
public sealed class NewMxcPolicyCommand : MxcPolicyCmdlet
{
    [Parameter(Position = 0)]
    public string? Name { get; set; }

    [Parameter]
    [ValidateSet("Process", "ProcessContainer", "Bubblewrap", "Seatbelt", "Lxc", "IsolationSession", "isolation_session", "Wslc", "MicroVm")]
    public string Containment { get; set; } = "Process";

    [Parameter]
    public SwitchParameter ForPowerShell { get; set; }

    [Parameter]
    public string[]? ForModule { get; set; }

    /// <summary>Microsoft's image without a tag has no ARM64 variant, and each of these tags holds one architecture.</summary>
    internal static string PowerShellImage(Architecture machine) =>
        "mcr.microsoft.com/powershell:7.5-azurelinux-3.0" + (machine == Architecture.Arm64 ? "-arm64" : "");

    protected override void ProcessRecord()
    {
        var containment = Containment.ToLowerInvariant();
        if (containment == "isolationsession") containment = "isolation_session";
        var policy = new MxcPolicy { Name = Name, Containment = containment };
        var wslc = containment == Backends.Wslc;
        var microVm = containment == Backends.MicroVm;
        // Contained modules run in a PowerShell session, and a microVM takes no input to drive one.
        if (microVm && ForModule is { Length: > 0 })
            Fail("MxcInvalidPolicy", "-ForModule needs a contained session, which a microVM cannot hold",
                "Leave out -ForModule, or choose another -Containment.", "containment", policy);

        // A WSL container is a Linux one with no way to this machine's windows, and MXC takes no ui section for it. So
        // the policy asks for no restriction, and none is claimed; one asked for later is an enforcement gap.
        if (wslc)
        {
            policy.UiDisable = false;
            policy.Clipboard = MxcClipboard.All;
            policy.UiInjection = true;
        }

        if (ForPowerShell || ForModule is { Length: > 0 })
        {
            // pwsh cannot start with UI disabled (docs/design.md D2).
            policy.UiDisable = false;
            // Contained sessions load their server assembly from here (D20). Only when it is there: Bubblewrap
            // refuses to start a container with a grant on a missing path.
            var module = System.IO.Path.GetDirectoryName(typeof(NewMxcPolicyCommand).Assembly.Location)!;
            var server = System.IO.Path.Combine(module, "container");
            if (!microVm && Directory.Exists(server)) AddDistinct(policy.ReadOnlyPaths, CheckedPath(server, server, "filesystem.readonlyPaths", policy));
        }

        // A Linux container cannot run this machine's pwsh, so it takes an image that has one.
        if (ForPowerShell && wslc)
            policy.ExtensionJson["wslc"] = new JsonObject { ["image"] = PowerShellImage(RuntimeInformation.OSArchitecture) }.ToJsonString();
        else if (ForPowerShell && microVm)
            policy.ExtensionJson["microvm"] = new JsonObject
            {
                ["image"] = PowerShellImage(Architecture.X64),
                ["provision"] = new JsonObject { ["memoryMib"] = MicroVmRules.PowerShellMemoryMB },
            }.ToJsonString();
        else if (ForPowerShell)
        {
            var pwsh = Guard(() => MxcServices.Get<IMxcLauncher>().ResolveContainedPwsh(), policy);
            var real = PathRules.Problem(pwsh, out var full) is null ? PathRules.Physical(full) : null;
            if (real is null) Fail("MxcPwshNotFound", $"'{pwsh}' is not a usable pwsh path",
                "Set MXC_PWSH_PATH to the full path of the pwsh that containers are to start.", target: policy);
            var home = System.IO.Path.GetDirectoryName(real)!;
            AddDistinct(policy.ReadOnlyPaths, CheckedPath(home, home, "filesystem.readonlyPaths", policy));
        }

        foreach (var module in ForModule ?? Array.Empty<string>())
        {
            var paths = Guard(() => ModuleLocator.GrantPaths(module, SessionState), policy);
            foreach (var path in paths)
                AddDistinct(policy.ReadOnlyPaths, CheckedPath(path, path, "filesystem.readonlyPaths", policy));
        }
        WriteObject(policy);
    }
}

/// <summary>Sets the image and memory of a microVM: the microvm section of a policy.</summary>
[Cmdlet(VerbsCommon.Set, "MxcMicroVmConfig")]
[OutputType(typeof(MxcPolicy))]
public sealed class SetMxcMicroVmConfigCommand : MxcPolicyCmdlet
{
    [Parameter(Mandatory = true, ValueFromPipeline = true, Position = 0)]
    public MxcPolicy Policy { get; set; } = null!;

    /// <summary>An image reference that includes its registry.</summary>
    [Parameter]
    [ValidateNotNullOrEmpty]
    public string? Image { get; set; }

    [Parameter]
    [ValidateRange(1, int.MaxValue)]
    public int? MemoryMB { get; set; }

    protected override void ProcessRecord()
    {
        if (!Policy.Containment.Equals(Backends.MicroVm, StringComparison.OrdinalIgnoreCase))
            Fail("MxcInvalidPolicy", $"applies only to a microvm policy, and this one is for '{Policy.Containment}'",
                "Pass a policy made with New-MxcPolicy -Containment MicroVm.", "microvm", Policy);
        if (Image is null && MemoryMB is null) Fail("MxcNoRule", "no setting was given", "Give -Image or -MemoryMB.", target: Policy);
        var policy = Policy.Clone();
        var section = Section(policy, "microvm");
        if (Image is not null) section["image"] = Image;
        if (MemoryMB is { } memory) section["provision"] = new JsonObject { ["memoryMib"] = memory };
        policy.ExtensionJson["microvm"] = section.ToJsonString();
        Guard(() => { PolicyValidator.Validate(policy); return true; }, Policy);
        WriteObject(policy);
    }
}

/// <summary>Sets the image and limits of a WSL container: the wslc section of a policy.</summary>
[Cmdlet(VerbsCommon.Set, "MxcWslcConfig")]
[OutputType(typeof(MxcPolicy))]
public sealed class SetMxcWslcConfigCommand : MxcPolicyCmdlet
{
    [Parameter(Mandatory = true, ValueFromPipeline = true)]
    public MxcPolicy Policy { get; set; } = null!;

    [Parameter]
    [ValidateNotNullOrEmpty]
    public string? Image { get; set; }

    [Parameter]
    [ValidateRange(1, int.MaxValue)]
    public int CpuCount { get; set; }

    [Parameter]
    [ValidateRange(1, int.MaxValue)]
    public int MemoryMB { get; set; }

    /// <summary>TCP ports of this machine, on 127.0.0.1, and the ports in the container they reach: @{ 8080 = 80 }.</summary>
    [Parameter]
    public IDictionary? PortMapping { get; set; }

    [Parameter]
    public SwitchParameter Gpu { get; set; }

    [Parameter]
    [ValidateNotNullOrEmpty]
    public string? ImageTarPath { get; set; }

    [Parameter]
    [ValidateNotNullOrEmpty]
    public string? StoragePath { get; set; }

    protected override void ProcessRecord()
    {
        var given = MyInvocation.BoundParameters;
        if (!given.Keys.Any(k => k is nameof(Image) or nameof(CpuCount) or nameof(MemoryMB) or nameof(PortMapping)
                or nameof(Gpu) or nameof(ImageTarPath) or nameof(StoragePath)))
            Fail("MxcNoRule", "no setting was given", "Give -Image, -CpuCount, -MemoryMB, -PortMapping, -Gpu, -ImageTarPath or -StoragePath.", target: Policy);
        if (!Policy.Containment.Equals(Backends.Wslc, StringComparison.OrdinalIgnoreCase))
            Fail("MxcInvalidPolicy", $"applies only to a wslc policy, and this one is for '{Policy.Containment}'",
                "Pass a policy made with New-MxcPolicy -Containment Wslc.", "wslc", Policy);

        var policy = Policy.Clone();
        var section = Section(policy, "wslc");

        if (Image is not null) section["image"] = Image;
        if (given.ContainsKey(nameof(CpuCount))) section["cpuCount"] = CpuCount;
        if (given.ContainsKey(nameof(MemoryMB))) section["memoryMb"] = MemoryMB;
        if (given.ContainsKey(nameof(Gpu))) section["gpu"] = Gpu.IsPresent;
        if (ImageTarPath is not null) section["imageTarPath"] = PolicyPath(ImageTarPath, "wslc.imageTarPath", policy);
        if (StoragePath is not null) section["storagePath"] = PolicyPath(StoragePath, "wslc.storagePath", policy);
        if (given.ContainsKey(nameof(PortMapping)))
        {
            // All of them at once: an empty table takes the mappings out.
            var mappings = Mappings(policy);
            if (mappings.Count > 0) section["portMappings"] = mappings;
            else section.Remove("portMappings");
        }

        policy.ExtensionJson["wslc"] = section.ToJsonString();
        WriteObject(policy);
    }

    private JsonArray Mappings(MxcPolicy policy)
    {
        var mappings = new JsonArray();
        var taken = new HashSet<int>();
        foreach (DictionaryEntry entry in PortMapping ?? new Hashtable())
        {
            var windows = Port(entry.Key, policy);
            if (!taken.Add(windows)) Fail("MxcInvalidPolicy", $"port {windows} of this machine is given twice",
                "Give each port of this machine once in -PortMapping.", "wslc.portMappings", policy);
            mappings.Add((JsonNode)new JsonObject { ["windowsPort"] = windows, ["containerPort"] = Port(entry.Value, policy) });
        }
        return mappings;
    }

    private int Port(object? value, MxcPolicy policy)
    {
        if (!LanguagePrimitives.TryConvertTo(value, out int port) || port is < 1 or > 65535)
            Fail("MxcInvalidPolicy", $"'{value}' is not a port from 1 to 65535",
                "Give -PortMapping as @{ port of this machine = port in the container }, both numbers.", "wslc.portMappings", policy);
        return port;
    }
}

[Cmdlet(VerbsCommon.Add, "MxcFileRule")]
[OutputType(typeof(MxcPolicy))]
public sealed class AddMxcFileRuleCommand : MxcPolicyCmdlet
{
    [Parameter(Mandatory = true, ValueFromPipeline = true)]
    public MxcPolicy Policy { get; set; } = null!;

    [Parameter]
    [ValidateNotNullOrEmpty]
    public string[]? ReadOnly { get; set; }

    [Parameter]
    [ValidateNotNullOrEmpty]
    public string[]? ReadWrite { get; set; }

    [Parameter]
    [ValidateNotNullOrEmpty]
    public string[]? Deny { get; set; }

    protected override void ProcessRecord()
    {
        if (ReadOnly is null && ReadWrite is null && Deny is null)
            Fail("MxcNoRule", "no rule was given", "Give -ReadOnly, -ReadWrite or -Deny.", target: Policy);
        var policy = Policy.Clone();
        Add(ReadOnly, policy.ReadOnlyPaths, "filesystem.readonlyPaths", policy);
        Add(ReadWrite, policy.ReadWritePaths, "filesystem.readwritePaths", policy);
        Add(Deny, policy.DeniedPaths, "filesystem.deniedPaths", policy);
        WriteObject(policy);
    }

    private void Add(string[]? paths, List<string> target, string field, MxcPolicy policy)
    {
        foreach (var path in paths ?? Array.Empty<string>()) AddDistinct(target, PolicyPath(path, field, policy));
    }
}

[Cmdlet(VerbsCommon.Add, "MxcNetworkRule")]
[OutputType(typeof(MxcPolicy))]
public sealed class AddMxcNetworkRuleCommand : MxcPolicyCmdlet
{
    [Parameter(Mandatory = true, ValueFromPipeline = true)]
    public MxcPolicy Policy { get; set; } = null!;

    [Parameter]
    public SwitchParameter Egress { get; set; }

    [Parameter]
    public SwitchParameter Ingress { get; set; }

    [Parameter]
    public SwitchParameter Allow { get; set; }

    [Parameter]
    public SwitchParameter Deny { get; set; }

    [Parameter]
    public string[]? Cidr { get; set; }

    [Parameter]
    public int[]? Port { get; set; }

    [Parameter]
    [ValidateSet("Tcp", "Udp", "Icmp", "Any")]
    public string? Protocol { get; set; }

    [Parameter]
    public string[]? HostName { get; set; }

    [Parameter]
    public SwitchParameter HostLoopback { get; set; }

    private const string CheckName = "Check the spelling and that this machine can resolve it, or give its addresses with -Cidr.";

    protected override void ProcessRecord()
    {
        if (Egress == Ingress) Fail("MxcInvalidPolicy", $"{(Egress ? "both" : "neither")} of -Egress and -Ingress was given",
            "Give exactly one of -Egress and -Ingress.", "network", Policy);
        if (Allow == Deny) Fail("MxcInvalidPolicy", $"{(Allow ? "both" : "neither")} of -Allow and -Deny was given",
            "Give exactly one of -Allow and -Deny.", "network", Policy);
        var policy = Policy.Clone();

        if (Ingress)
        {
            if (Cidr is not null || Port is not null || Protocol is not null || HostName is not null)
                Fail("MxcInvalidPolicy", "MXC has no ingress rules, only the default and hostLoopback",
                    "Use -Ingress with -Allow or -Deny, and -HostLoopback for that setting.", "network.ingress", Policy);
            if (HostLoopback) policy.HostLoopbackAllow = Allow;
            else policy.IngressDefaultAllow = Allow;
            WriteObject(policy);
            return;
        }

        if (HostLoopback) Fail("MxcInvalidPolicy", "-HostLoopback was given with -Egress", "Use it with -Ingress.", "network.egress", Policy);
        var field = Allow ? "network.egress.allow" : "network.egress.deny";
        if (Cidr is not { Length: > 0 } && HostName is not { Length: > 0 })
            Fail("MxcInvalidPolicy", "no destination was given", "Give -Cidr or -HostName (0.0.0.0/0 and ::/0 are every address).", field, Policy);

        var protocol = Protocol?.ToLowerInvariant() is var p && p == "any" ? null : p;
        foreach (var port in Port ?? Array.Empty<int>())
            if (port is < 1 or > 65535) Fail("MxcInvalidPolicy", $"{port} is outside 1-65535", "Give -Port from 1 to 65535.", field + ".ports.port", Policy);
        if (protocol == "icmp" && Port is { Length: > 0 }) Fail("MxcInvalidPolicy", "icmp has no ports",
            "Leave out -Port, or choose -Protocol Tcp or Udp.", field + ".ports.port", Policy);

        var destinations = new List<(string Cidr, string? Host)>();
        foreach (var text in Cidr ?? Array.Empty<string>())
        {
            var problem = global::Microsoft.PowerShell.Mxc.Cidr.Problem(text, out var parsed);
            if (problem is not null) Fail("MxcInvalidPolicy", $"'{text}' {problem}",
                "Give -Cidr as an address and a prefix length, such as 10.0.0.0/8 or 192.0.2.7/32.", field + ".to.cidr", Policy);
            destinations.Add((parsed.ToString(), null));
        }
        foreach (var name in HostName ?? Array.Empty<string>())
        {
            IPAddress[] addresses = Array.Empty<IPAddress>();
            try { addresses = Dns.GetHostAddresses(name); }
            catch (Exception e) when (e is SocketException or ArgumentException)
            {
                Fail("MxcHostNotResolved", $"'{name}' was not resolved: {e.Message}", CheckName, field, Policy, e);
            }
            if (addresses.Length == 0) Fail("MxcHostNotResolved", $"'{name}' has no address", CheckName, field, Policy);
            foreach (var address in addresses)
            {
                // An IPv6 scope id means nothing inside the container.
                var plain = address.AddressFamily == AddressFamily.InterNetworkV6 ? new IPAddress(address.GetAddressBytes()) : address;
                destinations.Add((global::Microsoft.PowerShell.Mxc.Cidr.FromAddress(plain).ToString(), name));
            }
        }

        var rules = Allow ? policy.EgressAllow : policy.EgressDeny;
        var ports = Port is { Length: > 0 } ? Port.Select(x => (int?)x).ToArray() : new int?[] { null };
        foreach (var (cidr, host) in destinations)
            foreach (var port in ports)
            {
                var rule = new MxcNetworkRule(cidr, protocol, port, host);
                if (!rules.Contains(rule)) rules.Add(rule);
            }
        WriteObject(policy);
    }
}

[Cmdlet(VerbsCommon.Set, "MxcUiRule")]
[OutputType(typeof(MxcPolicy))]
public sealed class SetMxcUiRuleCommand : MxcPolicyCmdlet
{
    [Parameter(Mandatory = true, ValueFromPipeline = true)]
    public MxcPolicy Policy { get; set; } = null!;

    [Parameter]
    public MxcClipboard Clipboard { get; set; }

    [Parameter]
    public SwitchParameter AllowUi { get; set; }

    [Parameter]
    public SwitchParameter AllowInjection { get; set; }

    protected override void ProcessRecord()
    {
        var bound = MyInvocation.BoundParameters;
        var policy = Policy.Clone();
        if (bound.ContainsKey(nameof(Clipboard)))
        {
            if (!Enum.IsDefined(Clipboard)) Fail("MxcInvalidPolicy", $"'{Clipboard}' is not one of none, read, write, all",
                "Give -Clipboard one of those.", "ui.clipboard", Policy);
            policy.Clipboard = Clipboard;
        }
        if (bound.ContainsKey(nameof(AllowUi))) policy.UiDisable = !AllowUi;
        if (bound.ContainsKey(nameof(AllowInjection))) policy.UiInjection = AllowInjection;
        WriteObject(policy);
    }
}

[Cmdlet(VerbsCommon.Set, "MxcEnvironmentRule")]
[OutputType(typeof(MxcPolicy))]
public sealed class SetMxcEnvironmentRuleCommand : MxcPolicyCmdlet
{
    [Parameter(Mandatory = true, ValueFromPipeline = true)]
    public MxcPolicy Policy { get; set; } = null!;

    /// <summary>Replaces the allow list (which starts as '*').</summary>
    [Parameter]
    [ValidateNotNullOrEmpty]
    public string[]? Allow { get; set; }

    /// <summary>Added to the deny list, so the default secret patterns stay unless -Replace is given.</summary>
    [Parameter]
    [AllowEmptyCollection]
    public string[]? Deny { get; set; }

    [Parameter]
    public SwitchParameter Replace { get; set; }

    protected override void ProcessRecord()
    {
        if (Allow is null && Deny is null) Fail("MxcNoRule", "no rule was given", "Give -Allow or -Deny.", target: Policy);
        var policy = Policy.Clone();
        if (Allow is not null) policy.Sidecar.EnvironmentAllow = Allow.Distinct().ToList();
        if (Deny is not null)
        {
            var existing = Replace ? Enumerable.Empty<string>() : policy.Sidecar.EnvironmentDeny;
            policy.Sidecar.EnvironmentDeny = existing.Concat(Deny).Distinct(StringComparer.OrdinalIgnoreCase).ToList();
        }
        Guard(() => PolicyValidator.Validate(policy), Policy);
        WriteObject(policy);
    }
}
