using System.Management.Automation;
using Microsoft.PowerShell.Mxc.ProxyGeneration;

namespace Microsoft.PowerShell.Mxc;

/// <summary>New-MxcProxyModule: generates a proxy ahead of time, to ship with a module or to fill the cache.</summary>
[Cmdlet(VerbsCommon.New, "MxcProxyModule", SupportsShouldProcess = true)]
[OutputType(typeof(ProxyCacheEntry))]
public sealed class NewMxcProxyModuleCommand : ProxyCmdletBase
{
    /// <summary>A module name, folder or manifest.</summary>
    [Parameter(Mandatory = true, Position = 0, ValueFromPipeline = true)]
    [Alias("Name")]
    [ValidateNotNullOrEmpty]
    public string Path { get; set; } = "";

    /// <summary>Where to write it, normally the module's MxcProxy folder. Without it the proxy goes to the cache.</summary>
    [Parameter(Position = 1)] [ValidateNotNullOrEmpty] public string? OutputPath { get; set; }

    /// <summary>The policy the module runs under while it is read. By default: the module's own, or read access only.</summary>
    [Parameter] [ValidateNotNullOrEmpty] public object? MxcPolicy { get; set; }
    [Parameter] public PSLanguageMode LanguageMode { get; set; }
    [Parameter] public PSLanguageMode EndpointLanguageMode { get; set; }
    [Parameter] public SwitchParameter AllowUnenforced { get; set; }

    protected override void ProcessRecord() => Guard(Path, Generate);

    private void Generate()
    {
        var module = ResolveModule(Path);
        PSLanguageMode? Mode(string name, PSLanguageMode value) => MyInvocation.BoundParameters.ContainsKey(name) ? value : null;
        var request = new ContainmentRequest(MxcPolicy ?? (module.Mxc?.PolicyPath is null ? MinimalPolicy(module) : null), null,
            Mode(nameof(LanguageMode), LanguageMode), Mode(nameof(EndpointLanguageMode), EndpointLanguageMode), null, null, null, AllowUnenforced);
        var policy = ContainmentPlanner.Plan(module, request, MachineContainment.Load(MachineContainment.ConfigPath), null, SessionState, WriteWarning);
        var side = policy.Sidecar;
        var inputs = new ProxyKeyInputs(module.FilesHash, MxcServices.Get<IMxcPolicyService>().GetHash(policy), side.LanguageMode.ToString(), side.EndpointLanguageMode.ToString(), EngineVersion);

        var folder = ProxyCache.FolderFor(module, inputs.ComputeKey());
        if (OutputPath is not null)
        {
            folder = SessionState.Path.GetUnresolvedProviderPathFromPSPath(OutputPath, out var provider, out _);
            if (!provider.Name.Equals("FileSystem", StringComparison.OrdinalIgnoreCase)) throw new MxcException("MxcProxyOutputPath", $"No proxy was written: {OutputPath} is a path of the {provider.Name} provider. Give -OutputPath a folder in the file system.");
            folder = System.IO.Path.TrimEndingDirectorySeparator(folder);
            // Writing replaces the folder, so it must be new, empty, or an earlier output for this module.
            if (File.Exists(folder) || (Directory.Exists(folder) && Directory.EnumerateFileSystemEntries(folder).Any()
                && ProxyCacheEntry.TryRead(folder)?.Name.Equals(module.Name, StringComparison.OrdinalIgnoreCase) != true))
                throw new MxcException("MxcProxyOutputPath", $"No proxy was written: {folder} {(File.Exists(folder) ? "is a file" : $"holds something other than a proxy of {module.Name}")}, which would be replaced. Give -OutputPath a new or empty folder.");
        }
        // Before a container is started for it.
        CacheLinks.RefuseAbove(folder);
        if (!ShouldProcess(folder, $"Generate a proxy for {module.Name} {module.Version}")) return;

        // Its own container, stopped afterwards: the module's code runs only for as long as it takes to describe it.
        using var session = MxcServices.Get<IMxcSessionService>().GetOrCreate(policy, new MxcSessionOptions
        {
            LanguageMode = side.LanguageMode, EndpointLanguageMode = side.EndpointLanguageMode, AllowUnenforced = AllowUnenforced, NoHostPrompt = true, Dedicated = true,
        });
        session.AddModule(module.Path);
        ProxyCache.Write(folder, module, QueryMetadata(session, module), inputs, policy.ToString(), isPrivate: OutputPath is null);
        WriteObject(ProxyCacheEntry.TryRead(folder));
    }

    /// <summary>Enough to start pwsh and read the module, and nothing else: no writes, no network, no UI rights.</summary>
    private MxcPolicy MinimalPolicy(ModuleSource module)
    {
        var policy = new MxcPolicy { Name = "MxcProxyBuild", UiDisable = false };
        policy.ReadOnlyPaths.Add(System.IO.Path.GetDirectoryName(MxcServices.Get<IMxcLauncher>().ResolveContainedPwsh())!);
        policy.ReadOnlyPaths.Add(module.Base);
        foreach (var required in module.RequiredModules)
        {
            try { policy.ReadOnlyPaths.Add(ResolveModule(required).Base); }
            catch (MxcException e) { WriteWarning($"{module.Name} requires {required}, which can't be read: {Names.Clause(e.Message)}. The container gets no access to it, so {module.Name} may not load there. To choose the access yourself, pass -MxcPolicy."); }
        }
        return policy;
    }
}

/// <summary>Get-MxcProxyCache: lists cached proxies.</summary>
[Cmdlet(VerbsCommon.Get, "MxcProxyCache")]
[OutputType(typeof(ProxyCacheEntry))]
public sealed class GetMxcProxyCacheCommand : ProxyCmdletBase
{
    [Parameter(Position = 0)] [SupportsWildcards] public string[] Name { get; set; } = { "*" };
    [Parameter(Position = 1)] public Version? Version { get; set; }

    protected override void ProcessRecord() => Guard(null, () => WriteObject(ProxyCacheFilter.Select(Name, Version).ToList(), true));
}

/// <summary>Clear-MxcProxyCache: deletes cached proxies. The next import generates them again.</summary>
[Cmdlet(VerbsCommon.Clear, "MxcProxyCache", SupportsShouldProcess = true, DefaultParameterSetName = "Name")]
public sealed class ClearMxcProxyCacheCommand : ProxyCmdletBase
{
    [Parameter(Position = 0, ParameterSetName = "Name")] [SupportsWildcards] public string[] Name { get; set; } = { "*" };
    [Parameter(Position = 1, ParameterSetName = "Name")] public Version? Version { get; set; }
    [Parameter(Mandatory = true, ValueFromPipeline = true, ParameterSetName = "Entry")] public ProxyCacheEntry[] InputObject { get; set; } = Array.Empty<ProxyCacheEntry>();

    private int _tried;
    private readonly List<string> _failed = new();

    protected override void ProcessRecord()
    {
        foreach (var entry in ParameterSetName == "Entry" ? InputObject : ProxyCacheFilter.Select(Name, Version).ToArray())
        {
            if (!ShouldProcess(entry.Path, "Delete cached proxy")) continue;
            _tried++;
            try { ProxyCache.Remove(entry.Path); }
            catch (Exception e) when (e is MxcException or IOException or UnauthorizedAccessException)
            {
                var error = e as MxcException ?? new MxcException("MxcProxyCacheDelete", $"The cached proxy in {entry.Path} could not be deleted: {Names.Clause(e.Message)}. Check that you may delete it and that no other program has a file in it open.", inner: e);
                WriteError(new ErrorRecord(error, error.ErrorId, ErrorCategory.WriteError, entry));
                _failed.Add($"{entry.Path} ({error.ErrorId})");
            }
        }
    }

    protected override void EndProcessing()
    {
        if (_failed.Count > 0 && _tried > 1) WriteWarning($"{_failed.Count} of {_tried} cached proxies were not deleted: {string.Join(", ", _failed)}. The errors above say why.");
    }
}

internal static class ProxyCacheFilter
{
    public static IEnumerable<ProxyCacheEntry> Select(string[] names, Version? version)
    {
        var patterns = names.Select(n => WildcardPattern.Get(n, WildcardOptions.IgnoreCase | WildcardOptions.CultureInvariant)).ToList();
        return ProxyCache.Entries().Where(e => patterns.Any(p => p.IsMatch(e.Name)) && (version is null || e.Version == version));
    }
}
