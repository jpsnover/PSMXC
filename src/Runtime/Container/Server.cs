using System.Diagnostics;
using System.Management.Automation;
using System.Management.Automation.Runspaces;
using System.Text.Json.Nodes;
using Microsoft.PowerShell.Mxc.Wire;

namespace Microsoft.PowerShell.Mxc.Container;

/// <summary>
/// The container's half of a session. Two threads take turns:
/// the module thread owns the module's runspace and runs every invocation, one step at a time;
/// the pipeline thread (Start-MxcServer) writes what the module thread produces and reads the host's next message
/// only when the module thread is waiting for one.
/// A step that has to wait (for the host's reply, or for the host to read) runs steps of other invocations meanwhile.
/// </summary>
internal sealed partial class Server
{
    private static Server? s_current;
    private static readonly System.Reflection.PropertyInfo? s_keepSource = typeof(ErrorRecord).GetProperty("PreserveInvocationInfoOnce",
        System.Reflection.BindingFlags.Instance | System.Reflection.BindingFlags.NonPublic | System.Reflection.BindingFlags.Public);

    private readonly object _gate = new();
    private readonly Queue<Message> _incoming = new();
    private readonly Queue<Outgoing> _outgoing = new();
    private long _writing;      // time spent on writing, in Stopwatch ticks
    private readonly Framing _framing;
    private readonly PSLanguageMode _endpointMode;
    private readonly PSLanguageMode _languageMode;
    private readonly Thread _thread;
    private readonly Runspace _runspace;
    private readonly ContainerHost _host;
    private bool _waiting;      // the module thread has nothing to do until a message arrives
    private bool _detached;     // Start-MxcServer was stopped and no new one has attached
    private bool _unwinding;    // ... and the module thread has not finished stopping yet
    private Exception? _fatal;
    private System.Management.Automation.PowerShell? _loop;

    // Module thread only.
    private readonly List<Operation> _operations = new();
    private readonly List<Func<bool>> _frames = new();
    private readonly KeptObjects _kept = new();
    private Operation? _current;
    private (int, int) _target;
    private PSCmdlet _loopCommand = null!;

    internal AnchorCommand Anchor { get; set; } = null!;

    private sealed class Outgoing
    {
        internal object? Value;
        internal ErrorRecord? Error;
        internal bool Done;
        internal Exception? Failure;
    }

    private Server(string token, PSLanguageMode languageMode, PSLanguageMode endpointMode)
    {
        _framing = new Framing(token);
        _languageMode = languageMode;
        _endpointMode = endpointMode;
        var state = InitialSessionState.CreateDefault2();
        // Modules are imported later, into the open runspace: imported through the session state they would run in
        // FullLanguage whatever this says (docs/design.md D10).
        state.LanguageMode = languageMode;
        state.Commands.Add(new SessionStateCmdletEntry(ForwardCommand.Name, typeof(ForwardCommand), null));
        state.Commands.Add(new SessionStateCmdletEntry(PartCommand.Name, typeof(PartCommand), null));
        _host = new ContainerHost(this);
        _runspace = RunspaceFactory.CreateRunspace(_host, state);
        _runspace.ThreadOptions = PSThreadOptions.UseCurrentThread;
        _thread = new Thread(ModuleThread, 10 * 1024 * 1024) { IsBackground = true, Name = "MXC module" };
        if (OperatingSystem.IsWindows()) _thread.SetApartmentState(ApartmentState.STA); // as in pwsh itself
    }

    internal static Server Attach(string token, PSLanguageMode languageMode, PSLanguageMode endpointMode)
    {
        if (s_current is null)
        {
            s_current = new Server(token, languageMode, endpointMode);
            s_current._thread.Start();
        }
        var server = s_current;
        lock (server._gate)
        {
            while (server._unwinding) Monitor.Wait(server._gate);
            server._detached = false;
            server._incoming.Clear();
            server._outgoing.Clear();
            server._target = default;
            foreach (var part in server._framing.Encode(new JsonObject { ["k"] = "ready", ["mode"] = server._languageMode.ToString(), ["n"] = server._stateSequence, ["o"] = server._kept.Written }))
                server._outgoing.Enqueue(new Outgoing { Value = part });
            Monitor.PulseAll(server._gate);
        }
        return server;
    }

    // ---- Pipeline thread ----

    internal void Receive(PSObject? item)
    {
        if (!_framing.Feed(item, out var message)) throw new FormatException($"The contained server cannot go on: the host sent an object of type '{(item is null ? "null" : item.BaseObject.GetType().Name)}' that belongs to no message. Start only one Start-MxcServer, and send to it only through a session.");
        if (message is null) return;
        lock (_gate) { _incoming.Enqueue(message); Monitor.PulseAll(_gate); }
    }

    /// <summary>Writes the module's records until it needs another message.</summary>
    internal void Drain(Cmdlet writer)
    {
        while (true)
        {
            Outgoing item;
            lock (_gate)
            {
                while (_outgoing.Count == 0)
                {
                    if (_fatal is not null) throw new InvalidOperationException($"The thread that runs the modules of the contained server ended with {_fatal.GetType().Name}: {_fatal.Message}", _fatal);
                    if (_detached || (_waiting && _incoming.Count == 0)) return;
                    Monitor.Wait(_gate);
                }
                item = _outgoing.Dequeue();
            }
            var begun = Stopwatch.GetTimestamp();
            try
            {
                if (item.Error is not null)
                {
                    // Without this the record would name this command as its source, and change its FullyQualifiedErrorId.
                    s_keepSource?.SetValue(item.Error, true);
                    writer.WriteError(item.Error);
                }
                else writer.WriteObject(item.Value, enumerateCollection: false);
            }
            catch (Exception e) { item.Failure = e; }
            Interlocked.Add(ref _writing, Stopwatch.GetTimestamp() - begun);
            lock (_gate) { item.Done = true; Monitor.PulseAll(_gate); }
            if (item.Failure is PipelineStoppedException stopped) throw stopped;
        }
    }

    /// <summary>Stops every invocation, even one that is busy and not writing anything. The module stays loaded.</summary>
    internal void HardStop()
    {
        System.Management.Automation.PowerShell? loop;
        lock (_gate)
        {
            if (_detached) return;
            _detached = _unwinding = true;
            loop = _loop;
            Monitor.PulseAll(_gate);
        }
        loop?.BeginStop(null, null);
    }

    // ---- Module thread ----

    private void ModuleThread()
    {
        try
        {
            _runspace.Open();
            WatchEvents();
            Runspace.DefaultRunspace = _runspace;
            while (true)
            {
                using (var loop = System.Management.Automation.PowerShell.Create())
                {
                    loop.Runspace = _runspace;
                    loop.AddCommand(new CmdletInfo("Get-MxcAnchor", typeof(AnchorCommand))).AddParameter("Server", this)
                        .AddCommand(new CmdletInfo("Invoke-MxcLoop", typeof(LoopCommand))).AddParameter("Server", this);
                    Forward(loop.Streams);
                    lock (_gate) _loop = loop;
                    Exception? ended = null;
                    try { loop.Invoke(); } catch (Exception e) { ended = e; }
                    lock (_gate)
                    {
                        _loop = null;
                        // The loop ends only by being stopped.
                        if (!_detached) throw new InvalidOperationException(ended?.Message ?? "its loop returned, which it does only when it is stopped", ended);
                    }
                }
                foreach (var o in _operations) { o.Busy = false; o.DisposeStages(); }
                _operations.Clear();
                _frames.Clear();
                _replies.Clear();
                _current = null;
                lock (_gate)
                {
                    _unwinding = _waiting = false;
                    Monitor.PulseAll(_gate);
                    while (_detached) Monitor.Wait(_gate);
                }
            }
        }
        catch (Exception e)
        {
            lock (_gate) { _fatal = e; _unwinding = false; Monitor.PulseAll(_gate); }
        }
    }

    internal void Loop(PSCmdlet command)
    {
        _loopCommand = command;
        _hostLocation ??= command.SessionState.Path.CurrentFileSystemLocation.ProviderPath;
        UseCulture();
        _places.Clear();        // after a stop: their pipelines are spent
        FindPlaces();
        PumpUntil(static () => false, null);
    }

    /// <summary>Handles messages and runs other invocations' steps until <paramref name="ready"/>.</summary>
    /// <param name="starved">The invocation that is out of credit, when that is what it waits for.</param>
    private void PumpUntil(Func<bool> ready, Operation? starved)
    {
        _frames.Add(ready);
        try
        {
            if (_frames.Count == 1) Pump(ready, starved, mayRun: true);
            else if (!Pump(ready, starved, mayRun: false)) AtTop(() => Pump(ready, starved, mayRun: true));
        }
        finally { _frames.RemoveAt(_frames.Count - 1); }
    }

    /// <returns>False when there is something to run and it may not.</returns>
    private bool Pump(Func<bool> ready, Operation? starved, bool mayRun)
    {
        while (true)
        {
            while (TryTake(wait: false) is { } message) Take(message);
            if (ready()) return true;
            // The host says at once whether there is room, and mostly there is. Putting this one aside costs more.
            if (starved is { AwaitingRoom: true, NoRoom: false }) { Take(TryTake(wait: true)!); continue; }
            // Something below on this stack could go on, but only once this one returns. The host may be waiting for
            // just that and never read this one's records, so ask for more room.
            if (starved is { AskedForCredit: false } && _frames.Take(_frames.Count - 1).Any(static f => f()))
            {
                starved.AskedForCredit = true;
                Send(new JsonObject { ["k"] = "blocked", ["i"] = starved.Id });
            }
            if (_operations.FirstOrDefault(static o => o.Runnable) is { } next)
            {
                if (!mayRun) return false;
                // To the back, so that one with a lot of input does not hold up the others.
                _operations.Remove(next); _operations.Add(next);
                Step(next);
                continue;
            }
            Take(TryTake(wait: true)!);
        }

        void Take(Message m)
        {
            // Removing a module runs its code.
            if (mayRun || m.Kind != "modules") Dispatch(m); else AtTop(() => Dispatch(m));
        }
    }

    private Message? TryTake(bool wait)
    {
        lock (_gate)
        {
            if (wait)
            {
                _waiting = true;
                Monitor.PulseAll(_gate);
                while (_incoming.Count == 0 && !_detached) Monitor.Wait(_gate);
                _waiting = false;
            }
            if (_detached) throw new PipelineStoppedException();
            return _incoming.TryDequeue(out var message) ? message : null;
        }
    }

    private void Dispatch(Message m)
    {
        Recall(m);
        var target = _operations.Find(o => o.Id == m.Id);
        switch (m.Kind)
        {
            case "modules": DeclareModules(m); break;
            case "invoke" or "query": ApplyState(m.Header["st"] as JsonObject); _operations.Add(new Operation(m) { RoomAt = Interlocked.Read(ref _writing) }); break;
            case "state": foreach (var change in m.Items("all")) ApplyState(change as JsonObject); break;
            case "input": target?.Input.Enqueue(m.Payload[0]); break;
            case "end": if (target is not null) target.InputDone = true; break;
            case "credit":
                if (target is null) break;
                target.Credit += m.Number("n", 0);
                target.AskedForCredit = false;
                if (m.Flag("later")) target.NoRoom = true;
                if (m.Flag("room")) { target.AwaitingRoom = false; target.RoomAt = Interlocked.Read(ref _writing); }
                break;
            case "stop": if (target is not null) target.Stopping = true; break;
            case "reply": _replies[m.Number("n")] = m; break;
            default: throw new FormatException($"the contained server does not know the host's message '{m.Kind}'");
        }
    }

    /// <summary>Exchanges copies the host passes back for the originals, where they are still kept.</summary>
    private void Recall(Message m)
    {
        if (m.Header["live"] is not JsonObject live) return;
        foreach (var (place, ids) in live)
        {
            var i = int.Parse(place, System.Globalization.CultureInfo.InvariantCulture);
            if (ids is JsonValue id) m.Payload[i] = _kept.Find(id.GetValue<long>()) ?? m.Payload[i];
            else if ((m.Payload[i] is PSObject p ? p.BaseObject : m.Payload[i]) is System.Collections.IList list)
            {
                var all = ids!.AsArray();
                for (var k = 0; k < all.Count && k < list.Count; k++) if (_kept.Find(all[k]!.GetValue<long>()) is { } original) list[k] = original;
            }
        }
    }

    // ---- Steps ----

    private void Step(Operation o)
    {
        var outer = _current;
        Leave(outer);
        _current = o;
        o.Busy = true;
        try
        {
            Enter(o);
            Action? finish = null;
            // Apart from a command that waits below, or a failure of this one would count as that one's.
            if (Apart(() => finish = Work(o))) o.Failed = true;
            finish?.Invoke();
        }
        catch (Exception) when (_detached) { throw new PipelineStoppedException(); }
        finally { o.Busy = false; Leave(o); _current = outer; Enter(outer); }
    }

    /// <returns>How to end the invocation; null when it is not over.</returns>
    private Action? Work(Operation o)
    {
        try
        {
            if (o.Stopping) return () => Finish(o, "stopped");
            if (!o.Begun)
            {
                o.Begun = true;
                UsePreferences(null);     // the import is not part of the call
                ImportModules(o);
                if (o.IsQuery) { Answer(o); return () => Finish(o); }
                UsePreferences(o.Request.Header["pref"] as JsonObject);
                SetSharedVariables(o);
                ReportLocation(o);
                Build(o);
                for (var k = 0; k < o.Stages.Length; k++) Begin(o, k);
                if (o.ExpectsInput) return null;
                Run(o, 0, static s => s.Process());
            }
            else if (o.Input.TryDequeue(out var value))
            {
                Run(o, 0, s => s.Process(value));
                if (o.MarksInput)
                {
                    SendEvents(o);
                    TakeCredit(o);
                    Send(new JsonObject { ["k"] = "processed", ["i"] = o.Id });
                }
                return null;
            }
            End(o);
            SendEvents(o);
            return () => Finish(o, complete: true);
        }
        catch (Exception) when (_detached) { throw new PipelineStoppedException(); }
        catch (Exception e)
        {
            if (o.Stopping) return () => Finish(o, "stopped");
            return o.Failure is null && o.EndedThrough >= 0 ? EndEarly(o) : () => Fail(o, o.Failure ?? e);
        }
    }

    private Action EndEarly(Operation o)
    {
        try { End(o); SendEvents(o); return () => Finish(o, complete: true); }
        catch (Exception) when (_detached) { throw new PipelineStoppedException(); }
        catch (Exception e) { return o.Stopping ? () => Finish(o, "stopped") : () => Fail(o, o.Failure ?? e); }
    }

    private void Begin(Operation o, int k)
    {
        if (o.StageBegun[k]) return;
        o.StageBegun[k] = true;
        // Output and errors that a command writes go where the given command's would.
        Run(o, k, k > 0 || o.ExpectsInput ? s => s.Begin(_loopCommand) : s => s.Begin(Anchor));
    }

    private void End(Operation o)
    {
        for (var k = 0; k < o.Stages.Length; k++)
        {
            if (k <= o.EndedThrough) continue;
            try { Run(o, k, static s => s.End()); }
            catch (PipelineStoppedException) when (o.Failure is null && !o.Stopping && !_detached && o.EndedThrough >= k) { /* A later command wanted no more, as with Select-Object -First. */ }
        }
    }

    /// <summary>
    /// Runs something in a pipeline of its own. A stage hands the fact that its command wrote an error itself, which is
    /// what makes $? false, to the pipeline around it each time one of its parts ends.
    /// </summary>
    /// <returns>True when a stage that ran in it has failed.</returns>
    private bool Apart(Action part)
    {
        if (!_parts.TryPop(out var p)) p = new Part(this);
        p.Run = part;
        p.Pipeline.Invoke();
        // Not kept after a stop: its pipeline is spent.
        var (failed, thrown) = (p.Pipeline.HadErrors, p.Thrown);
        (p.Run, p.Thrown) = (null, null);
        _parts.Push(p);
        thrown?.Throw();
        return failed;
    }

    private readonly Stack<Part> _parts = new();

    /// <summary>Kept for the next step, because a step can be as small as one input object.</summary>
    private sealed class Part
    {
        internal readonly System.Management.Automation.PowerShell Pipeline = System.Management.Automation.PowerShell.Create(RunspaceMode.CurrentRunspace);
        internal Action? Run;
        internal System.Runtime.ExceptionServices.ExceptionDispatchInfo? Thrown;

        internal Part(Server server)
        {
            Pipeline.AddCommand(new CmdletInfo(PartCommand.Name, typeof(PartCommand))).AddParameter("Part", (Action)(() =>
            {
                // Around the pipeline, not through it: the engine would wrap or handle some of them.
                try { Run!(); } catch (Exception e) { Thrown = System.Runtime.ExceptionServices.ExceptionDispatchInfo.Capture(e); }
            }));
            server.Forward(Pipeline.Streams);
        }
    }

    /// <summary>
    /// Runs part of one stage. Whatever ends it unwinds the stages above as a stopped pipeline, which a module's
    /// try/catch cannot intercept, as when the engine itself runs the pipeline.
    /// </summary>
    private void Run(Operation o, int k, Action<SteppablePipeline> part)
    {
        var outer = o.Stage;
        o.Stage = k;
        try { part(o.Stages[k]!); }
        catch (Exception e)
        {
            if (!o.Stopping && !_detached && o.Failure is null && o.EndedThrough < k)
            {
                // Select-Object -First and its like. The type is internal to the engine.
                if (e.GetType().Name == "StopUpstreamCommandsException") o.EndedThrough = k;
                else { o.Failure = e; o.FailedStage = k; }
            }
            throw new PipelineStoppedException();
        }
        finally { o.Stage = outer; }
    }

    private void Build(Operation o)
    {
        var blocks = RebuildScriptBlocks(o.Request);
        var tag = "Deserialized." + o.Request.Text("tag");
        var stages = o.Request.Items("stages").Cast<JsonObject>().ToArray();
        o.Stages = new SteppablePipeline?[stages.Length];
        o.StageBegun = new bool[stages.Length];
        for (var k = 0; k < stages.Length; k++)
        {
            o.Stage = k;
            try
            {
                using var ps = System.Management.Automation.PowerShell.Create(RunspaceMode.CurrentRunspace);
                ps.AddCommand(Resolve((string?)stages[k]["m"], (string)stages[k]["c"]!));
                AddParameters(ps, (JsonArray)stages[k]["p"]!, o.Request.Payload, tag, blocks);
                var next = k + 1;
                Action<PSObject?> target = next < stages.Length
                    ? value => { Begin(o, next); Run(o, next, s => s.Process(value)); }
                    : value => EmitOutput(o, value);
                ps.AddCommand(ForwardCommand.Name).AddParameter("Target", target);
                o.Stages[k] = ps.GetSteppablePipeline();
            }
            catch (Exception e) { o.Failure = e; o.FailedStage = k; throw; }
            finally { o.Stage = -1; }
        }
    }

    private static void AddParameters(System.Management.Automation.PowerShell ps, JsonArray parameters, object?[] payload, string? tag, ScriptBlock[] blocks)
    {
        foreach (var p in parameters.Cast<JsonObject>())
        {
            var value = Restore(payload[(int)p["v"]!], tag, blocks);
            if ((string?)p["n"] is { } name) ps.AddParameter(name, value); else ps.AddArgument(value);
        }
    }

    /// <param name="complete">It ran to its own end, so that $? is known.</param>
    private void Finish(Operation o, string? how = null, bool complete = false)
    {
        _operations.Remove(o);
        o.DisposeStages();
        var done = new JsonObject { ["k"] = "done", ["i"] = o.Id, ["n"] = _stateSequence, ["o"] = _kept.Written };
        if (o.Request.Flag("back") && Backflow() is { } changes) done["back"] = changes;
        if (how is not null) done["how"] = how;
        if (complete) done["ok"] = !o.Failed;
        if (!o.IsQuery && _loopCommand.SessionState.PSVariable.GetValue(LastExitCode) is { } code
            && LanguagePrimitives.TryConvertTo(code, out int exit)) done["exit"] = exit;
        Send(done);
    }

    private void Fail(Operation o, Exception e)
    {
        switch (e)
        {
            // break or continue outside a loop, and exit, end the command quietly.
            case LoopFlowException or PipelineStoppedException or TerminateException: Finish(o); return;
            case ExitException exit:
                if (LanguagePrimitives.TryConvertTo(exit.Argument, out int code)) _loopCommand.SessionState.PSVariable.Set(LastExitCode, code);
                Finish(o);
                return;
        }
        var record = (e as IContainsErrorRecord)?.ErrorRecord ?? new ErrorRecord(e, "MxcContainedError", ErrorCategory.NotSpecified, null);
        // throw and -ErrorAction Stop end the caller's script; everything else ends only the statement.
        var statementOnly = e is not (ActionPreferenceStopException or RuntimeException { WasThrownFromThrowStatement: true });
        o.DisposeStages();
        try { SendEvents(o); }
        catch (PipelineStoppedException) when (!_detached) { /* The caller stopped it. The failure that ended the command still goes out below. */ }
        Send(new JsonObject { ["k"] = "fail", ["i"] = o.Id, ["s"] = o.FailedStage, ["so"] = statementOnly });
        o.Failed = true;
        Post(new Outgoing { Error = record }, wait: true);
        Finish(o, complete: true);
    }

    // ---- Sending ----

    private void Send(JsonObject header, params object?[] payload)
    {
        var parts = _framing.Encode(header, payload).Select(static p => new Outgoing { Value = p }).ToArray();
        for (var i = 0; i < parts.Length; i++) Post(parts[i], wait: i > 0 && !Snapshot.IsConstant(parts[i].Value));
    }

    /// <param name="wait">Return only after it is serialized, so that a later change by the module is not seen.</param>
    private void Post(Outgoing item, bool wait)
    {
        // Large text is waited for as well, or much of it could be queued before the time it takes is known.
        wait |= item.Value is string { Length: > LargeText } or PSObject { BaseObject: string { Length: > LargeText } };
        lock (_gate)
        {
            _outgoing.Enqueue(item);
            Monitor.PulseAll(_gate);
            if (!wait) return;
            while (!item.Done)
            {
                if (_detached) throw new PipelineStoppedException();
                Monitor.Wait(_gate);
            }
        }
        if (item.Failure is not null) throw item.Failure is PipelineStoppedException ? new PipelineStoppedException() : item.Failure;
    }

    private const int LargeText = 10000;

    /// <summary>
    /// How long to write before asking whether the host has room. Only the host knows what a record takes, and asking
    /// costs a round trip. What can be written in this time is little beside what the host holds before it ends the
    /// container.
    /// </summary>
    private static readonly long s_unasked = Stopwatch.Frequency / 10;

    /// <summary>Waits until the host has room for another record of this invocation, by number and by size.</summary>
    private void TakeCredit(Operation o)
    {
        if (!o.AwaitingRoom && Interlocked.Read(ref _writing) - o.RoomAt > s_unasked)
        {
            o.AwaitingRoom = true;
            o.NoRoom = false;
            Send(new JsonObject { ["k"] = "room", ["i"] = o.Id });
        }
        if (o.Credit <= 0 || o.AwaitingRoom) PumpUntil(() => (o.Credit > 0 && !o.AwaitingRoom) || o.Stopping, o);
        if (o.Stopping) throw new PipelineStoppedException();
        o.Credit--;
    }

    private void Aim(Operation o)
    {
        if (_target == (o.Id, o.Stage)) return;
        _target = (o.Id, o.Stage);
        Send(new JsonObject { ["k"] = "to", ["i"] = o.Id, ["s"] = o.Stage });
    }

    private void EmitOutput(Operation o, PSObject? value)
    {
        SendEvents(o);
        TakeCredit(o);
        if (value is null) { Send(new JsonObject { ["k"] = "null", ["i"] = o.Id, ["s"] = o.Stage }); return; }
        var undo = new Stack<Action>();
        try
        {
            var sent = Snapshot.Of(value, undo, Compute(value, undo));
            Aim(o);
            try { Post(new Outgoing { Value = sent }, wait: undo.Count > 0 || !Snapshot.IsConstant(sent)); }
            catch (Exception)
            {
                // Whether it arrived is not known: the engine can send the half that it had written. Its number is used up.
                _kept.Add(null);
                if (!_detached) Send(new JsonObject { ["k"] = "count", ["o"] = _kept.Written });
                throw;
            }
            _kept.Add(Snapshot.IsConstant(value) ? null : value);
        }
        finally { while (undo.TryPop(out var step)) step(); }
    }
}
