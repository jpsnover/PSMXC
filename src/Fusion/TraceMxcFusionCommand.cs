using System.Collections.Specialized;
using System.Management.Automation;
using System.Management.Automation.Language;

namespace Microsoft.PowerShell.Mxc;

/// <summary>What fusion decided about one element of a pipeline, and what the container would receive.</summary>
public sealed class MxcFusionStage
{
    public int Stage { get; init; }
    public string Command { get; init; } = "";
    /// <summary>Name of the session, or "-" for a command that runs in the host.</summary>
    public string Session { get; init; } = "-";
    public string Decision { get; init; } = "";
    /// <summary>Number of the fused run, or null.</summary>
    public int? Run { get; init; }
    /// <summary>Arguments that would be sent, as written in the script. They are not evaluated.</summary>
    public OrderedDictionary Sent { get; init; } = new();
    /// <summary>Caller's variables that would be sent, with their values.</summary>
    public OrderedDictionary Captured { get; init; } = new();
}

/// <summary>Shows how the pipelines in a script block would be fused. Runs none of it.</summary>
[Cmdlet(VerbsDiagnostic.Trace, "MxcFusion")]
[OutputType(typeof(MxcFusionStage))]
public sealed class TraceMxcFusionCommand : PSCmdlet
{
    [Parameter(Mandatory = true, Position = 0)]
    public ScriptBlock ScriptBlock { get; set; } = null!;

    protected override void ProcessRecord()
    {
        try
        {
            var resolver = new CommandResolver(this);
            var run = 1;
            foreach (var pipeline in Pipelines(ScriptBlock.Ast))
            {
                var plan = new FusionPlan(pipeline, resolver, run);
                foreach (var stage in plan.Stages) WriteObject(Describe(stage));
                run = plan.LastRun + 1;
            }
        }
        catch (MxcException e) { ThrowTerminatingError(InvocationPump.ToErrorRecord(e)); }
    }

    /// <summary>The block's own pipelines, without those nested inside an argument.</summary>
    private static IEnumerable<PipelineAst> Pipelines(Ast block)
    {
        foreach (PipelineAst p in block.FindAll(static a => a is PipelineAst, searchNestedScriptBlocks: false))
        {
            var nested = false;
            for (var a = p.Parent; a is not null && a != block; a = a.Parent) nested |= a is PipelineAst;
            if (!nested) yield return p;
        }
    }

    private MxcFusionStage Describe(PlannedStage stage)
    {
        var sent = new OrderedDictionary(StringComparer.OrdinalIgnoreCase);
        var captured = new OrderedDictionary(StringComparer.OrdinalIgnoreCase);
        if (stage.Ast is CommandAst ast && (stage.Proxy is not null || stage.Run is not null))
        {
            var binding = StaticParameterBinder.BindCommand(ast, resolve: true);
            foreach (var (name, value) in binding.BoundParameters)
            {
                if (StageArguments.HostOnly.Contains(name)) continue;
                sent[name] = value.Value?.Extent.Text ?? value.ConstantValue;
                if (value.Value is null) continue;
                foreach (var block in value.Value.FindAll(static a => a is ScriptBlockExpressionAst, false))
                {
                    foreach (var read in ScriptBlockCapture.Reads(((ScriptBlockExpressionAst)block).ScriptBlock))
                    {
                        if (SessionState.PSVariable.Get(read) is { } variable) captured[read] = variable.Value;
                    }
                }
                if (value.Value is VariableExpressionAst v && SessionState.PSVariable.Get(v.VariablePath.UserPath) is { } direct)
                    captured[v.VariablePath.UserPath] = direct.Value;
            }
        }
        return new MxcFusionStage
        {
            Stage = stage.Index + 1,
            Command = stage.Name,
            Session = stage.Proxy?.Binding?.Session.Name ?? stage.Run?.Session.Name ?? "-",
            Decision = stage.Run is { } run ? $"Fused (run {run.Number})" : $"Not fused: {stage.Reason}",
            Run = stage.Run?.Number,
            Sent = sent,
            Captured = captured,
        };
    }
}
