using System.Collections;
using System.Management.Automation;
using System.Management.Automation.Language;
using System.Management.Automation.Runspaces;

namespace Microsoft.PowerShell.Mxc;

/// <summary>
/// Runs one call of a generated proxy function. The function's process and end blocks must leave the result of
/// <see cref="Process"/> and <see cref="End"/> on the pipeline: the engine enumerates it, which is what runs the call.
/// </summary>
public sealed class MxcProxyInvoker : IDisposable
{
    private static readonly string[] s_preferences =
    {
        "ErrorActionPreference", "WarningPreference", "VerbosePreference", "DebugPreference", "InformationPreference", "ProgressPreference",
    };

    private readonly PSCmdlet _cmdlet;
    private readonly HashSet<string> _boundBefore;
    private readonly InvocationPump _own;
    private readonly LiveRun? _run;
    private readonly bool _isFirst;
    private readonly bool _markInput;

    private MxcProxyInvoker(PSCmdlet cmdlet, IDictionary bound)
    {
        _cmdlet = cmdlet;
        var command = cmdlet.MyInvocation.MyCommand;
        var proxy = ProxyInfo.Find(command)
            ?? throw new MxcException("MxcNotAProxy", $"Running {command.Name} in a container failed: it is not a proxy function that Import-MxcModule generated. Import the module that has the command with Import-MxcModule, and call the function it creates.");
        var binding = proxy.Binding ?? throw new MxcException("MxcProxyNotBound",
            $"Running {command.Name} failed: its proxy module is not connected to a container, for example because it was imported from the proxy cache. " +
            $"Run Import-MxcModule {proxy.Attribute.Module} with the policy it needs, instead of Import-Module.");

        FollowCallerPreferences(cmdlet);

        // The dictionary is live: pipeline binding adds to it later, and those values travel as input instead.
        _boundBefore = new HashSet<string>(bound.Keys.Cast<string>(), StringComparer.OrdinalIgnoreCase);
        var parameters = StageArguments.Build(command, bound, cmdlet.SessionState, binding.Session.Options.EndpointLanguageMode, proxy.Attribute.IsSimple);
        var stage = new MxcStage(proxy.Attribute.Command, parameters, proxy.Attribute.Module);
        var call = new Lazy<CommandAst?>(() => StatementLocator.Find(cmdlet));
        _markInput = InputOrder.Matters(cmdlet, call);
        _own = new InvocationPump(binding.Session, new[] { StageArguments.ForLastStage(stage) }, new[] { StageOwner.Of(cmdlet, cmdlet) },
            proxy.Attribute.Module, cmdlet.MyInvocation.ExpectingInput) { MarkInput = _markInput };
        _run = LiveRun.Join(cmdlet, proxy, stage, _boundBefore, call, out _isFirst);
    }

    /// <summary>
    /// The container follows the caller's preference variables, but a module function sees only the global ones. Without
    /// this, a script that sets $VerbosePreference would have its records made in the container and dropped here.
    /// </summary>
    private static void FollowCallerPreferences(PSCmdlet cmdlet)
    {
        var variables = cmdlet.SessionState.PSVariable;
        foreach (var name in s_preferences)
        {
            var value = variables.GetValue(name);
            if (value is null || Equals(value, variables.GetValue("global:" + name))) continue;
            cmdlet.InvokeCommand.InvokeScript("param($n, $v) Microsoft.PowerShell.Utility\\Set-Variable -Name $n -Value $v -Scope 1 -WhatIf:$false -Confirm:$false",
                true, PipelineResultTypes.None, null, name, value);
        }
    }

    public static MxcProxyInvoker Begin(PSCmdlet cmdlet, IDictionary boundParameters)
    {
        ArgumentNullException.ThrowIfNull(cmdlet);
        ArgumentNullException.ThrowIfNull(boundParameters);
        try { return new MxcProxyInvoker(cmdlet, boundParameters); }
        catch (MxcException e) { cmdlet.ThrowTerminatingError(InvocationPump.ToErrorRecord(e)); throw; }
    }

    /// <summary>Fused only when every proxy of the run has confirmed, which is known once the first process block runs.</summary>
    private bool Fused => _run is { Complete: true };

    public IEnumerable<object?> Process(object? input)
    {
        if (Fused && !_isFirst)
        {
            // Only the signal means anything here. A host filter inside the run can also emit a result for its empty input.
            if ((input is PSObject p ? p.BaseObject : input) is not FusionSignal signal) yield break;
            if (!_run!.IsLast(_cmdlet)) yield return signal;
            else foreach (var o in _run.Pump.Drain(_cmdlet, wait: false)) yield return o;
            yield break;
        }

        var pump = Start();
        if (!_cmdlet.MyInvocation.ExpectingInput) yield break;    // End runs it
        pump.WriteInput(StageArguments.ResolveInput(input, _cmdlet, _boundBefore));
        if (Fused) yield return FusionSignal.Instance;
        else foreach (var o in pump.Drain(_cmdlet, wait: false)) yield return o;
    }

    public IEnumerable<object?> End()
    {
        if (!Fused || _isFirst) Start().CompleteInput();    // process does not run when the pipeline brought nothing
        if (Fused && !_run!.IsLast(_cmdlet)) yield break;
        foreach (var o in (Fused ? _run!.Pump : _own).Drain(_cmdlet, wait: true)) yield return o;
    }

    private InvocationPump Start()
    {
        try
        {
            if (Fused) { _run!.Start(_cmdlet, _markInput); return _run.Pump; }
            _own.Start(_cmdlet);
        }
        catch (Exception e) when (e is not PipelineStoppedException) { _cmdlet.ThrowTerminatingError(InvocationPump.ToErrorRecord(e)); }
        return _own;
    }

    public void Dispose()
    {
        try
        {
            if (!Fused) _own.WriteHeld(_cmdlet);
            else if (_run!.IsLast(_cmdlet)) _run.WriteHeld(_cmdlet);
            if (Fused) _run!.ReportFailure(_cmdlet);
            else if (!_cmdlet.Stopping && ErrorBinding.Of(_cmdlet).CanReport && _own.UnreportedFailure is { } failure) InvocationPump.Fail(_cmdlet, failure);
        }
        finally
        {
            _run?.Dispose();
            _own.Dispose();
        }
    }
}

/// <summary>What the host knows about a proxy function.</summary>
internal sealed record ProxyInfo(FunctionInfo Command, MxcProxyAttribute Attribute, MxcProxyBinding? Binding)
{
    internal static ProxyInfo? Find(CommandInfo? command)
    {
        if (command is not FunctionInfo function) return null;
        var attribute = function.ScriptBlock.Attributes.OfType<MxcProxyAttribute>().FirstOrDefault();
        return attribute is null ? null : new ProxyInfo(function, attribute, MxcProxyModules.Find(function.Module));
    }
}
