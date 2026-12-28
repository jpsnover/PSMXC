using System.Collections;
using System.Collections.ObjectModel;
using System.Management.Automation;
using Microsoft.PowerShell.Mxc.ProxyGeneration;

namespace Microsoft.PowerShell.Mxc;

/// <summary>
/// Install-PSResource with -MxcPolicy (design D51): installs with the original, then generates the proxy in the cache, so
/// that the first contained import needs no container. The original's module has versions of its own, so its parameters
/// are taken from the one that is installed.
/// </summary>
[Cmdlet(VerbsLifecycle.Install, "PSResource", DefaultParameterSetName = "NameParameterSet", SupportsShouldProcess = true)]
public sealed class InstallPSResourceCommand : ProxyCmdletBase, IDynamicParameters
{
    internal const string Original = "Microsoft.PowerShell.PSResourceGet\\Install-PSResource";
    private static readonly HashSet<string> s_common = typeof(System.Management.Automation.Internal.CommonParameters).GetProperties().Select(p => p.Name).Append("WhatIf").Append("Confirm").ToHashSet(StringComparer.OrdinalIgnoreCase);
    // The engine fills these from the inner cmdlet's streams too; passed on as well, every entry would count double.
    private static readonly HashSet<string> s_outerOnly = new(StringComparer.OrdinalIgnoreCase) { "OutVariable", "ErrorVariable", "WarningVariable", "InformationVariable", "PipelineVariable", "OutBuffer" };

    /// <summary>An MxcPolicy, a registered name, or a path to MXC JSON.</summary>
    [Parameter] [ValidateNotNullOrEmpty] public object? MxcPolicy { get; set; }
    [Parameter] public SwitchParameter AllowUnenforced { get; set; }

    public object GetDynamicParameters()
    {
        var original = InvokeCommand.GetCommand(Original, CommandTypes.Cmdlet)
            ?? throw new MxcException("MxcServiceMissing", $"Install-PSResource needs the module Microsoft.PowerShell.PSResourceGet, which was not found. Check that $env:PSModulePath has the folder it is in; PowerShell brings it along in {Path.Combine(Path.GetDirectoryName(typeof(PSObject).Assembly.Location)!, "Modules")}.");
        var parameters = new RuntimeDefinedParameterDictionary();
        foreach (var p in original.Parameters.Values)
            if (!s_common.Contains(p.Name)) parameters.Add(p.Name, new RuntimeDefinedParameter(p.Name, p.ParameterType, new Collection<Attribute>(p.Attributes.ToList())));
        return parameters;
    }

    protected override void BeginProcessing()
    {
        // A policy that can't be used is reported before anything is installed.
        if (MxcPolicy is not null) Guard(MxcPolicy, () => CheckPolicy(MxcServices.Get<IMxcPolicyService>().Resolve(MxcPolicy, SessionState)));
        else if (AllowUnenforced) Guard(null, () => throw new MxcException("MxcPolicyRequired", "Nothing was installed: -AllowUnenforced accepts the gaps of a policy, but there is no policy. Add -MxcPolicy, or leave -AllowUnenforced out.", nameof(AllowUnenforced)));
    }

    private void CheckPolicy(MxcPolicy policy)
    {
        if (ContainmentPlanner.PermissiveField(policy) is { } field)
            throw new MxcException("MxcPermissivePolicy", $"Nothing was installed: in the policy {policy}, {field} allows what it should deny. Take that setting out of the policy.", field, policy);
        var gaps = MxcServices.Get<IMxcPolicyService>().GetEnforcementGaps(policy);
        if (gaps.Count > 0 && !AllowUnenforced)
            throw new MxcException("MxcUnenforcedPolicy", $"Nothing was installed: part of the policy {policy} would not be enforced here: {string.Join("; ", gaps.Select(g => $"{g.Field} ({g.Backend}: {g.Reason})"))}. Take those fields out of the policy, or accept the gaps with -AllowUnenforced.", gaps[0].Field, policy);
    }

    protected override void ProcessRecord()
    {
        var bound = MyInvocation.BoundParameters;
        var parameters = new Hashtable(StringComparer.OrdinalIgnoreCase);
        foreach (var (name, value) in bound)
            if (name is not (nameof(MxcPolicy) or nameof(AllowUnenforced)) && !s_outerOnly.Contains(name)) parameters[name] = value;
        if (MxcPolicy is null) { Forwarding.Run(this, Original, parameters); return; }

        var passThru = bound.TryGetValue("PassThru", out var p) && LanguagePrimitives.IsTrue(p);
        parameters["PassThru"] = new SwitchParameter(true);
        // The engine fills the caller's variables only from the last command of a pipeline, and here that is the one that takes
        // the output. So the original adds to the variables itself.
        foreach (var name in new[] { "ErrorVariable", "WarningVariable", "InformationVariable" })
            if (bound.TryGetValue(name, out var v) && v is string variable) parameters[name] = "+" + variable.TrimStart('+');
        var installed = new List<PSObject>();
        Forwarding.Run(this, Original, parameters, output: installed.Add);
        foreach (var item in installed)
        {
            if (Property(item, "Type") is "Module" && WasNamed(bound, Property(item, "Name")!)) MakeProxy(item);
            if (passThru) WriteObject(item);
        }
    }

    private static string? Property(PSObject o, string name) => o.Properties[name]?.Value?.ToString();

    /// <summary>A module that came along because another one needs it runs in that one's container and needs no proxy.</summary>
    private static bool WasNamed(Dictionary<string, object> bound, string name)
    {
        var names = bound.TryGetValue("Name", out var n) ? LanguagePrimitives.ConvertTo<string[]>(n)
            : bound.TryGetValue("InputObject", out var i) ? LanguagePrimitives.GetEnumerable(i)?.Cast<object>().Select(o => Property(PSObject.AsPSObject(o), "Name") ?? "").ToArray() : null;
        return names is null || names.Any(x => WildcardPattern.Get(x, WildcardOptions.IgnoreCase | WildcardOptions.CultureInvariant).IsMatch(name));
    }

    private int _proxies;
    private readonly List<string> _failed = new();

    /// <summary>The module is installed by now, so a failure here is reported and doesn't stop the rest.</summary>
    private void MakeProxy(PSObject item)
    {
        _proxies++;
        string name = Property(item, "Name")!, version = Property(item, "Version") ?? "", location = Property(item, "InstalledLocation") ?? "";
        try
        {
            var manifest = new[] { Path.Combine(location, name, version), Path.Combine(location, name), location }.Select(f => Path.Combine(f, name + ".psd1")).FirstOrDefault(f => Path.IsPathFullyQualified(f) && File.Exists(f))
                ?? throw new MxcException("MxcModuleNotFound", $"{name}.psd1 was not found below '{location}'. Get-InstalledPSResource {name} shows where the module is.");
            var module = ModuleSource.Resolve(name, manifest, null);
            module.StartHashing();
            var request = new ContainmentRequest(MxcPolicy, null, null, null, null, null, null, AllowUnenforced);
            var policy = ContainmentPlanner.Plan(module, request, MachineContainment.Load(MachineContainment.ConfigPath), SessionState.PSVariable.GetValue("PSModuleMxcPolicy"), SessionState, WriteWarning);
            var inputs = KeyInputs(module, policy);
            using var opening = new OpeningEntry(ProxyCache.FolderFor(module, inputs.ComputeKey()), inputs.ComputeKey());
            // Asked in a container of its own, which ends right after.
            using var session = MxcServices.Get<IMxcSessionService>().GetOrCreate(policy, new MxcSessionOptions
            {
                LanguageMode = policy.Sidecar.LanguageMode, EndpointLanguageMode = policy.Sidecar.EndpointLanguageMode, AllowUnenforced = AllowUnenforced, NoHostPrompt = true, Dedicated = true,
            });
            session.AddModule(module.Path);
            GetEntry(module, inputs, policy, session, opening).Dispose();
        }
        catch (Exception e) when (e is MxcException or IOException or UnauthorizedAccessException)
        {
            var x = e as MxcException;
            WriteError(new ErrorRecord(new MxcException(x?.ErrorId ?? "MxcProxyFileError", $"{name} {version} was installed, but its proxy could not be made: {Names.Clause(e.Message)}. Once that is settled, the first contained import makes the proxy.", x?.Field, x?.Policy, e),
                x?.ErrorId ?? "MxcProxyFileError", ErrorCategory.NotSpecified, (object?)x?.Policy ?? name));
            _failed.Add($"{name} {version} ({x?.ErrorId ?? "MxcProxyFileError"})");
        }
    }

    protected override void EndProcessing()
    {
        if (_failed.Count > 0 && _proxies > 1) WriteWarning($"{_failed.Count} of {_proxies} installed modules have no proxy yet: {string.Join(", ", _failed)}. The errors above say why.");
    }
}
