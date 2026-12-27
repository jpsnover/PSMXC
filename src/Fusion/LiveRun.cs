using System.Management.Automation;
using System.Management.Automation.Language;

namespace Microsoft.PowerShell.Mxc;

/// <summary>
/// Sent down the pipe between proxies of one run so the last one can write results while input is still arriving. It
/// carries nothing, and is only written when the next command is known to be such a proxy.
/// </summary>
internal sealed class FusionSignal
{
    internal static readonly FusionSignal Instance = new();
}

/// <summary>
/// A planned run in a pipeline that is starting. The engine calls every begin block in order before any process block,
/// so each proxy confirms its place there. A run that is not confirmed by all of them never starts: nothing has been
/// sent yet, and every proxy runs its own call.
/// </summary>
internal sealed class LiveRun : IDisposable
{
    /// <summary>The run whose next member should call Begin on this thread.</summary>
    [ThreadStatic] private static LiveRun? t_waiting;

    private readonly PlannedRun _plan;
    private readonly PSCmdlet[] _proxies;
    private readonly MxcStage[] _stages;
    private int _confirmed;    // stages confirmed so far, with the filters between them
    private InvocationPump? _pump;
    private PSCmdlet? _reporter;    // the proxy that makes $? false for an earlier stage's error

    private LiveRun(PlannedRun plan)
    {
        _plan = plan;
        _proxies = new PSCmdlet[plan.Stages.Count];
        _stages = new MxcStage[plan.Stages.Count];
    }

    internal bool Complete => _confirmed == _plan.Stages.Count;
    internal bool HasUpstream => _plan.HasUpstream;
    internal InvocationPump Pump => _pump!;

    /// <summary>The run this call belongs to, or null when it stands alone.</summary>
    /// <param name="call">The command in the text that called the proxy; null when it was not found.</param>
    internal static LiveRun? Join(PSCmdlet proxy, ProxyInfo info, MxcStage stage, ICollection<string> bound, Lazy<CommandAst?> call, out bool first)
    {
        first = false;
        var waiting = t_waiting;
        t_waiting = null;
        if (proxy.MyInvocation.PipelineLength < 2 || info.Attribute.NoFusion) return null;
        if (FusionPlan.Preference(proxy.SessionState, info.Binding!.Session) == MxcFusionPreference.None) return null;
        if (call.Value is not { } ast) return null;
        if (!string.Equals(ast.GetCommandName(), proxy.MyInvocation.MyCommand.Name, StringComparison.OrdinalIgnoreCase)) return null;    // an alias, for example

        if (waiting is not null && waiting.Confirm(ast, proxy, info, stage, bound)) return waiting;

        var plan = new FusionPlan((PipelineAst)ast.Parent, new CommandResolver(proxy));
        if (plan.Stages.FirstOrDefault(s => s.Ast == ast)?.Run is not { } run || run.Stages[0].Ast != ast) return null;
        var live = new LiveRun(run);
        first = live.Confirm(ast, proxy, info, stage, bound);
        return first ? live : null;
    }

    private bool Confirm(CommandAst ast, PSCmdlet proxy, ProxyInfo info, MxcStage stage, ICollection<string> bound)
    {
        var at = _confirmed;
        while (at < _plan.Stages.Count && _plan.Stages[at].Filter is not null) at++;
        if (at == _plan.Stages.Count) return false;
        var planned = _plan.Stages[at];
        var last = at == _plan.Stages.Count - 1;
        if (planned.Ast != ast || planned.Proxy!.Command.ScriptBlock != info.Command.ScriptBlock) return false;
        if (!ReferenceEquals(info.Binding!.Session, _plan.Session)) return false;
        if (at > 0 && proxy.MyInvocation.PipelinePosition - _proxies[0].MyInvocation.PipelinePosition != at) return false;
        // $PSDefaultParameterValues can bind what the text does not show.
        if (!last && bound.Any(StageArguments.HostOnly.Contains)) return false;
        if (at > 0 && HasUpstream && !TakesSignal(info.Command, bound)) return false;
        _proxies[at] = proxy;
        if (last && !ChooseReporter()) return false;

        for (var i = _confirmed; i < at; i++) _stages[i] = _plan.Stages[i].Filter!;
        _stages[at] = stage;
        _confirmed = at + 1;
        if (!Complete) t_waiting = this;
        return true;
    }

    private static bool TakesSignal(CommandInfo command, ICollection<string> bound) => FusionPlan.AcceptsAnyObject(command)
        && !command.Parameters.Values.Any(p => bound.Contains(p.Name) && p.ParameterSets.Values.Any(static s => s.ValueFromPipeline));

    private bool ChooseReporter()
    {
        var actions = _proxies.Select(static p => p is null ? ErrorBinding.None
            : ErrorBinding.Of(p)).ToArray();
        _reporter = _proxies.Where((p, i) => p is not null && actions[i].CanReport).FirstOrDefault();
        return ErrorBinding.CanFuse(actions, _proxies.Select(static p => p is null).ToArray());
    }

    /// <summary>
    /// Makes $? false when a command of the run failed, as it is after an unfused pipeline; A | B && C depends on it. Done
    /// from the proxy's clean block, which also runs when a later command stops the pipeline early.
    /// </summary>
    internal void ReportFailure(PSCmdlet proxy)
    {
        if (ReferenceEquals(proxy, _reporter) && !proxy.Stopping && _pump?.UnreportedFailure is { } failure) InvocationPump.Fail(proxy, failure);
    }

    internal void WriteHeld(PSCmdlet last) => _pump?.WriteHeld(last);

    internal bool IsLast(PSCmdlet proxy) => _proxies[^1] == proxy;

    /// <param name="markInput">See <see cref="InvocationPump.MarkInput"/>.</param>
    internal void Start(PSCmdlet first, bool markInput)
    {
        if (_pump is not null) return;
        var owners = new StageOwner[_stages.Length];
        for (var i = 0; i < owners.Length; i++)
        {
            owners[i] = StageOwner.Of(_proxies[i], first);
            _stages[i] = i == owners.Length - 1 ? StageArguments.ForLastStage(_stages[i]) : StageArguments.ForEarlierStage(_stages[i]);
        }
        var modules = _plan.Stages.Where(static s => s.Proxy is not null).Select(static s => s.Proxy!.Attribute.Module).Distinct(StringComparer.OrdinalIgnoreCase);
        _pump = new InvocationPump(_plan.Session, _stages, owners, string.Join(", ", modules), HasUpstream) { MarkInput = markInput };
        _pump.Start(first);
    }

    public void Dispose()
    {
        if (ReferenceEquals(t_waiting, this)) t_waiting = null;
        _pump?.Dispose();
    }
}

/// <summary>What a stage's -ErrorAction means for reporting an earlier stage's error through $?.</summary>
internal readonly record struct ErrorBinding(bool Bound, ActionPreference? Action)
{
    internal static readonly ErrorBinding None = new(false, null);

    internal static ErrorBinding Of(bool bound, object? value) => bound ? new(true, StageArguments.ToAction(value)) : None;

    internal static ErrorBinding Of(PSCmdlet proxy) => Of(proxy.MyInvocation.BoundParameters.TryGetValue("ErrorAction", out var action), action);

    /// <summary>A bound -ErrorAction wins over the preference variable, and any but Ignore would show the marker.</summary>
    internal bool CanReport => !Bound || Action == ActionPreference.Ignore;

    /// <summary>True when some proxy can report, or when no earlier stage can have an error that needs it.</summary>
    internal static bool CanFuse(IReadOnlyList<ErrorBinding> stages, IReadOnlyList<bool> isFilter)
    {
        var earlierAlwaysStop = true;
        for (var i = 0; i < stages.Count; i++)
        {
            if (!isFilter[i] && stages[i].CanReport) return true;
            if (i < stages.Count - 1 && (isFilter[i] || stages[i].Action != ActionPreference.Stop)) earlierAlwaysStop = false;
        }
        return earlierAlwaysStop;
    }
}
