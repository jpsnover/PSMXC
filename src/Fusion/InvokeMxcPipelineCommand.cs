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
                if (MyInvocation.ExpectingInput) throw Refuse("MxcPipelineInputAmbiguous",
                    $"the block starts with the expression '{PureFilters.Short(leading)}' and also gets pipeline input, so its first command would have two inputs", "Remove one of the two.");
                if (leading.Redirections.Count > 0) throw Refuse("MxcPipelineNotSupported",
                    $"the expression that starts the block has the redirection '{leading.Redirections[0].Extent.Text}'", "Put the redirection after the block, on Invoke-MxcPipeline.");
                feed = Evaluate(leading.Expression);
                elements.RemoveAt(0);
                if (elements.Count == 0) throw Refuse("MxcPipelineNotSupported", $"the block has only the expression '{PureFilters.Short(leading)}' and calls no command",
                    "Pipe it to a command of a contained module.");
            }

            var calls = elements.Select(e => Resolve((CommandAst)e, pipeline.PipelineElements.IndexOf(e) + 1)).ToList();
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

    /// <summary>For what is found before anything has been sent.</summary>
    private static MxcException Refuse(string id, string problem, string next, Exception? inner = null) =>
        new(id, $"Invoke-MxcPipeline did not start the pipeline: {problem}. {next}", inner: inner);

    private PipelineAst SinglePipeline()
    {
        if (ScriptBlock.Ast is ScriptBlockAst { ParamBlock: null, BeginBlock: null, ProcessBlock: null, CleanBlock: null, DynamicParamBlock: null,
                EndBlock: { Traps: null or { Count: 0 }, Statements: [PipelineAst { Background: false } pipeline] } })
        {
            return pipeline;
        }
        throw Refuse("MxcPipelineNotSupported", WhyNotSingle(ScriptBlock.Ast), "Pass one pipeline and nothing else, such as { Get-Widget | Set-Widget }, and do the rest outside the block.");
    }

    private static string WhyNotSingle(Ast block) => block switch
    {
        not ScriptBlockAst => "the script block is the body of a function",
        ScriptBlockAst { ParamBlock: not null } => "the block has a param block",
        ScriptBlockAst { EndBlock: null } or ScriptBlockAst { BeginBlock: not null } or ScriptBlockAst { ProcessBlock: not null } or ScriptBlockAst { CleanBlock: not null } or ScriptBlockAst { DynamicParamBlock: not null } =>
            "the block has a begin, process, clean or dynamicparam block",
        ScriptBlockAst { EndBlock.Traps.Count: > 0 } => "the block has a trap",
        ScriptBlockAst { EndBlock.Statements: { Count: not 1 } statements } => $"the block has {statements.Count} statements",
        ScriptBlockAst { EndBlock.Statements: [var only] } => $"the statement in the block on line {only.Extent.StartLineNumber} is " + only switch
        {
            AssignmentStatementAst => "an assignment",
            PipelineChainAst { Background: false } => "a chain with && or ||",
            PipelineAst or PipelineChainAst => "started in the background with &",
            _ => "not a pipeline",
        },
    };

    /// <param name="Stage">Which command of the block it is, from 1, as an error message names it.</param>
    private sealed record Call(CommandAst Ast, CommandInfo Command, ProxyInfo? Proxy, string Stage);

    private Call Resolve(CommandAst ast, int position)
    {
        var name = ast.GetCommandName();
        var stage = $"stage {position} ({name ?? PureFilters.Short(ast.CommandElements[0])})";
        if (name is null) throw Refuse("MxcPipelineNotSupported", $"{stage} does not name its command in the text", "Write the command's name there.");
        if (ast.InvocationOperator == TokenKind.Dot) throw Refuse("MxcPipelineNotSupported", $"{stage} is called with the dot operator", $"Remove the dot before {name}.");
        if (ast.Redirections.Count > 0) throw Refuse("MxcPipelineNotSupported", $"{stage} has the redirection '{ast.Redirections[0].Extent.Text}'", "Put the redirection after the block, on Invoke-MxcPipeline.");
        if (ast.CommandElements.FirstOrDefault(static e => e is VariableExpressionAst { Splatted: true }) is { } splat)
            throw Refuse("MxcPipelineNotSupported", $"{stage} gets its arguments from {splat.Extent.Text}", "Write each parameter out, with its value.");
        var command = _resolver.Resolve(name);
        for (var hops = 0; command is AliasInfo alias && hops < 8; hops++) command = alias.ResolvedCommand;
        if (ProxyInfo.Find(command) is { } proxy) return new Call(ast, command!, proxy, stage);
        // Only the engine's own commands are sure to exist in the container under the same name.
        if (command is CmdletInfo { ModuleName: "Microsoft.PowerShell.Core" or "Microsoft.PowerShell.Utility" or "Microsoft.PowerShell.Management" }) return new Call(ast, command, null, stage);
        if (command is null) throw Refuse("MxcCommandNotContained", $"{stage} was not found", $"Check the name, or import its module with Import-MxcModule.");
        throw Refuse("MxcCommandNotContained", $"{stage} is a {command.CommandType} that exists only here{(string.IsNullOrEmpty(command.ModuleName) ? "" : $", from the module {command.ModuleName}")}",
            "Import its module with Import-MxcModule, or move the command out of the block.");
    }

    private IMxcSession FindSession(List<Call> calls)
    {
        var bindings = calls.Where(static c => c.Proxy is not null).Select(static c => (Name: c.Stage, c.Proxy!.Binding, c.Proxy.Attribute.Module)).ToList();
        foreach (var name in Module)
        {
            var loaded = InvokeCommand.InvokeScript(SessionState, ScriptBlock.Create("Microsoft.PowerShell.Core\\Get-Module -Name $args[0]"), name);    // in the caller's scope: declare nothing
            var binding = loaded.Select(static m => MxcProxyModules.Find(m.BaseObject as PSModuleInfo)).FirstOrDefault(static b => b is not null)
                ?? throw Refuse("MxcModuleNotContained", $"the module {name}, given with -Module, is {(loaded.Count == 0 ? "not loaded" : "loaded, but does not run in a container")}",
                    $"Import it with Import-MxcModule {name} and the policy it needs.");
            bindings.Add(($"the module {name}", binding, name));
        }
        IMxcSession? session = null;
        foreach (var (name, binding, module) in bindings)
        {
            if (binding is null) throw Refuse("MxcProxyNotBound", $"{name} is not connected to a container", $"Import it with Import-MxcModule {module} and the policy it needs.");
            session ??= binding.Session;
            if (!ReferenceEquals(session, binding.Session)) throw Refuse("MxcPipelineSessions",
                $"{name} runs in session '{binding.Session.Name}' ({binding.Session.Id}), and what comes before it in session '{session.Name}' ({session.Id}), but one pipeline runs in one container",
                $"Use one Invoke-MxcPipeline for each session, or import {module} into the other session with Import-MxcModule -MxcSession.");
        }
        return session ?? throw Refuse("MxcModuleNotContained",
            $"no command in the block ({string.Join(", ", calls.Select(static c => c.Command.Name))}) belongs to a contained module, so there is no container to choose", "Name a contained module with -Module.");
    }

    private MxcStage ToStage(Call call, IMxcSession session)
    {
        var name = call.Command.Name;
        var binding = StaticParameterBinder.BindCommand(call.Ast, resolve: true);
        if (binding.BindingExceptions.Values.FirstOrDefault() is { } failed)
            throw Refuse("MxcPipelineBinding", $"the parameters of {call.Stage} do not fit: {failed.BindingException.Message.TrimEnd('.')}", $"See Get-Command {name} -Syntax.", failed.BindingException);
        var bound = new OrderedDictionary(StringComparer.OrdinalIgnoreCase);
        foreach (var (parameter, argument) in binding.BoundParameters)
        {
            if (StageArguments.HostOnly.Contains(parameter))
                throw Refuse("MxcPipelineNotSupported", $"{call.Stage} has -{parameter}, which acts on variables or pipes that the container does not have", $"Use -{parameter} on Invoke-MxcPipeline instead.");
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
