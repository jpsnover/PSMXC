using System.Diagnostics;
using System.Management.Automation;
using Microsoft.PowerShell.Mxc.Runtime;

namespace Microsoft.PowerShell.Mxc;

/// <summary>What Measure-MxcStartup found for one policy. Times are medians in milliseconds.</summary>
public sealed class MxcStartupMeasurement
{
    public string? PolicyName { get; init; }
    public string Backend { get; init; } = "";
    public int Count { get; init; }
    /// <summary>From nothing to a session that takes calls. The next four are its parts.</summary>
    public double ColdStart { get; init; }
    public double Launch { get; init; }
    public double Connect { get; init; }
    public double Load { get; init; }
    public double Ready { get; init; }
    /// <summary>The same with a container that a warm pool had started.</summary>
    public double WarmStart { get; init; }
    /// <summary>One call of a command that does nothing, in a session that has been used before.</summary>
    public double Call { get; init; }
    /// <summary>The slowest of twenty such calls.</summary>
    public double Call95 { get; init; }
}

/// <summary>Measures starts and calls under a policy, with containers of its own that it ends afterwards.</summary>
[Cmdlet(VerbsDiagnostic.Measure, "MxcStartup")]
[OutputType(typeof(MxcStartupMeasurement))]
public sealed class MeasureMxcStartupCommand : MxcRuntimeCmdlet
{
    private const int WarmUp = 100, Calls = 200;

    [Parameter(Mandatory = true, Position = 0, ValueFromPipeline = true)] [ValidateNotNullOrEmpty] public object MxcPolicy { get; set; } = null!;
    /// <summary>How many starts of each kind to measure.</summary>
    [Parameter] [ValidateRange(1, 100)] public int Count { get; set; } = 3;
    [Parameter] public SwitchParameter AllowUnenforced { get; set; }

    private volatile IDisposable? _running;
    private volatile MxcServerProcess? _starting;
    private volatile bool _stopped;

    protected override void StopProcessing()
    {
        _stopped = true;
        _starting?.Process?.Kill();
        _running?.Dispose();
    }

    private ServerConnection Open(MxcPolicy policy, string kind) => ServerConnection.Open(ServerLaunch.Request(policy, AllowUnenforced, "Measure"), kind, (server, _) =>
    {
        _starting = server;
        if (_stopped) server.Process?.Kill();
    });

    private T Running<T>(T started) where T : IDisposable
    {
        _running = started;
        if (!_stopped) return started;
        started.Dispose();
        throw new PipelineStoppedException();
    }

    protected override void ProcessRecord()
    {
        var policy = Resolve(MxcPolicy);
        try { WriteObject(Measure(policy)); }
        catch (MxcException) when (_stopped) { throw new PipelineStoppedException(); }
        catch (MxcException e) { throw Terminate(e, policy); }
    }

    private MxcSession Session(MxcPolicy policy) => (MxcSession)ModuleInitializer.Sessions.GetOrCreate(policy, new MxcSessionOptions
    {
        LanguageMode = policy.Sidecar.LanguageMode, EndpointLanguageMode = policy.Sidecar.EndpointLanguageMode, AllowUnenforced = AllowUnenforced, NoHostPrompt = true, Dedicated = true,
    });

    private MxcStartupMeasurement Measure(MxcPolicy policy)
    {
        var cold = new List<(double Total, StartTimes Times, double Ready)>();
        var warm = new List<double>();
        var calls = new List<double>();
        for (var n = 0; n < Count; n++)
        {
            using (var session = Running(Session(policy)))
            {
                var clock = Stopwatch.StartNew();
                session.Start(Open(policy, ContainerList.Session));
                cold.Add((clock.Elapsed.TotalMilliseconds, session.Times!, session.ReadyTime));
                if (n == 0) calls = Call(session);
            }
            var prepared = Running(Open(policy, ContainerList.Warm));
            using (var session = Running(Session(policy)))
            {
                var clock = Stopwatch.StartNew();
                session.Start(prepared);
                warm.Add(clock.Elapsed.TotalMilliseconds);
            }
        }
        calls.Sort();
        return new MxcStartupMeasurement
        {
            PolicyName = policy.Name, Backend = MxcSession.Backend(policy), Count = Count,
            ColdStart = Median(cold.Select(static c => c.Total)), Launch = Median(cold.Select(static c => c.Times.Launch)), Connect = Median(cold.Select(static c => c.Times.Connect)),
            Load = Median(cold.Select(static c => c.Times.Load)), Ready = Median(cold.Select(static c => c.Ready)),
            WarmStart = Median(warm), Call = Median(calls), Call95 = Math.Round(calls[(int)(calls.Count * 0.95)], 2),
        };
    }

    private List<double> Call(MxcSession session)
    {
        var stages = new[] { new MxcStage("Out-Null", Array.Empty<MxcParameter>()) };
        var context = new MxcInvocationContext { SessionState = SessionState };
        var times = new List<double>();
        for (var n = 0; n < WarmUp + Calls; n++)
        {
            var clock = Stopwatch.StartNew();
            using var call = session.Invoke(stages, context);
            MxcRecord? record;
            do call.TryRead(out record, -1); while (record!.Kind != MxcRecordKind.Completed);
            if (record.Data is Exception e) throw e as MxcException ?? new MxcException("MxcMeasureFailed",
                $"The time of a call could not be measured: Out-Null failed in a container of policy '{session.Policy}': {ContainerFault.Clause(e.Message)}. Run a command there with Invoke-MxcCommand to see whether any works.", null, session.Policy, e);
            if (n >= WarmUp) times.Add(clock.Elapsed.TotalMilliseconds);
        }
        return times;
    }

    private static double Median(IEnumerable<double> values)
    {
        var sorted = values.Order().ToArray();
        return Math.Round(sorted[sorted.Length / 2], 2);
    }
}
