using System.Collections;
using System.Management.Automation;
using System.Management.Automation.Runspaces;
using System.Reflection;
using Microsoft.Management.Infrastructure;
using Microsoft.PowerShell.Commands;
using Microsoft.PowerShell.Mxc.ProxyGeneration;

namespace Microsoft.PowerShell.Mxc;

/// <summary>
/// Import-Module with -MxcPolicy (design D51). The parameters above the Mxc ones are those of the built-in cmdlet and must
/// stay equal to them. Without a containment parameter, a rule or a module that asks for containment, the built-in runs.
/// </summary>
[Cmdlet(VerbsData.Import, "Module", DefaultParameterSetName = NameSet)]
[OutputType(typeof(PSModuleInfo))]
public sealed class ImportModuleCommand : ProxyCmdletBase, IDynamicParameters
{
    private const string NameSet = "Name", SessionSet = "PSSession", CimSet = "CimSession", WindowsSet = "WinCompat", FullSet = "FullyQualifiedName",
        FullSessionSet = "FullyQualifiedNameAndPSSession", FullWindowsSet = "FullyQualifiedNameAndWinCompat", AssemblySet = "Assembly", InfoSet = "ModuleInfo";

    [Parameter] public SwitchParameter Global { get; set; }
    [Parameter] [ValidateNotNull] public string? Prefix { get; set; }

    [Parameter(ParameterSetName = NameSet, Mandatory = true, ValueFromPipeline = true, Position = 0)]
    [Parameter(ParameterSetName = SessionSet, Mandatory = true, ValueFromPipeline = true, Position = 0)]
    [Parameter(ParameterSetName = CimSet, Mandatory = true, ValueFromPipeline = true, Position = 0)]
    [Parameter(ParameterSetName = WindowsSet, Mandatory = true, ValueFromPipeline = true, Position = 0)]
    [ValidateTrustedData]
    public string[] Name { get; set; } = Array.Empty<string>();

    [Parameter(ParameterSetName = FullSet, Mandatory = true, ValueFromPipeline = true, Position = 0)]
    [Parameter(ParameterSetName = FullSessionSet, Mandatory = true, ValueFromPipeline = true, Position = 0)]
    [Parameter(ParameterSetName = FullWindowsSet, Mandatory = true, ValueFromPipeline = true, Position = 0)]
    [ValidateTrustedData]
    public ModuleSpecification[]? FullyQualifiedName { get; set; }

    [Parameter(ParameterSetName = AssemblySet, Mandatory = true, ValueFromPipeline = true, Position = 0)]
    [ValidateTrustedData]
    public Assembly[]? Assembly { get; set; }

    [Parameter] [ValidateNotNull] public string[]? Function { get; set; }
    [Parameter] [ValidateNotNull] public string[]? Cmdlet { get; set; }
    [Parameter] [ValidateNotNull] public string[]? Variable { get; set; }
    [Parameter] [ValidateNotNull] public string[]? Alias { get; set; }
    [Parameter] public SwitchParameter Force { get; set; }

    [Parameter(ParameterSetName = NameSet)]
    [Parameter(ParameterSetName = FullSet)]
    [Parameter(ParameterSetName = InfoSet)]
    [Parameter(ParameterSetName = AssemblySet)]
    [Parameter(ParameterSetName = SessionSet)]
    [Parameter(ParameterSetName = CimSet)]
    [Parameter(ParameterSetName = FullSessionSet)]
    public SwitchParameter SkipEditionCheck { get; set; }

    [Parameter] public SwitchParameter PassThru { get; set; }
    [Parameter] public SwitchParameter AsCustomObject { get; set; }

    [Parameter(ParameterSetName = NameSet)]
    [Parameter(ParameterSetName = SessionSet)]
    [Parameter(ParameterSetName = CimSet)]
    [Parameter(ParameterSetName = WindowsSet)]
    [Alias("Version")]
    public Version? MinimumVersion { get; set; }

    [Parameter(ParameterSetName = NameSet)]
    [Parameter(ParameterSetName = SessionSet)]
    [Parameter(ParameterSetName = CimSet)]
    [Parameter(ParameterSetName = WindowsSet)]
    public string? MaximumVersion { get; set; }

    [Parameter(ParameterSetName = NameSet)]
    [Parameter(ParameterSetName = SessionSet)]
    [Parameter(ParameterSetName = CimSet)]
    [Parameter(ParameterSetName = WindowsSet)]
    public Version? RequiredVersion { get; set; }

    [Parameter(ParameterSetName = InfoSet, Mandatory = true, ValueFromPipeline = true, Position = 0)]
    [ValidateTrustedData]
    public PSModuleInfo[]? ModuleInfo { get; set; }

    [Parameter] [Alias("Args")] public object[]? ArgumentList { get; set; }
    [Parameter] public SwitchParameter DisableNameChecking { get; set; }
    [Parameter] [Alias("NoOverwrite")] public SwitchParameter NoClobber { get; set; }
    [Parameter] [ValidateSet("Local", "Global")] public string? Scope { get; set; }

    [Parameter(ParameterSetName = SessionSet, Mandatory = true)]
    [Parameter(ParameterSetName = FullSessionSet, Mandatory = true)]
    [ValidateNotNull]
    public PSSession? PSSession { get; set; }

    [Parameter(ParameterSetName = CimSet, Mandatory = true)] [ValidateNotNull] public CimSession? CimSession { get; set; }
    [Parameter(ParameterSetName = CimSet)] [ValidateNotNull] public Uri? CimResourceUri { get; set; }
    [Parameter(ParameterSetName = CimSet)] [ValidateNotNullOrEmpty] public string? CimNamespace { get; set; }

    [Parameter(ParameterSetName = WindowsSet, Mandatory = true)]
    [Parameter(ParameterSetName = FullWindowsSet, Mandatory = true)]
    [Alias("UseWinPS")]
    public SwitchParameter UseWindowsPowerShell { get; set; }

    /// <summary>An MxcPolicy, a registered name, or a path to MXC JSON.</summary>
    [Parameter] [ValidateNotNullOrEmpty] public object? MxcPolicy { get; set; }
    [Parameter] [ValidateNotNull] public IMxcSession? MxcSession { get; set; }
    [Parameter] public PSLanguageMode LanguageMode { get; set; }
    [Parameter] public PSLanguageMode EndpointLanguageMode { get; set; }
    [Parameter] public MxcStateSync StateSync { get; set; }
    [Parameter] public MxcUngrantedLocation OnUngrantedLocation { get; set; }
    [Parameter] public MxcStart MxcStart { get; set; }
    [Parameter] public string[]? ShareVariable { get; set; }

    /// <summary>
    /// Bound after the parameters above, so that abbreviations of the built-in's parameters keep their meaning:
    /// -Al is -Alias and -No is -NoClobber.
    /// </summary>
    public sealed class LateParameters
    {
        [Parameter] public string[]? AllowEnvironmentBackflow { get; set; }
        [Parameter] public SwitchParameter AllowUnenforced { get; set; }
        [Parameter] public SwitchParameter NoHostPrompt { get; set; }
    }
    public object GetDynamicParameters() => new LateParameters();

    private static readonly string[] s_containment = { nameof(MxcPolicy), nameof(MxcSession), nameof(LanguageMode), nameof(EndpointLanguageMode), nameof(StateSync), nameof(OnUngrantedLocation),
        nameof(MxcStart), nameof(ShareVariable), nameof(LateParameters.AllowEnvironmentBackflow), nameof(LateParameters.AllowUnenforced), nameof(LateParameters.NoHostPrompt) };
    // What a contained import has too. Any other parameter that was given is refused by name.
    private static readonly string[] s_shared = { nameof(Global), nameof(Scope), nameof(Prefix), nameof(Force), nameof(PassThru), nameof(DisableNameChecking), nameof(NoClobber) };
    private static readonly string[] s_selection = { nameof(Name), nameof(FullyQualifiedName), nameof(ModuleInfo), nameof(MinimumVersion), nameof(MaximumVersion), nameof(RequiredVersion) };
    // The outer cmdlet fills these from the inner one's streams; filled twice, every entry would count double.
    private static readonly HashSet<string> s_outerOnly = new(StringComparer.OrdinalIgnoreCase) { "OutVariable", "ErrorVariable", "WarningVariable", "InformationVariable", "PipelineVariable", "OutBuffer" };
    private static readonly HashSet<string> s_common = typeof(System.Management.Automation.Internal.CommonParameters).GetProperties().Select(p => p.Name).ToHashSet(StringComparer.OrdinalIgnoreCase);

    protected override void ProcessRecord()
    {
        var bound = MyInvocation.BoundParameters;
        var asked = s_containment.Any(bound.ContainsKey);
        // Code that runs in another computer's session is not loaded here; only its proxies are.
        if (!asked && (bound.ContainsKey(nameof(PSSession)) || bound.ContainsKey(nameof(CimSession)))) { BuiltIn(); return; }

        List<(object Item, ImportPlan Plan)>? plans = null;
        Guard(Target(), () => plans = Plan(asked));
        if (plans!.TrueForAll(static p => !p.Plan.Contained && p.Plan.Path is null)) { BuiltIn(); return; }
        // Every refusal comes before anything is loaded.
        if (plans.Exists(static p => p.Plan.Contained)) Guard(Target(), RefuseUnsupported);
        foreach (var (item, plan) in plans)
        {
            if (plan.Contained) Contained(plan.Path!);
            else BuiltIn(item, plan.Path);
        }
    }

    private object? Target() => ParameterSetName switch
    {
        FullSet or FullSessionSet or FullWindowsSet => FullyQualifiedName, AssemblySet => Assembly, InfoSet => ModuleInfo, _ => Name,
    };

    private List<(object, ImportPlan)> Plan(bool asked)
    {
        if (asked) RefuseUnsupported();
        var decision = asked ? null : new ImportDecision(SessionState, MachineContainment.Load(MachineContainment.ConfigPath), SessionState.PSVariable.GetValue("PSModuleMxcPolicy"));
        var plans = new List<(object, ImportPlan)>();
        ImportPlan Named(string name, Version? minimum, Version? maximum, Version? required, Guid? guid) => decision is not null
            ? decision.ForName(name, minimum, maximum, required, guid)
            : new(true, ImportDecision.Choose(name, SessionState, minimum, maximum, required, guid) ?? throw ImportDecision.NotFound(name, minimum, maximum, required, guid));

        switch (ParameterSetName)
        {
            case FullSet or FullWindowsSet:
                foreach (var s in FullyQualifiedName!) plans.Add((s, Named(s.Name, s.Version, Maximum(s.MaximumVersion), s.RequiredVersion, s.Guid)));
                break;
            case AssemblySet:
                // An assembly is in this process already, so it can only be refused.
                foreach (var a in Assembly!)
                {
                    if (a is { IsDynamic: false, Location.Length: > 0 } && decision!.ForFile(a.Location).Contained)
                        throw new MxcException("MxcUnsupportedParameter", $"{a.GetName().Name} must be contained, which -Assembly can't do: the assembly is loaded in this process. Import {a.Location} with -Name instead, which runs it in a container.", nameof(Assembly));
                    plans.Add((a, new(false, null)));
                }
                break;
            case InfoSet:
                foreach (var m in ModuleInfo!)
                {
                    // Proxies of contained modules, and modules that exist only in memory.
                    if (MxcProxyModules.Find(m) is not null) { plans.Add((m, new(false, null))); continue; }
                    if (FileOf(m) is not { } file)
                    {
                        if (asked) throw new MxcException("MxcUnsupportedParameter", $"{m.Name} can't be contained: it has no file that a container could load (its path is {Names.Show(m.Path)}). Save it as a .psm1 file and import that.", nameof(ModuleInfo));
                        plans.Add((m, new(false, null)));
                    }
                    else plans.Add((m, asked ? new(true, file) : decision!.ForFile(file)));
                }
                break;
            default:
                foreach (var n in Name) plans.Add((n, Named(n, MinimumVersion, Maximum(MaximumVersion), RequiredVersion, null)));
                break;
        }
        return plans;
    }

    /// <summary>The module's manifest where it has one: a loaded module's own path is its script file.</summary>
    private static string? FileOf(PSModuleInfo m)
    {
        if (string.IsNullOrEmpty(m.Path) || !Path.IsPathFullyQualified(m.Path) || !File.Exists(m.Path)) return null;
        var manifest = Path.Combine(m.ModuleBase, m.Name + ".psd1");
        return File.Exists(manifest) ? manifest : m.Path;
    }

    /// <summary>The engine's rule: a star stands for the highest number.</summary>
    private static Version? Maximum(string? version) => version is null ? null
        : Version.TryParse(version.EndsWith('*') ? version[..^1] + "999999999" : version, out var v) ? v
        : throw new MxcException("MxcUnsupportedVersion", $"Nothing was imported: MaximumVersion '{version}' is not a version. Give one such as 2.1, or 2.* for the highest that starts with 2.", nameof(MaximumVersion));

    private void RefuseUnsupported()
    {
        var bound = MyInvocation.BoundParameters;
        if (MxcSession is not null && MxcPolicy is not null)
            throw new MxcException("MxcUnsupportedParameter", "-MxcPolicy and -MxcSession can't be used together, so nothing was imported: a session has its own policy. Leave one of them out.", nameof(MxcPolicy));
        foreach (var name in bound.Keys)
        {
            if (s_containment.Contains(name) || s_shared.Contains(name) || s_selection.Contains(name) || s_common.Contains(name)) continue;
            // -Switch:$false asks for nothing.
            if (bound[name] is SwitchParameter { IsPresent: false }) continue;
            throw new MxcException("MxcUnsupportedParameter", $"-{name} can't be used for a module that is contained, so nothing was imported. Leave it out; Get-Command Import-MxcModule -Syntax lists what a contained import takes.", name);
        }
    }

    private void BuiltIn(object? item = null, string? path = null)
    {
        var parameters = new Hashtable(StringComparer.OrdinalIgnoreCase);
        foreach (var (name, value) in MyInvocation.BoundParameters) if (!s_outerOnly.Contains(name)) parameters[name] = value;
        var selection = ParameterSetName switch { FullSet or FullSessionSet or FullWindowsSet => nameof(FullyQualifiedName), AssemblySet => nameof(Assembly), InfoSet => nameof(ModuleInfo), _ => nameof(Name) };
        if (path is not null)
        {
            // Naming the file that was checked leaves the engine no other choice.
            parameters.Remove(selection);
            parameters[selection = nameof(Name)] = WildcardPattern.Escape(path);
        }
        else if (item is not null) parameters[selection] = item;
        Forwarding.Run(this, "Microsoft.PowerShell.Core\\Import-Module", parameters, selection);
    }

    private static readonly CmdletInfo s_importMxcModule = new("Import-MxcModule", typeof(ImportMxcModuleCommand));

    private void Contained(string path)
    {
        var parameters = new Hashtable(StringComparer.OrdinalIgnoreCase) { [nameof(Name)] = path };
        foreach (var (name, value) in MyInvocation.BoundParameters)
            if (s_containment.Contains(name) || s_shared.Contains(name) || (s_common.Contains(name) && !s_outerOnly.Contains(name))) parameters[name] = value;
        Forwarding.Run(this, s_importMxcModule, parameters, nameof(Name));
    }
}
