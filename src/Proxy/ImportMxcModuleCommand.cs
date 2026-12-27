using System.Management.Automation;
using System.Text.RegularExpressions;
using Microsoft.PowerShell.Mxc.ProxyGeneration;

namespace Microsoft.PowerShell.Mxc;

/// <summary>Import-MxcModule: loads a proxy here for a module that runs in an MXC container.</summary>
[Cmdlet(VerbsData.Import, "MxcModule", DefaultParameterSetName = "Policy")]
[OutputType(typeof(PSModuleInfo))]
public sealed class ImportMxcModuleCommand : ProxyCmdletBase
{
    [Parameter(Mandatory = true, Position = 0, ValueFromPipeline = true, ValueFromPipelineByPropertyName = true)]
    [ValidateNotNullOrEmpty]
    public string[] Name { get; set; } = Array.Empty<string>();

    /// <summary>An MxcPolicy, a registered name, or a path to MXC JSON.</summary>
    [Parameter(Position = 1, ParameterSetName = "Policy")]
    [ValidateNotNullOrEmpty]
    public object? MxcPolicy { get; set; }

    [Parameter(Mandatory = true, ParameterSetName = "Session")]
    [ValidateNotNull]
    public IMxcSession? MxcSession { get; set; }

    [Parameter] public PSLanguageMode LanguageMode { get; set; }
    [Parameter] public PSLanguageMode EndpointLanguageMode { get; set; }
    [Parameter] public MxcStateSync StateSync { get; set; }
    [Parameter] public string[]? AllowEnvironmentBackflow { get; set; }
    [Parameter] public MxcUngrantedLocation OnUngrantedLocation { get; set; }
    [Parameter] public MxcStart MxcStart { get; set; }
    [Parameter] public SwitchParameter AllowUnenforced { get; set; }
    [Parameter] public SwitchParameter NoHostPrompt { get; set; }
    [Parameter] public string[]? ShareVariable { get; set; }
    [Parameter] [Alias("Version")] public Version? MinimumVersion { get; set; }
    [Parameter] public Version? MaximumVersion { get; set; }
    [Parameter] public Version? RequiredVersion { get; set; }
    [Parameter] [ValidatePattern(@"\A[A-Za-z0-9_]{1,64}\z")] public string? Prefix { get; set; }
    [Parameter] public SwitchParameter Global { get; set; }
    [Parameter] public SwitchParameter DisableNameChecking { get; set; }
    [Parameter] public SwitchParameter NoClobber { get; set; }
    [Parameter] public SwitchParameter Force { get; set; }
    [Parameter] public SwitchParameter PassThru { get; set; }

    private T? Given<T>(string name, T value) where T : struct => MyInvocation.BoundParameters.ContainsKey(name) ? value : null;

    protected override void ProcessRecord()
    {
        foreach (var name in Name) Guard(name, () => Import(name));
    }

    private void Import(string name)
    {
        var module = ResolveModule(name, MinimumVersion, MaximumVersion, RequiredVersion);
        module.StartHashing();
        // The machine's rules come first; nothing the caller passes can skip them.
        var machine = MachineContainment.Load(MachineContainment.ConfigPath);
        var request = new ContainmentRequest(MxcPolicy, MxcSession, Given(nameof(LanguageMode), LanguageMode), Given(nameof(EndpointLanguageMode), EndpointLanguageMode),
            Given(nameof(StateSync), StateSync), Given(nameof(OnUngrantedLocation), OnUngrantedLocation), AllowEnvironmentBackflow, AllowUnenforced);
        var policy = ContainmentPlanner.Plan(module, request, machine, SessionState.PSVariable.GetValue("PSModuleMxcPolicy"), SessionState, WriteWarning);
        if (module.IsBinary && policy.Sidecar.LanguageMode != PSLanguageMode.FullLanguage)
            WriteWarning($"{module.Name} contains compiled code, which {policy.Sidecar.LanguageMode} does not restrict. Only the MXC policy holds it.");

        var inputs = KeyInputs(module, policy);
        var key = inputs.ComputeKey();
        using var opening = new OpeningEntry(ProxyCache.FolderFor(module, key), key);
        var session = GetSession(policy, out var owned);
        SessionUse.Add(session, module.Path, owned);
        var attached = false;
        try
        {
            var (old, uncontained) = FindLoaded(module);
            if (!Force && old is not null && MxcProxyModules.Find(old)?.Session == session && old.Prefix == (Prefix ?? ""))
            {
                if (PassThru) WriteObject(old);
                return;
            }
            session.AddModule(module.Path);
            using var entry = GetEntry(module, inputs, policy, session, opening);
            RefuseReservedNames(entry.Entry);
            // The proxy replaces an earlier one of the same module; its type data must go before we look at the host's.
            if (old is not null) Run(s_removeModule, old);
            if (uncontained)
                WriteWarning($"{module.Name} is already loaded in this process, uncontained. Its code stays loaded; the contained commands take its place.");
            using var fitting = ExcludeForeignTypes(module, policy, entry.Entry);
            Load(module, session, policy, (fitting ?? entry).Entry);
            attached = true;
        }
        finally
        {
            if (!attached)
            {
                try { SessionUse.Release(session, module.Path); }
                // The import's own error is the one to report.
                catch (Exception e) when (e is MxcException or InvalidOperationException or IOException) { }
            }
        }
        if (MxcStart == MxcStart.Eager)
            // A failure shows in the session's state and is reported by the first command.
            _ = Task.Run(() => { try { session.EnsureStarted(); } catch (Exception) { } });
    }

    private IMxcSession GetSession(MxcPolicy policy, out bool owned)
    {
        owned = false;
        if (MxcSession is not null) return MxcSession;
        var service = MxcServices.Get<IMxcSessionService>();
        var before = service.Sessions;
        MxcSessionOptions Options(bool dedicated)
        {
            var o = new MxcSessionOptions
            {
                Start = MxcStart, LanguageMode = policy.Sidecar.LanguageMode, EndpointLanguageMode = policy.Sidecar.EndpointLanguageMode,
                AllowUnenforced = AllowUnenforced, NoHostPrompt = NoHostPrompt, Dedicated = dedicated,
            };
            if (ShareVariable is not null) o.ShareVariable.AddRange(ShareVariable);
            return o;
        }
        var session = service.GetOrCreate(policy, Options(false));
        // A shared session keeps the options it was made with. These two matter for safety, so a mismatch gets its own.
        if (session.Options.NoHostPrompt != NoHostPrompt || !session.Options.ShareVariable.ToHashSet(StringComparer.OrdinalIgnoreCase).SetEquals(ShareVariable ?? Array.Empty<string>()))
            session = service.GetOrCreate(policy, Options(true));
        owned = true;
        foreach (var s in before) if (ReferenceEquals(s, session)) owned = false;
        return session;
    }

    private static ProxyKeyInputs KeyInputs(ModuleSource module, MxcPolicy policy)
    {
        var side = policy.Sidecar;
        return new ProxyKeyInputs(module.FilesHash, MxcServices.Get<IMxcPolicyService>().GetHash(policy), side.LanguageMode.ToString(), side.EndpointLanguageMode.ToString(), EngineVersion);
    }

    private LockedEntry GetEntry(ModuleSource module, ProxyKeyInputs inputs, MxcPolicy policy, IMxcSession session, OpeningEntry opening)
    {
        return Open(module, inputs, policy, () =>
        {
            var shipped = ProxyCache.TryReadMetadata(Path.Combine(module.Base, ModuleSource.ShippedFolder), module.FilesHash, inputs.LanguageMode);
            if (shipped is not null) WriteVerbose($"{module.Name}: using the metadata shipped with the module.");
            return shipped ?? QueryMetadata(session, module);
        }, opening);
    }

    private LockedEntry Open(ModuleSource module, ProxyKeyInputs inputs, MxcPolicy policy, Func<string> metadata, OpeningEntry? opening = null)
    {
        var key = inputs.ComputeKey();
        var folder = ProxyCache.FolderFor(module, key);
        if ((opening is not null ? opening.Take() : ProxyCache.TryOpen(folder, key, out var found) ? found : null) is { } hit) { WriteVerbose($"{module.Name}: proxy loaded from {folder}."); return hit; }
        // Before the container is asked for anything.
        CacheLinks.RefuseAbove(folder);
        string? json = null;
        if (CacheLinks.Find(folder) is { } link)
            WriteWarning($"{module.Name}: the cached proxy is not used, because {link} is a link. It is generated again without the link.");
        else if (Directory.Exists(folder))
        {
            WriteWarning($"{module.Name}: the cached proxy was changed or damaged, so it is generated again.");
            json = ProxyCache.TryReadMetadata(folder, inputs.FilesHash, inputs.LanguageMode);
        }
        ProxyCache.Write(folder, module, json ?? metadata(), inputs, policy.ToString());
        return ProxyCache.TryOpen(folder, key, out var written) ? written : throw new MxcException("MxcProxyDamaged", $"The proxy written to {folder} could not be read back.");
    }

    /// <summary>Design D18: a proxy is a function, and functions win over cmdlets.</summary>
    private void RefuseReservedNames(ProxyCacheEntry entry)
    {
        var taken = entry.Commands.Concat(entry.Aliases).Select(n => WithPrefix(n, Prefix)).Where(ReservedNames.Contains).ToList();
        if (taken.Count > 0)
            throw new MxcException("MxcReservedCommandName", $"{entry.Name} was not imported, because it would replace commands of PowerShell itself: {string.Join(", ", taken)}. Import it with -Prefix to give its commands other names.", "Prefix");
    }

    /// <summary>The name Import-Module -Prefix gives a command.</summary>
    internal static string WithPrefix(string name, string? prefix)
    {
        if (string.IsNullOrEmpty(prefix)) return name;
        var dash = name.IndexOf('-');
        return dash > 0 ? name[..(dash + 1)] + prefix + name[(dash + 1)..] : prefix + name;
    }

    /// <summary>
    /// Design D17: checked on every import, because a cached proxy can meet a different host. When the host claims some
    /// of the types, a variant without them is generated from the cached metadata; no container is needed.
    /// </summary>
    private LockedEntry? ExcludeForeignTypes(ModuleSource module, MxcPolicy policy, ProxyCacheEntry entry)
    {
        var claimed = new SortedSet<string>(StringComparer.OrdinalIgnoreCase);
        if (entry.TypeNames.Count > 0)
        {
            claimed.UnionWith(entry.TypeNames.Where(TypeScope.ExistsInHost));
            var patterns = entry.TypeNames.SelectMany(TypeScope.ForViews).Select(WildcardPattern.Escape).ToArray();
            var taken = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            foreach (var t in Run(s_getTypeData, patterns)) if (t.BaseObject is System.Management.Automation.Runspaces.TypeData d) taken.Add(TypeScope.Real(d.TypeName));
            foreach (var f in Run(s_getFormatData, patterns)) if (f.BaseObject is ExtendedTypeDefinition d) taken.UnionWith(d.TypeNames.Select(TypeScope.Real));
            claimed.UnionWith(entry.TypeNames.Where(taken.Contains));
        }
        var foreign = entry.ForeignTypes.Concat(claimed).Distinct(StringComparer.OrdinalIgnoreCase).ToList();
        if (foreign.Count > 0)
            WriteWarning($"{module.Name}: format and type data for {string.Join(", ", foreign.Take(10))}{(foreign.Count > 10 ? $" and {foreign.Count - 10} more" : "")} was left out, because these types belong to PowerShell, .NET or another module.");
        if (claimed.Count == 0) return null;
        var inputs = new ProxyKeyInputs(entry.FilesHash, entry.PolicyHash, entry.LanguageMode, entry.EndpointLanguageMode, entry.PSVersion) { ExcludedTypes = claimed.Select(c => c.ToLowerInvariant()).ToList() };
        return Open(module, inputs, policy, () => ProxyCache.TryReadMetadata(entry.Path, entry.FilesHash) ?? throw new MxcException("MxcProxyDamaged", $"The cached proxy in {entry.Path} is damaged."));
    }

    private void Load(ModuleSource module, IMxcSession session, MxcPolicy policy, ProxyCacheEntry entry)
    {
        // Again, now with what the container must evaluate for the format views.
        if (entry.ComputedMembers.Count > 0) session.AddModule(module.Path, entry.ComputedMembers);
        foreach (var d in entry.Dropped) WriteVerbose($"{module.Name}: not available in the host: {d}");
        PSModuleInfo? proxy = null;
        foreach (var r in Run(s_importModule, entry.ManifestPath, Prefix ?? "", Global.ToBool(), DisableNameChecking.ToBool(), NoClobber.ToBool()))
            if (r.BaseObject is PSModuleInfo m) proxy = m;
        if (proxy is null) throw new MxcException("MxcProxyDamaged", $"The proxy in {entry.Path} did not load as a module.");
        MxcProxyModules.Bind(proxy, new MxcProxyBinding(session, module.Name, module.Path));
        MxcProxyHost.Attach(proxy, entry);
        proxy.OnRemove = ScriptBlock.Create("param($module) [Microsoft.PowerShell.Mxc.MxcProxyHost]::OnRemoved($module)");
        var o = PSObject.AsPSObject(proxy);
        o.Properties.Add(new PSNoteProperty("MxcPolicy", policy));
        o.Properties.Add(new PSNoteProperty("MxcSession", session));
        if (PassThru) WriteObject(proxy);
    }

    /// <summary>The proxy already loaded for this module (never more than one), and whether the module itself is loaded here.</summary>
    private (PSModuleInfo? Proxy, bool Uncontained) FindLoaded(ModuleSource module)
    {
        PSModuleInfo? proxy = null;
        var uncontained = false;
        foreach (var o in Run(s_getModule, module.Name))
        {
            if (o.BaseObject is not PSModuleInfo m) continue;
            if (MxcProxyModules.Find(m) is { } b) { if (ModuleSource.PathComparer.Equals(b.ModuleManifestPath, module.Path)) proxy = m; }
            else uncontained |= ModuleSource.PathComparer.Equals(m.ModuleBase, module.Base);
        }
        return (proxy, uncontained);
    }

    // Fixed text; every value is an argument. These run in the caller's own scope, so that the proxy lands there, and must
    // not declare anything, not even a parameter: it would overwrite the caller's variable of that name (design D38).
    private static readonly ScriptBlock s_getModule = ScriptBlock.Create("Microsoft.PowerShell.Core\\Get-Module -Name $args[0]"),
        s_removeModule = ScriptBlock.Create("Microsoft.PowerShell.Core\\Remove-Module -ModuleInfo $args[0] -Force"),
        s_importModule = ScriptBlock.Create("Microsoft.PowerShell.Core\\Import-Module -Name $args[0] -Prefix $args[1] -Global:$args[2] -DisableNameChecking:$args[3] -NoClobber:$args[4] -PassThru -Force -ErrorAction Stop"),
        s_getTypeData = ScriptBlock.Create("Microsoft.PowerShell.Utility\\Get-TypeData -TypeName $args[0]"),
        s_getFormatData = ScriptBlock.Create("Microsoft.PowerShell.Utility\\Get-FormatData -TypeName $args[0]");

    // Not "params object[]": an array of strings would be taken for the whole argument list.
    private ICollection<PSObject> Run(ScriptBlock script, object first, params object[] more)
    {
        var arguments = new object[more.Length + 1];
        arguments[0] = first;
        more.CopyTo(arguments, 1);
        return SessionState.InvokeCommand.InvokeScript(SessionState, script, arguments);
    }
}
