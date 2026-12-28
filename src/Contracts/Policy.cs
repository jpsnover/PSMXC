using System.Management.Automation;

namespace Microsoft.PowerShell.Mxc;

public enum MxcStateSync { HostToContainer, Bidirectional, None }
public enum MxcUngrantedLocation { Warn, Error, Ignore }
public enum MxcFusionPreference { Proxies, ProxiesAndPureFilters, None }
public enum MxcStart { Lazy, Eager, Warm }
public enum MxcClipboard { None, Read, Write, All }

/// <summary>An MXC 1.0.0 policy. Mutable data; rule cmdlets work on a <see cref="Clone"/> and emit it.</summary>
public sealed class MxcPolicy
{
    public string? Name { get; set; }
    public string Version { get; set; } = "1.0.0";
    /// <summary>Lower-case MXC spelling, e.g. process, processcontainer, isolation_session.</summary>
    public string Containment { get; set; } = "process";
    public List<string> ReadOnlyPaths { get; } = new();
    public List<string> ReadWritePaths { get; } = new();
    public List<string> DeniedPaths { get; } = new();
    public bool EgressDefaultAllow { get; set; }
    public List<MxcNetworkRule> EgressAllow { get; } = new();
    public List<MxcNetworkRule> EgressDeny { get; } = new();
    public bool IngressDefaultAllow { get; set; }
    public bool HostLoopbackAllow { get; set; }
    /// <summary>MXC default is true, but pwsh cannot start with it (see docs/design.md D2).</summary>
    public bool UiDisable { get; set; } = true;
    public MxcClipboard Clipboard { get; set; }
    public bool UiInjection { get; set; }
    public List<string> Capabilities { get; } = new();
    /// <summary>Sections we do not model, as raw JSON by top-level name. Round-tripped, never dropped.</summary>
    public Dictionary<string, string> ExtensionJson { get; } = new(StringComparer.Ordinal);
    public MxcSidecar Sidecar { get; set; } = new();

    public MxcPolicy Clone()
    {
        var c = new MxcPolicy
        {
            Name = Name, Version = Version, Containment = Containment,
            EgressDefaultAllow = EgressDefaultAllow, IngressDefaultAllow = IngressDefaultAllow,
            HostLoopbackAllow = HostLoopbackAllow, UiDisable = UiDisable, Clipboard = Clipboard,
            UiInjection = UiInjection, Sidecar = Sidecar.Clone(),
        };
        c.ReadOnlyPaths.AddRange(ReadOnlyPaths);
        c.ReadWritePaths.AddRange(ReadWritePaths);
        c.DeniedPaths.AddRange(DeniedPaths);
        c.EgressAllow.AddRange(EgressAllow);
        c.EgressDeny.AddRange(EgressDeny);
        c.Capabilities.AddRange(Capabilities);
        foreach (var kv in ExtensionJson) c.ExtensionJson[kv.Key] = kv.Value;
        return c;
    }

    public override string ToString() => Name ?? "(unnamed MXC policy)";
}

/// <param name="Port">Null means every port.</param>
/// <param name="HostName">Name the CIDR was resolved from; sidecar data, never sent to MXC.</param>
public sealed record MxcNetworkRule(string Cidr, string? Protocol, int? Port, string? HostName = null);

/// <summary>PowerShell-only settings. MXC never sees these.</summary>
public sealed class MxcSidecar
{
    public static readonly string[] DefaultEnvironmentDeny =
        { "*TOKEN*", "*SECRET*", "*PASSWORD*", "*KEY*", "*CREDENTIAL*" };

    public List<string> EnvironmentAllow { get; set; } = new() { "*" };
    public List<string> EnvironmentDeny { get; set; } = new(DefaultEnvironmentDeny);
    public MxcStateSync StateSync { get; set; }
    public MxcUngrantedLocation OnUngrantedLocation { get; set; }
    /// <summary>Names allowed to flow back when StateSync is Bidirectional. Empty by default.</summary>
    public List<string> EnvironmentBackflow { get; set; } = new();
    public PSLanguageMode LanguageMode { get; set; } = PSLanguageMode.FullLanguage;
    public PSLanguageMode EndpointLanguageMode { get; set; } = PSLanguageMode.NoLanguage;
    public MxcFusionPreference? FusionPreference { get; set; }

    public MxcSidecar Clone()
    {
        var c = (MxcSidecar)MemberwiseClone();
        c.EnvironmentAllow = new(EnvironmentAllow);
        c.EnvironmentDeny = new(EnvironmentDeny);
        c.EnvironmentBackflow = new(EnvironmentBackflow);
        return c;
    }
}

/// <summary>One policy field a backend will not enforce.</summary>
public sealed record MxcEnforcementGap(string Backend, string Field, string Reason);

/// <summary>One record of an MXC denials.json file.</summary>
public sealed record MxcDenial(string Resource, string ResourceType, string AccessType, int Pid, DateTime? Time);

public interface IMxcPolicyService
{
    /// <summary>Accepts an MxcPolicy, a registered name, or a path to MXC JSON (with optional sidecar).</summary>
    MxcPolicy Resolve(object policy, SessionState? sessionState);
    /// <summary>
    /// For machine policy only. A name is looked up in the per-machine store and nowhere else; a path must be fully
    /// qualified. Never consults the user store or the current location, so a user cannot substitute a looser policy.
    /// </summary>
    MxcPolicy ResolveMachine(string nameOrPath);
    /// <summary>Complete MXC request for a launch. Throws <see cref="MxcException"/> naming the bad field.</summary>
    string ToMxcJson(MxcPolicy policy, MxcProcessSpec? process);
    /// <summary>Stable SHA-256 hex over the MXC document and sidecar; ignores Name and rule order.</summary>
    string GetHash(MxcPolicy policy);
    IReadOnlyList<MxcEnforcementGap> GetEnforcementGaps(MxcPolicy policy);
    /// <summary>Applies the sidecar filter and adds what the backend requires (Windows process container: SYSTEMROOT, LOCALAPPDATA; macOS and Linux: PATH, HOME). For wslc, microvm and isolation_session on Windows nothing is added, and the host's own values of the variables that say where things are (for isolation_session also who the user is) are removed.</summary>
    IReadOnlyDictionary<string, string> FilterEnvironment(MxcPolicy policy, IReadOnlyDictionary<string, string> environment);
    bool IsPathGranted(MxcPolicy policy, string fullPath, bool write);
    /// <summary>
    /// The first of <see cref="MxcHostFolders"/> whose contents the container could change or replace, or null. That is
    /// one that is writable, has a writable folder anywhere above it (renaming that folder gets around a deny), or has a
    /// read-write grant below it. A folder that cannot be resolved counts as writable.
    /// </summary>
    MxcHostFolder? FindWritableHostFolder(MxcPolicy policy) =>
        throw new MxcException("MxcServiceMissing", "The policy service cannot check the folders this shell trusts.");
    MxcPolicy Intersect(MxcPolicy left, MxcPolicy right);
    /// <summary>Parses a denials.json document.</summary>
    IReadOnlyList<MxcDenial> ReadDenials(string json);
}
