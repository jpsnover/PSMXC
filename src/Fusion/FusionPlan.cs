using System.Collections;
using System.Management.Automation;
using System.Management.Automation.Language;

namespace Microsoft.PowerShell.Mxc;

/// <summary>One element of a pipeline and what was decided about it.</summary>
internal sealed class PlannedStage
{
    internal required int Index { get; init; }
    internal required CommandBaseAst Ast { get; init; }
    internal ProxyInfo? Proxy { get; set; }
    /// <summary>The filter to send in place of the one in the host. Set only when it is part of a run.</summary>
    internal MxcStage? Filter { get; set; }
    internal CmdletInfo? FilterCommand { get; set; }
    /// <summary>Why this proxy can be in no run.</summary>
    internal string? Barred { get; set; }
    /// <summary>Why nothing can follow this proxy in its run: the host must see its output or its streams.</summary>
    internal string? EndsRun { get; set; }
    /// <summary>Why this proxy cannot follow another in a run.</summary>
    internal string? StartsRun { get; set; }
    internal ErrorBinding Errors { get; set; }
    internal string Reason { get; set; } = "";
    internal PlannedRun? Run { get; set; }

    internal string Name => (Ast as CommandAst)?.GetCommandName() ?? Ast.Extent.Text;
}

internal sealed class PlannedRun
{
    internal required int Number { get; init; }
    internal required IMxcSession Session { get; init; }
    internal required List<PlannedStage> Stages { get; init; }
    /// <summary>Objects reach the first stage from the host.</summary>
    internal bool HasUpstream => Stages[0].Index > 0;
}

/// <summary>
/// Decides from a pipeline's syntax which neighbours run as one contained pipeline. Trace-MxcFusion shows this plan and
/// the proxies follow it. Anything it cannot establish keeps the commands apart.
/// </summary>
internal sealed class FusionPlan
{
    private readonly CommandResolver _resolver;
    private readonly PipelineAst _pipeline;
    private int _runs;

    internal IReadOnlyList<PlannedStage> Stages { get; }

    internal FusionPlan(PipelineAst pipeline, CommandResolver resolver, int firstRun = 1)
    {
        (_pipeline, _resolver, _runs) = (pipeline, resolver, firstRun - 1);
        Stages = pipeline.PipelineElements.Select(Classify).ToArray();
        FindRuns();
    }

    internal int LastRun => _runs;

    /// <summary>$PSMxcFusionPreference, else the policy's own setting, else Proxies.</summary>
    internal static MxcFusionPreference Preference(SessionState caller, IMxcSession? session)
    {
        var value = caller.PSVariable.GetValue("PSMxcFusionPreference");
        if (value is null) return session?.Policy.Sidecar.FusionPreference ?? MxcFusionPreference.Proxies;
        return LanguagePrimitives.TryConvertTo(value, out MxcFusionPreference preference) ? preference
            : throw new MxcException("MxcInvalidFusionPreference",
                $"Choosing how to run the pipeline failed: $PSMxcFusionPreference is '{value}', which is not a fusion preference. " +
                "Set it to Proxies, ProxiesAndPureFilters or None, or remove it with Remove-Variable PSMxcFusionPreference to use the policy's setting.");
    }

    /// <summary>True for -OutVariable and the like, by any alias or unambiguous prefix.</summary>
    internal static bool IsHostOnly(CommandInfo command, CommandParameterAst parameter)
    {
        try { return StageArguments.HostOnly.Contains(command.ResolveParameter(parameter.ParameterName).Name); }
        catch (ParameterBindingException) { return false; }    // a dynamic parameter; the proxy checks again when it runs
    }

    private PlannedStage Classify(CommandBaseAst element, int index)
    {
        var stage = new PlannedStage { Index = index, Ast = element };
        if (element is not CommandAst ast) { stage.Reason = "an expression runs in the host"; return stage; }
        if (ast.InvocationOperator != TokenKind.Unknown) { stage.Reason = $"called through '{ast.InvocationOperator.Text()}'"; return stage; }
        if (ast.CommandElements[0] is not StringConstantExpressionAst { StringConstantType: StringConstantType.BareWord } word)
        {
            stage.Reason = "its name is not a plain word";
            return stage;
        }
        var command = _resolver.Resolve(word.Value);
        if (command is AliasInfo) { stage.Reason = "called through an alias"; return stage; }
        if (ProxyInfo.Find(command) is not { } proxy)
        {
            stage.FilterCommand = PureFilters.IsFilter(command) ? (CmdletInfo)command! : null;
            stage.Reason = "runs in the host";
            return stage;
        }
        stage.Proxy = proxy;
        ClassifyProxy(stage, ast, proxy);
        return stage;
    }

    private void ClassifyProxy(PlannedStage stage, CommandAst ast, ProxyInfo proxy)
    {
        if (proxy.Binding is not { } binding) { stage.Barred = "not connected to a container; import its module with Import-MxcModule"; return; }
        if (proxy.Attribute.NoFusion) { stage.Barred = "marked NoFusion"; return; }
        if (Preference(_resolver.Caller, binding.Session) == MxcFusionPreference.None) { stage.Barred = "$PSMxcFusionPreference is 'None'"; return; }
        if (ast.CommandElements.Any(static e => e is VariableExpressionAst { Splatted: true })) { stage.Barred = "its arguments are splatted"; return; }
        if (binding.Session.Options.EndpointLanguageMode == PSLanguageMode.NoLanguage && ast.CommandElements.Any(SendsScriptBlock))
        {
            stage.Barred = "a script-block argument needs an EndpointLanguageMode above NoLanguage";
            return;
        }
        foreach (var p in ast.CommandElements.OfType<CommandParameterAst>())
        {
            if (IsErrorAction(proxy.Command, p)) stage.Errors = ErrorBinding.Of(true, ConstantArgument(ast, p));
            if (IsHostOnly(proxy.Command, p)) stage.EndsRun = $"{p.Extent.Text} needs its output in the host";
        }
        foreach (var r in ast.Redirections)
        {
            stage.EndsRun = "it is redirected";
            // The last stage's streams also carry what earlier stages write, and those are not redirected.
            if (r.FromStream != RedirectionStream.Output) stage.StartsRun = "its error or message streams are redirected";
        }
    }

    private static bool IsErrorAction(CommandInfo command, CommandParameterAst parameter)
    {
        if (!parameter.ParameterName.StartsWith("e", StringComparison.OrdinalIgnoreCase)) return false;
        try { return command.ResolveParameter(parameter.ParameterName).Name == "ErrorAction"; }
        catch (ParameterBindingException) { return false; }
    }

    private static object? ConstantArgument(CommandAst command, CommandParameterAst parameter)
    {
        Ast? value = parameter.Argument ?? command.CommandElements.ElementAtOrDefault(command.CommandElements.IndexOf(parameter) + 1);
        return (value as ConstantExpressionAst)?.Value;
    }

    private bool SendsScriptBlock(Ast argument) => argument switch
    {
        ScriptBlockExpressionAst => true,
        CommandParameterAst { Argument: { } a } => SendsScriptBlock(a),
        ArrayLiteralAst a => a.Elements.Any(SendsScriptBlock),
        ParenExpressionAst { Pipeline: PipelineAst { PipelineElements: [CommandExpressionAst e] } } => SendsScriptBlock(e.Expression),
        HashtableAst h => h.KeyValuePairs.Any(p => p.Item2 is PipelineAst { PipelineElements: [CommandExpressionAst e] } && SendsScriptBlock(e.Expression)),
        VariableExpressionAst v => ScriptBlockCapture.Contains(_resolver.Caller.PSVariable.GetValue(v.VariablePath.UserPath)),
        _ => false,
    };

    private void FindRuns()
    {
        for (var i = 0; i < Stages.Count; i++)
        {
            var head = Stages[i];
            if (head.Proxy is null) continue;
            if (head.Barred is not null) { head.Reason = head.Barred; continue; }
            var run = new PlannedRun { Number = _runs + 1, Session = head.Proxy.Binding!.Session, Stages = new List<PlannedStage> { head } };
            string? stopped = null;
            for (var last = head; stopped is null && last.Index + 1 < Stages.Count;)
            {
                if (last.EndsRun is not null) { stopped = last.EndsRun; break; }
                var filters = TakeFilters(run, last.Index + 1);
                var next = last.Index + filters.Count + 1 < Stages.Count ? Stages[last.Index + filters.Count + 1] : null;
                stopped = next is null ? "" : WhyApart(run, next, filters);
                if (stopped is not null) break;
                run.Stages.AddRange(filters);
                run.Stages.Add(next!);
                last = next!;
            }
            while (run.Stages.Count > 1 && !ErrorBinding.CanFuse(run.Stages.Select(static s => s.Errors).ToArray(), run.Stages.Select(static s => s.Proxy is null).ToArray()))
            {
                do run.Stages.RemoveAt(run.Stages.Count - 1); while (run.Stages[^1].Proxy is null);
                if (run.Stages.Count == 1) head.Reason = "run of 1: with -ErrorAction on every command, $? could not show an earlier one's error";
            }
            if (run.Stages.Count == 1)
            {
                head.Reason = string.IsNullOrEmpty(head.Reason) ? "run of 1" : head.Reason;
                if (stopped is { Length: > 0 } && stopped == head.EndsRun) head.Reason = $"run of 1: {stopped}";
                continue;
            }
            _runs++;
            foreach (var s in run.Stages) { s.Run = run; s.Reason = ""; }
            i = run.Stages[^1].Index;
        }
        foreach (var s in Stages.Where(static s => s.Run is null)) s.Filter = null;
    }

    /// <summary>The filters after a stage that could move, with the reason noted on the first that cannot.</summary>
    private List<PlannedStage> TakeFilters(PlannedRun run, int from)
    {
        var filters = new List<PlannedStage>();
        for (var i = from; i < Stages.Count && Stages[i].FilterCommand is { } command; i++)
        {
            var stage = Stages[i];
            var preference = Preference(_resolver.Caller, run.Session);
            if (preference != MxcFusionPreference.ProxiesAndPureFilters) { stage.Reason = $"$PSMxcFusionPreference is '{preference}'"; break; }
            stage.Reason = "not between two contained commands of one session";
            // The host's copy of the filter gets no objects, so nothing could tell the last stage that results are ready.
            if (run.HasUpstream) { stage.Reason = "input still arriving from the host cannot stream past a filter"; break; }
            stage.Filter = new PureFilters(_resolver, run.Session, _pipeline).TryBuild((CommandAst)stage.Ast, command, out var reason);
            if (stage.Filter is null) { stage.Reason = reason; break; }
            filters.Add(stage);
        }
        return filters;
    }

    /// <summary>Null when the next element joins the run, else why it does not.</summary>
    private static string? WhyApart(PlannedRun run, PlannedStage next, List<PlannedStage> filters)
    {
        if (next.Proxy is null || next.Barred is not null || !ReferenceEquals(next.Proxy.Binding?.Session, run.Session)) return "";
        if (next.StartsRun is not null) return next.Reason = next.StartsRun;
        // An empty Measure-Object still reports a count of zero in the host, and that must bind to be ignored.
        var receives = run.HasUpstream || filters.Any(static f => f.FilterCommand!.Name == "Measure-Object");
        if (receives && !AcceptsAnyObject(next.Proxy.Command)) return next.Reason = "its typed pipeline parameter would reject the signal that results are ready";
        return null;
    }

    /// <summary>
    /// True when any object at all binds to the command from the pipeline without an error. Only then can a
    /// <see cref="FusionSignal"/> be sent to it.
    /// </summary>
    internal static bool AcceptsAnyObject(CommandInfo command)
    {
        ParameterMetadata? taker = null;
        foreach (var p in command.Parameters.Values)
        {
            var byValue = p.ParameterSets.Values.Any(static s => s.ValueFromPipeline);
            if (byValue)
            {
                if (taker is not null) return false;
                taker = p;
            }
            else if (p.ParameterSets.Values.Any(static s => s.ValueFromPipelineByPropertyName && s.IsMandatory)) return false;
        }
        if (taker is null || taker.Attributes.Any(Restricts)) return false;
        var type = taker.ParameterType;
        return (type == typeof(object) || type == typeof(PSObject) || type == typeof(object[]) || type == typeof(PSObject[]))
            && (taker.ParameterSets.ContainsKey(ParameterAttribute.AllParameterSets) || command.ParameterSets.Count == 1);
    }

    /// <summary>The engine puts its own converter on every parameter with a type; for these types it changes nothing.</summary>
    private static bool Restricts(Attribute a) => a is ValidateArgumentsAttribute
        || (a is ArgumentTransformationAttribute && !(a.GetType().Name == "ArgumentTypeConverterAttribute" && a.GetType().Assembly == typeof(PSObject).Assembly));
}
