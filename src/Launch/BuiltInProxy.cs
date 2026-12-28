using System.Collections;
using System.Collections.ObjectModel;
using System.Management.Automation;
using System.Management.Automation.Runspaces;
using System.Reflection;

namespace Microsoft.PowerShell.Mxc;

/// <summary>
/// A built-in command with -MxcPolicy added (docs/design.md D51). Without it the built-in cmdlet runs, in the caller's
/// scope, with what was given. With it the matching Mxc cmdlet runs, and a parameter it cannot honour is an error. The
/// built-in's parameters are taken from the built-in when the command is bound, so they are those of this PowerShell.
/// </summary>
public abstract class MxcBuiltInProxyCommand : PSCmdlet, IDynamicParameters, IDisposable
{
    // The name cannot clash with a variable that $using: looks up.
    private const string Forwarder = "param($__mxcCommand, $__mxcParameters) & $__mxcCommand @__mxcParameters";

    private static readonly PropertyInfo? s_pipelineObject =
        typeof(Cmdlet).GetProperty("CurrentPipelineObject", BindingFlags.Instance | BindingFlags.NonPublic);

    private SteppablePipeline? _pipeline;

    [Parameter]
    [ValidateNotNull]
    public object? MxcPolicy { get; set; }

    /// <summary>The built-in cmdlet, with its module.</summary>
    private protected abstract string Original { get; }

    /// <summary>The built-in's parameters that a contained run honours.</summary>
    private protected virtual string[] Honoured => Array.Empty<string>();

    /// <summary>
    /// Parameters of the built-in that the proxy declares itself. PowerShell binds a shortened name before it asks for
    /// the other parameters, so one that begins a common parameter's name, such as -Verb, would become that parameter.
    /// </summary>
    private protected virtual string[] Declared => Array.Empty<string>();

    /// <summary>The policy of a contained run that -MxcPolicy did not ask for, or null.</summary>
    private protected virtual object? ImpliedPolicy => null;

    /// <summary>What a contained run takes beside the built-in's parameters.</summary>
    private protected virtual (string Name, Type Type)[] Added => new[]
    {
        ("MxcDenialVariable", typeof(string)), ("AllowUnenforced", typeof(SwitchParameter)),
        ("WorkingDirectory", typeof(string)), ("Environment", typeof(IDictionary)),
    };

    private protected virtual bool Contained => MyInvocation.BoundParameters.ContainsKey(nameof(MxcPolicy));

    private CmdletInfo BuiltIn => InvokeCommand.GetCmdlet(Original)
        ?? throw new MxcRefusalException("MxcBuiltInUnavailable",
            $"Nothing was run: the built-in cmdlet {Original}, which this one stands in for, is not in this session. " +
            $"Import its module: Import-Module {Original.Split('\\')[0]}");

    public object GetDynamicParameters()
    {
        var parameters = new RuntimeDefinedParameterDictionary();
        var contained = Contained;
        var defaultSet = GetType().GetCustomAttribute<CmdletAttribute>()!.DefaultParameterSetName;
        foreach (var parameter in BuiltIn.Parameters.Values)
        {
            if (IsCommon(parameter.Name) || Declared.Contains(parameter.Name)) continue;
            var attributes = new Collection<Attribute>();
            foreach (var attribute in parameter.Attributes)
            {
                // Contained, a built-in parameter set must not make the binder ask for, say, a computer name.
                attributes.Add(contained && attribute is ParameterAttribute { Mandatory: true } mandatory
                    ? Optional(mandatory) : attribute);
            }
            // Contained, every parameter also belongs to the default set. PowerShell then binds it there, to be honoured
            // or refused by name, instead of failing to tell which of the sets for other computers is meant.
            if (contained && !attributes.OfType<ParameterAttribute>().Any(a =>
                    a.ParameterSetName == defaultSet || a.ParameterSetName == ParameterAttribute.AllParameterSets))
                attributes.Add(new ParameterAttribute { ParameterSetName = defaultSet });
            parameters.Add(parameter.Name, new RuntimeDefinedParameter(parameter.Name, parameter.ParameterType, attributes));
        }
        // Only with -MxcPolicy: otherwise they would change which abbreviations of the built-in's parameters are unique.
        if (contained)
        {
            foreach (var (name, type) in Added)
                if (!parameters.ContainsKey(name))
                    parameters.Add(name, new RuntimeDefinedParameter(name, type, new Collection<Attribute> { new ParameterAttribute() }));
        }
        return parameters;
    }

    private static ParameterAttribute Optional(ParameterAttribute a) => new()
    {
        ParameterSetName = a.ParameterSetName, Position = a.Position, ValueFromPipeline = a.ValueFromPipeline,
        ValueFromPipelineByPropertyName = a.ValueFromPipelineByPropertyName,
        ValueFromRemainingArguments = a.ValueFromRemainingArguments, DontShow = a.DontShow,
    };

    private static bool IsCommon(string name) => CommonParameters.Contains(name) || OptionalCommonParameters.Contains(name);

    protected override void BeginProcessing()
    {
        if (!Contained)
        {
            Forward(BuiltIn, new Hashtable(MyInvocation.BoundParameters, StringComparer.OrdinalIgnoreCase));
            return;
        }
        RejectWhatCannotBeHonoured();
        BeginContained();
    }

    protected override void ProcessRecord()
    {
        if (Contained) RejectWhatCannotBeHonoured();
        if (!MyInvocation.ExpectingInput || _pipeline is null) return;
        if (s_pipelineObject is null)
            Fail("MxcPipelineInputUnsupported",
                $"{MyInvocation.MyCommand.Name} could not take its pipeline input: PowerShell {MxcRefusalException.PowerShellVersion} does " +
                $"not let it be passed on to {Original}. With -MxcPolicy, use Invoke-MxcCommand or Start-MxcJob, which take it themselves.");
        _pipeline.Process(s_pipelineObject!.GetValue(this));
    }

    protected override void EndProcessing()
    {
        if (_pipeline is not null) _pipeline.End();
        else if (Contained) EndContained();
    }

    public void Dispose()
    {
        _pipeline?.Dispose();
        _pipeline = null;
    }

    private protected virtual void BeginContained() { }
    private protected virtual void EndContained() { }

    private protected void Forward(CommandInfo command, Hashtable parameters)
    {
        // What the command writes reaches this cmdlet's variables by itself. Passed on, "+name" would collect it twice.
        foreach (var name in new[] { "OutVariable", "ErrorVariable", "WarningVariable", "InformationVariable", "PipelineVariable" })
            parameters.Remove(name);
        if (parameters.ContainsKey("OutBuffer")) parameters["OutBuffer"] = 1;
        // Made in the caller's session state: it is where the command runs a script block and looks up $using:.
        var forwarder = InvokeCommand.NewScriptBlock(Forwarder);
        _pipeline = forwarder.GetSteppablePipeline(MyInvocation.CommandOrigin, new object[] { command, parameters });
        _pipeline.Begin(this);
    }

    private protected static CmdletInfo Mxc<T>(string name) where T : Cmdlet => new(name, typeof(T));

    /// <summary>The bound parameters a contained run takes, under the names its cmdlet knows them by.</summary>
    private protected Hashtable ContainedParameters(params string[] without)
    {
        var parameters = new Hashtable(MyInvocation.BoundParameters, StringComparer.OrdinalIgnoreCase);
        foreach (var name in without) parameters.Remove(name);
        if (ImpliedPolicy is { } implied) parameters[nameof(MxcPolicy)] = implied;
        foreach (var name in BuiltIn.Parameters.Keys)
            if (!IsCommon(name) && !Honoured.Contains(name, StringComparer.OrdinalIgnoreCase) &&
                !Added.Any(a => a.Name.Equals(name, StringComparison.OrdinalIgnoreCase)))
                parameters.Remove(name); // Only switches that are off are left by now.
        return parameters;
    }

    private void RejectWhatCannotBeHonoured()
    {
        var builtIn = BuiltIn.Parameters;
        foreach (var bound in MyInvocation.BoundParameters)
        {
            if (IsCommon(bound.Key) || !builtIn.ContainsKey(bound.Key)) continue;
            if (Honoured.Contains(bound.Key, StringComparer.OrdinalIgnoreCase)) continue;
            if (Added.Any(a => a.Name.Equals(bound.Key, StringComparison.OrdinalIgnoreCase))) continue;
            if (bound.Value is SwitchParameter { IsPresent: false }) continue;
            var when = ImpliedPolicy is null ? "with -MxcPolicy" : "while $PSNativeCommandMxcPolicy is set";
            Fail("MxcUnsupportedParameter",
                $"-{bound.Key} cannot be used {when}: a contained {MyInvocation.MyCommand.Name} cannot honour it, so nothing was run. " +
                $"Remove -{bound.Key}.", bound.Key);
        }
    }

    private protected void Require(string name)
    {
        if (!MyInvocation.BoundParameters.ContainsKey(name))
            Fail("MxcParameterRequired",
                $"{MyInvocation.MyCommand.Name} was not run: with -MxcPolicy it needs -{name}. Add -{name}.", name);
    }

    private protected void Fail(string errorId, string message, object? target = null) => ThrowTerminatingError(
        new ErrorRecord(new InvalidOperationException(message), errorId, ErrorCategory.InvalidArgument, target));
}

[Cmdlet(VerbsLifecycle.Start, "Process", DefaultParameterSetName = "Default", SupportsShouldProcess = true)]
[OutputType(typeof(System.Diagnostics.Process), typeof(MxcProcessHandle))]
public sealed class StartProcessProxyCommand : MxcBuiltInProxyCommand
{
    private protected override string Original => "Microsoft.PowerShell.Management\\Start-Process";

    private protected override string[] Declared => new[] { nameof(Verb) };

    // Start-Process runs a native command too, so $PSNativeCommandMxcPolicy contains it as -MxcPolicy would.
    private protected override object? ImpliedPolicy =>
        MyInvocation.BoundParameters.ContainsKey(nameof(MxcPolicy)) ? null : MxcCommandLookup.NativePolicy();

    private protected override bool Contained => base.Contained || ImpliedPolicy is not null;

    [Parameter(ParameterSetName = "UseShellExecute")]
    [ValidateNotNullOrEmpty]
    public string? Verb { get; set; }

    private protected override string[] Honoured => new[]
    {
        "FilePath", "ArgumentList", "Wait", "PassThru", "NoNewWindow", "RedirectStandardInput", "RedirectStandardOutput",
        "RedirectStandardError", "WorkingDirectory", "Environment",
    };

    private protected override void BeginContained()
    {
        Require("FilePath");
        var parameters = ContainedParameters();
        // Start-Process joins the list with spaces and the program splits it again; Start-MxcProcess does not.
        parameters["JoinArgumentList"] = true;
        Forward(Mxc<StartMxcProcessCommand>("Start-MxcProcess"), parameters);
    }
}

[Cmdlet(VerbsLifecycle.Invoke, "Command", DefaultParameterSetName = "InProcess", RemotingCapability = RemotingCapability.OwnedByCommand)]
public sealed class InvokeCommandProxyCommand : MxcBuiltInProxyCommand
{
    private protected override string Original => "Microsoft.PowerShell.Core\\Invoke-Command";

    private protected override string[] Honoured => new[] { "ScriptBlock", "ArgumentList", "InputObject", "HideComputerName", "AsJob", "JobName" };

    private protected override void BeginContained()
    {
        Require("ScriptBlock");
        var asJob = MyInvocation.BoundParameters.TryGetValue("AsJob", out var value) && LanguagePrimitives.IsTrue(value);
        if (!asJob)
        {
            if (MyInvocation.BoundParameters.ContainsKey("JobName"))
                Fail("MxcUnsupportedParameter",
                    "Invoke-Command was not run: -JobName names a job, and only -AsJob makes one. Add -AsJob, or remove -JobName.", "JobName");
            Forward(Mxc<InvokeMxcCommandCommand>("Invoke-MxcCommand"), ContainedParameters("HideComputerName", "AsJob"));
            return;
        }
        var parameters = ContainedParameters("HideComputerName", "AsJob", "JobName");
        if (MyInvocation.BoundParameters.TryGetValue("JobName", out var name)) parameters["Name"] = name;
        Forward(Mxc<StartMxcJobCommand>("Start-MxcJob"), parameters);
    }
}

[Cmdlet(VerbsLifecycle.Start, "Job", DefaultParameterSetName = "ComputerName")]
[OutputType(typeof(System.Management.Automation.Job))]
public sealed class StartJobProxyCommand : MxcBuiltInProxyCommand
{
    private protected override string Original => "Microsoft.PowerShell.Core\\Start-Job";

    private protected override string[] Honoured => new[] { "ScriptBlock", "Name", "ArgumentList", "InputObject", "WorkingDirectory" };

    private protected override void BeginContained()
    {
        Require("ScriptBlock");
        Forward(Mxc<StartMxcJobCommand>("Start-MxcJob"), ContainedParameters());
    }
}

[Cmdlet(VerbsCommon.New, "PSSession", DefaultParameterSetName = "ComputerName", RemotingCapability = RemotingCapability.OwnedByCommand)]
[OutputType(typeof(PSSession))]
public sealed class NewPSSessionProxyCommand : MxcBuiltInProxyCommand
{
    private protected override string Original => "Microsoft.PowerShell.Core\\New-PSSession";

    private protected override string[] Honoured => new[] { "Name" };

    private protected override void BeginContained() =>
        Forward(Mxc<NewMxcPSSessionCommand>("New-MxcPSSession"), ContainedParameters());
}

[Cmdlet(VerbsCommon.Enter, "PSSession", DefaultParameterSetName = "ComputerName", RemotingCapability = RemotingCapability.OwnedByCommand)]
public sealed class EnterPSSessionProxyCommand : MxcBuiltInProxyCommand
{
    private protected override string Original => "Microsoft.PowerShell.Core\\Enter-PSSession";

    private protected override void BeginContained() =>
        Forward(Mxc<EnterMxcSessionCommand>("Enter-MxcSession"), ContainedParameters());
}

/// <summary>
/// New-PSSession -MxcPolicy: a PSSession on a contained pwsh. Not exported. Remove-PSSession ends the container; the
/// denials of -MxcDenialVariable are filled in then.
/// </summary>
[Cmdlet(VerbsCommon.New, "MxcPSSession")]
public sealed class NewMxcPSSessionCommand : MxcRemotingCmdlet
{
    [Parameter(Mandatory = true)]
    [ValidateNotNull]
    public object MxcPolicy { get; set; } = null!;

    [Parameter]
    public string[]? Name { get; set; }

    protected override void EndProcessing()
    {
        if (Name is { Length: > 1 })
            Fail("MxcUnsupportedParameter",
                $"No session was made: New-PSSession -MxcPolicy makes one session, so it takes one -Name, not {Name.Length} " +
                $"('{string.Join("', '", Name)}'). Call it once for each name.",
                ErrorCategory.InvalidArgument, "Name");
        var plan = Prepare(MxcPolicy);
        var contained = OpenContained("Session", plan, CreateDenialCapture(plan.Policy),
            setup: OperatingSystem.IsWindows() ? EnterMxcSessionCommand.ExitFunction : null);
        var made = false;
        try
        {
            var ui = Host.UI;
            contained.Runspace.StateChanged += (_, e) =>
            {
                if (e.RunspaceStateInfo.State is RunspaceState.Closed or RunspaceState.Broken)
                    ThreadPool.QueueUserWorkItem(_ =>
                    {
                        contained.Dispose();
                        if (contained.CaptureFailure is { } failure) ui.WriteWarningLine(failure.Message);
                    });
            };
            // Listed, as New-PSSession's own are.
            var session = NewSession(contained, listed: true);
            if (Name is { Length: 1 }) session.Name = Name[0];
            WriteObject(session);
            made = true;
        }
        finally
        {
            if (!made) contained.Dispose();
        }
    }

    protected override void StopProcessing() => Cancel();
}
