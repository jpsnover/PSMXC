using System.Collections.Specialized;
using System.Management.Automation;
using System.Management.Automation.Language;
using System.Management.Automation.Runspaces;

namespace Microsoft.PowerShell.Mxc;

/// <summary>
/// Runs a script block's pipeline in the container of a contained module, whatever $PSMxcFusionPreference says. The
/// block itself is never run: its arguments are evaluated here and its commands are sent as structured stages.
/// </summary>
[Cmdlet(VerbsLifecycle.Invoke, "MxcPipeline")]
public sealed class InvokeMxcPipelineCommand : PSCmdlet, IDisposable
{
    private InvocationPump? _pump;
    private CommandResolver _resolver = null!;

    [Parameter(Mandatory = true, Position = 0)]
    public ScriptBlock ScriptBlock { get; set; } = null!;

    /// <summary>Contained modules whose session runs the pipeline. Optional when the block calls one of their commands.</summary>
    [Parameter]
    [ValidateNotNullOrEmpty]
    public string[] Module { get; set; } = Array.Empty<string>();

    /// <summary>Input for the first command of the block.</summary>
    [Parameter(ValueFromPipeline = true)]
    [AllowNull]
    public PSObject? InputObject { get; set; }

    protected override void BeginProcessing()
    {
        try
        {
            _resolver = new CommandResolver(this);
            var pipeline = SinglePipeline();
            var elements = pipeline.PipelineElements.ToList();
            object? feed = null;
            var feeds = elements[0] is CommandExpressionAst;
            if (elements[0] is CommandExpressionAst leading)
            {
                if (MyInvocation.ExpectingInput) throw Refuse("MxcPipelineInputAmbiguous", "The block starts with an expression, so it cannot also take pipeline input.");
                if (leading.Redirections.Count > 0) throw Refuse("MxcPipelineNotSupported", "A redirection cannot be used inside the block.");
                feed = Evaluate(leading.Expression);
                elements.RemoveAt(0);
                if (elements.Count == 0) throw Refuse("MxcPipelineNotSupported", "The block calls no command.");
            }

            var calls = elements.Select(e => Resolve((CommandAst)e)).ToList();
            var session = FindSession(calls);
            var stages = calls.Select(c => ToStage(c, session)).ToArray();
            var owners = stages.Select(_ => StageOwner.Of(this, this, named: false)).ToArray();
            var modules = calls.Where(static c => c.Proxy is not null).Select(static c => c.Proxy!.Attribute.Module).Concat(Module).Distinct(StringComparer.OrdinalIgnoreCase);
            var expectsInput = feeds || MyInvocation.ExpectingInput || MyInvocation.BoundParameters.ContainsKey(nameof(InputObject));
            _pump = new InvocationPump(session, stages, owners, string.Join(", ", modules), expectsInput, nested: false)
            {
                MarkInput = InputOrder.Matters(this, new Lazy<CommandAst?>(() => StatementLocator.Find(this, frame: 0))),
            };
            _pump.Start(this);
            if (!feeds) return;
            foreach (var item in LanguagePrimitives.GetEnumerable(feed) ?? new[] { feed })
            {
                _pump.WriteInput(item);
                Drain(wait: false);
            }
        }
        catch (Exception e) when (e is MxcException) { ThrowTerminatingError(InvocationPump.ToErrorRecord(e)); }
    }

    protected override void ProcessRecord()
    {
        if (!MyInvocation.ExpectingInput && !MyInvocation.BoundParameters.ContainsKey(nameof(InputObject))) return;
        _pump!.WriteInput(InputObject);
        Drain(wait: false);
    }

    protected override void EndProcessing()
    {
        _pump!.CompleteInput();
        Drain(wait: true);
        ReportFailure();
    }

    /// <summary>Makes $? false. A cmdlet has no scope of its own, so the caller's preference is changed for a moment.</summary>
    private void ReportFailure()
    {
        _pump!.WriteHeld(this);
        if (Stopping || !ErrorBinding.Of(this).CanReport || _pump!.UnreportedFailure is not { } failure) return;
        const string preference = "local:ErrorActionPreference";
        var variables = SessionState.PSVariable;
        var own = variables.Get(preference);
        var before = own?.Value;
        variables.Set(preference, ActionPreference.Ignore);
        try { WriteError(failure); }
        finally
        {
            if (own is null) variables.Remove(preference);
            else variables.Set(preference, before);
        }
    }

    public void Dispose() => _pump?.Dispose();

    private void Drain(bool wait)
    {
        foreach (var o in _pump!.Drain(this, wait))
        {
            try { WriteObject(o); }
            catch (PipelineStoppedException) { ReportFailure(); throw; }    // a later command has enough; there is no end to wait for
        }
    }

    private static MxcException Refuse(string id, string message) => new(id, message);

    private PipelineAst SinglePipeline()
    {
        if (ScriptBlock.Ast is ScriptBlockAst { ParamBlock: null, BeginBlock: null, ProcessBlock: null, DynamicParamBlock: null,
                EndBlock: { Traps: null or { Count: 0 }, Statements: [PipelineAst { Background: false } pipeline] } })
        {
            return pipeline;
        }
        throw Refuse("MxcPipelineNotSupported", "The script block must be exactly one pipeline, without param, assignments or other statements.");
    }

    private sealed record Call(CommandAst Ast, CommandInfo Command, ProxyInfo? Proxy);

    private Call Resolve(CommandAst ast)
    {
        var name = ast.GetCommandName();
        if (name is null || ast.InvocationOperator == TokenKind.Dot) throw Refuse("MxcPipelineNotSupported", $"'{ast.CommandElements[0].Extent.Text}' is not a command name.");
        if (ast.Redirections.Count > 0) throw Refuse("MxcPipelineNotSupported", $"{name}: redirect Invoke-MxcPipeline itself, not a command inside the block.");
        if (ast.CommandElements.Any(static e => e is VariableExpressionAst { Splatted: true })) throw Refuse("MxcPipelineNotSupported", $"{name}: arguments cannot be splatted inside the block.");
        var command = _resolver.Resolve(name);
        for (var hops = 0; command is AliasInfo alias && hops < 8; hops++) command = alias.ResolvedCommand;
        if (ProxyInfo.Find(command) is { } proxy) return new Call(ast, command!, proxy);
        // Only the engine's own commands are sure to exist in the container under the same name.
        if (command is CmdletInfo { ModuleName: "Microsoft.PowerShell.Core" or "Microsoft.PowerShell.Utility" or "Microsoft.PowerShell.Management" }) return new Call(ast, command, null);
        throw Refuse("MxcCommandNotContained", $"{name} is neither a command of a contained module nor a built-in command, so it cannot run in the container.");
    }

    private IMxcSession FindSession(List<Call> calls)
    {
        var bindings = calls.Where(static c => c.Proxy is not null).Select(c => (Name: c.Command.Name, c.Proxy!.Binding)).ToList();
        foreach (var name in Module)
        {
            var loaded = InvokeCommand.InvokeScript(SessionState, ScriptBlock.Create("Microsoft.PowerShell.Core\\Get-Module -Name $args[0]"), name);    // in the caller's scope: declare nothing
            var binding = loaded.Select(static m => MxcProxyModules.Find(m.BaseObject as PSModuleInfo)).FirstOrDefault(static b => b is not null)
                ?? throw Refuse("MxcModuleNotContained", $"No contained module named {name} is loaded. Import it with Import-MxcModule.");
            bindings.Add((name, binding));
        }
        IMxcSession? session = null;
        foreach (var (name, binding) in bindings)
        {
            if (binding is null) throw Refuse("MxcProxyNotBound", $"{name} is not connected to a container. Import its module with Import-MxcModule.");
            session ??= binding.Session;
            if (!ReferenceEquals(session, binding.Session)) throw Refuse("MxcPipelineSessions", $"{name} belongs to session {binding.Session.Name}, and the rest of the pipeline to {session.Name}. One pipeline runs in one container.");
        }
        return session ?? throw Refuse("MxcModuleNotContained", "The block calls no contained command. Name a contained module with -Module.");
    }

    private MxcStage ToStage(Call call, IMxcSession session)
    {
        var name = call.Command.Name;
        var binding = StaticParameterBinder.BindCommand(call.Ast, resolve: true);
        if (binding.BindingExceptions.Values.FirstOrDefault() is { } failed)
            throw new MxcException("MxcPipelineBinding", $"{name}: {failed.BindingException.Message}", inner: failed.BindingException);
        var bound = new OrderedDictionary(StringComparer.OrdinalIgnoreCase);
        foreach (var (parameter, argument) in binding.BoundParameters)
        {
            if (StageArguments.HostOnly.Contains(parameter))
                throw Refuse("MxcPipelineNotSupported", $"{name}: -{parameter} would act in the container. Use it on Invoke-MxcPipeline instead.");
            bound[parameter] = argument.Value is ExpressionAst value ? Evaluate(value) : argument.ConstantValue;
        }
        var parameters = StageArguments.Build(call.Command, bound, SessionState, session.Options.EndpointLanguageMode, call.Proxy?.Attribute.IsSimple ?? false);
        return new MxcStage(call.Proxy?.Attribute.Command ?? name, parameters, call.Proxy?.Attribute.Module ?? call.Command.ModuleName);
    }

    /// <summary>Evaluates an argument once, in the caller's scope, as it would be in an ordinary call.</summary>
    private object? Evaluate(ExpressionAst expression)
    {
        string text;
        switch (expression)
        {
            case ConstantExpressionAst constant: return constant.Value;    // covers a bare word, which is not an expression
            case ArrayLiteralAst list: return list.Elements.Select(Evaluate).ToArray();
            case ExpandableStringExpressionAst { StringConstantType: StringConstantType.BareWord } word:
                text = "\"" + word.Extent.Text.Replace("\"", "`\"") + "\"";
                break;
            default:
                text = ScriptBlockCapture.WithoutUsing(expression);
                break;
        }
        var result = InvokeCommand.InvokeScript(SessionState, ScriptBlock.Create($", ({text})"));
        return result.Count == 1 ? result[0] is { BaseObject: not PSCustomObject } p ? p.BaseObject : result[0] : null;
    }
}
