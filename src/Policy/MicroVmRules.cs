using System.Runtime.InteropServices;
using System.Text.Json.Nodes;

namespace Microsoft.PowerShell.Mxc;

/// <summary>
/// What the MicroVM backend needs of a policy, checked with MXC 1.3.0 in real microVMs (docs/design.md D59). The guest
/// is a Linux VM with no display and no input. Of this machine it has the granted folders only, under /mnt/&lt;drive&gt;.
/// MXC marks the backend experimental and takes it only in a 1.1.0-alpha request.
/// </summary>
internal static partial class MicroVmRules
{
    public const string RequestVersion = "1.1.0-alpha";
    public const string DefaultImage = "mcr.microsoft.com/azurelinux/base/core:3.0";
    public const int PowerShellMemoryMB = 1024;

    /// <summary>Templates and images MXC keeps, which later microVMs are started from.</summary>
    public static string Store => Path.Combine(
        Environment.GetEnvironmentVariable("LOCALAPPDATA") is { Length: > 0 } local ? local : Path.GetTempPath(), "Microsoft", "MXC", "nvx");

    /// <summary>Programs the host runs for a microVM. The build puts them beside the module on Windows x64.</summary>
    public static string Runtime => Path.Combine(Path.GetDirectoryName(typeof(MicroVmRules).Assembly.Location) ?? "", "aci-edge-sandboxes");

    /// <summary>Where the SDK looks instead of beside the module, when the user set it.</summary>
    public static string? RuntimeOverride =>
        Environment.GetEnvironmentVariable("ACI_EDGE_SANDBOXES_AGENT_ARTIFACTS_DIR") is { Length: > 0 } folder ? folder : null;

    public static bool Available() => OperatingSystem.IsWindows() && RuntimeInformation.OSArchitecture == Architecture.X64
        && Directory.Exists(RuntimeOverride ?? Runtime) && HypervisorPresent();

    /// <summary>
    /// Why this Windows x64 machine cannot start a microVM, or null. Said here, because the SDK's own error names the
    /// folder of PowerShell, where the runtime does not belong.
    /// </summary>
    public static string? Missing(MxcPolicy policy)
    {
        var folder = RuntimeOverride ?? Runtime;
        string problem, step;
        if (!Directory.Exists(folder))
        {
            problem = $"the microVM runtime folder '{folder}' does not exist";
            step = RuntimeOverride is null
                ? "Copy the aci-edge-sandboxes folder there; a build of the module from source (./build.ps1) has it under out/stage"
                : "Remove the environment variable ACI_EDGE_SANDBOXES_AGENT_ARTIFACTS_DIR, or set it to an aci-edge-sandboxes folder";
        }
        else if (!HypervisorPresent())
        {
            problem = "this computer has no hypervisor for programs to use";
            step = "Run Enable-WindowsOptionalFeature -Online -FeatureName HypervisorPlatform in an elevated PowerShell and restart";
        }
        else return null;

        return $"No microVM was started for policy '{policy}' (containment): {problem}. {step}. " +
            "Or choose another containment, for example New-MxcPolicy -Containment Process.";
    }

    private static bool HypervisorPresent()
    {
        try { return WHvGetCapability(0 /* HypervisorPresent */, out var present, sizeof(int), out _) == 0 && present != 0; }
        catch (Exception e) when (e is DllNotFoundException or EntryPointNotFoundException) { return false; }
    }

    [DllImport("WinHvPlatform.dll")]
    private static extern int WHvGetCapability(int code, out int buffer, int size, out int written);

    /// <summary>What no launch can accept, with -AllowUnenforced or without.</summary>
    /// <param name="local">False for a policy looked at on another OS, where its paths cannot be followed.</param>
    public static IEnumerable<(string Field, string Reason)> Refusals(MxcPolicy policy, bool local)
    {
        const string Always = " (-AllowUnenforced does not change that)";
        if (!local) yield break;
        if (RuntimeInformation.OSArchitecture != Architecture.X64)
            yield return ("containment", "MicroVMs need a Windows x64 machine" + Always);

        var grants = policy.ReadOnlyPaths.Select(p => (Field: "filesystem.readonlyPaths", Path: p))
            .Concat(policy.ReadWritePaths.Select(p => (Field: "filesystem.readwritePaths", Path: p))).ToList();
        foreach (var (field, path) in grants)
        {
            if (PathRules.Problem(path, out var normalized, allowRoot: true) is not null) continue;
            if (PathRules.Locate(normalized, out _) == PathPlace.Share)
                yield return (field, $"'{path}' is a network share, and a microVM takes folders on drives of this machine only" + Always);
            else if (!Path.Exists(normalized))
                yield return (field, $"'{path}' does not exist, and MXC does not start a microVM with a grant on a missing path" + Always);
        }

        using var shared = LinkLookups.Share();
        foreach (var inner in policy.ReadOnlyPaths)
            if (policy.ReadWritePaths.FirstOrDefault(outer => PathRules.IsUnder(Place(inner), Place(outer), StringComparison.OrdinalIgnoreCase)) is { } wide)
            {
                yield return ("filesystem.readonlyPaths", $"'{inner}' is inside the read-write grant '{wide}', and MXC does not start a microVM with that" + Always);
                break;
            }

        static string Place(string path) =>
            PathRules.Problem(path, out var n, allowRoot: true) is null ? PathRules.Physical(n) ?? n : path;
    }

    /// <summary>What the guest may not enforce, because it has not been checked in a real microVM.</summary>
    public static IEnumerable<(string Field, string Reason)> Unverified(MxcPolicy policy)
    {
        foreach (var (field, rules) in new[] { ("network.egress.allow", policy.EgressAllow), ("network.egress.deny", policy.EgressDeny) })
            if (rules.Any(r => r.Port is not null || r.Protocol is not (null or "any") || r.Cidr.Contains(':')))
                yield return (field, "only IPv4 address rules without ports or protocols are verified on a microVM");
        if (policy.IngressDefaultAllow) yield return ("network.ingress.default", "ingress is not verified on a microVM");
        if (policy.HostLoopbackAllow) yield return ("network.ingress.hostLoopback", "host loopback is not verified on a microVM");
    }

    /// <summary>Where the guest has a folder of this machine's.</summary>
    public static string GuestPath(string windowsPath) =>
        "/mnt/" + char.ToLowerInvariant(windowsPath[0]) + windowsPath[2..].Replace('\\', '/').TrimEnd('/');

    /// <summary>Turns the module's document into the request MXC takes for this backend.</summary>
    public static void Shape(JsonObject document)
    {
        document["version"] = RequestVersion;
        // There is no display to restrict, and MXC takes no ui section.
        document.Remove("ui");
        if (document["microvm"] is not JsonObject section) document["microvm"] = section = new JsonObject();
        if (!section.ContainsKey("image")) section["image"] = DefaultImage;
        if (document["process"] is not JsonObject process) return;
        // The image's own PATH and HOME. Nothing of the host's is added.
        process["inheritDefaultEnv"] = true;
        if (process["cwd"] is JsonValue cwd && cwd.TryGetValue(out string? folder)) process["cwd"] = GuestPath(folder);
    }
}
