using System.Collections;
using System.Management.Automation;
using System.Management.Automation.Runspaces;
using System.Security.Cryptography;
using System.Text.Json;
using System.Text.Json.Nodes;
using Microsoft.PowerShell.Mxc.Wire;

namespace Microsoft.PowerShell.Mxc.Runtime;

/// <summary>
/// A contained PowerShell that runs commands of the modules it was told to load. One remote pipeline stays open for its
/// whole life: messages go in as pipeline input, records come back on its output and error streams.
/// Everything that comes back is hostile: it is read as data, checked, and never run or parsed as code.
/// </summary>
internal sealed class MxcSession : IMxcSession
{
    /// <summary>How long a module may take over dynamic parameters or completion before the prompt gets its keyboard back.</summary>
    internal static TimeSpan QueryTimeout { get; set; } = TimeSpan.FromSeconds(5);
    /// <summary>Metadata includes importing the module, which can legitimately take long.</summary>
    internal static TimeSpan MetadataTimeout { get; set; } = TimeSpan.FromMinutes(5);
    /// <summary>A stop asks first. After this it interrupts what is running, and after the second it ends the container.</summary>
    internal static TimeSpan StopGrace { get; set; } = TimeSpan.FromMilliseconds(500);
    internal static TimeSpan StopLimit { get; set; } = TimeSpan.FromSeconds(5);
    /// <summary>How long a call to a session that just broke waits to hear why.</summary>
    internal static TimeSpan EndLimit { get; set; } = TimeSpan.FromSeconds(10);

    private static readonly StringComparer s_paths = OperatingSystem.IsLinux() ? StringComparer.Ordinal : StringComparer.OrdinalIgnoreCase;

    /// <summary>What the host keeps for commands whose output nobody reads. Past it the container is ended.</summary>
    internal static long MaxUnread { get; set; } = 512L << 20;

    /// <summary>What one invocation may leave unread before the container is told to wait. A single object may be larger.</summary>
    internal static long MaxUnreadPerInvocation { get; set; } = 32L << 20;

    private readonly object _startLock = new();
    private readonly object _sendLock = new();      // one message at a time; taken before Gate, never after
    private readonly Action<MxcSession> _closed;
    private readonly string _token = Convert.ToHexString(RandomNumberGenerator.GetBytes(16));
    private readonly Dictionary<int, MxcInvocation> _open = new();
    private readonly SortedDictionary<string, IReadOnlyList<MxcComputedMember>> _modules = new(s_paths);
    private readonly HostState _state;
    private readonly Framing _outgoing;
    private Framing _incoming;
    private Runspace? _runspace;
    private MxcServerProcess? _server;
    private System.Management.Automation.PowerShell? _pipeline;
    private PSDataCollection<PSObject>? _input;
    private PSDataCollection<PSObject>? _begun;      // the input of a pipeline that the engine reads
    private int _released;                          // how much of it is let go of
    private MxcInvocation? _target;
    private int _targetStage = -1;
    private int _nextId;
    private bool _modulesChanged;
    private readonly Dictionary<string, string> _places = new(s_paths);     // see InContainer
    private bool _ready;
    private bool _interrupting;
    private Timer? _stopTimer;
    private MxcException? _failure;

    internal MxcSession(MxcPolicy policy, MxcSessionOptions options, Action<MxcSession> closed)
    {
        Policy = policy;
        Options = options;
        _closed = closed;
        _outgoing = new Framing(_token);
        _incoming = new Framing(_token);
        _state = new HostState(policy, Name);
    }

    /// <summary>Guards everything the caller, the transport and the timer share.</summary>
    internal object Gate { get; } = new();

    public string Id { get; } = Guid.NewGuid().ToString("n")[..8];
    public string Name => Policy.Name ?? $"Mxc-{Id}";
    public MxcPolicy Policy { get; }
    public MxcSessionOptions Options { get; }
    public MxcSessionState State { get; private set; }
    internal IMxcProcess? Process => _server?.Process;
    /// <summary>Null for a WSL container too, whose processes this computer does not list.</summary>
    public int? ProcessId => Process is { Id: not 0 and var id } ? id : null;

    public override string ToString()
    {
        var state = State == MxcSessionState.NotStarted ? "not started" : State.ToString().ToLowerInvariant();
        return $"{Name} ({Backend(Policy)}, {Options.LanguageMode}, {state})";
    }

    /// <summary>The name of what contains a process under this policy, on this system.</summary>
    internal static string Backend(MxcPolicy policy) => policy.Containment switch
    {
        "process" => OperatingSystem.IsWindows() ? "ProcessContainer" : OperatingSystem.IsMacOS() ? "Seatbelt" : "Bubblewrap",
        "processcontainer" => "ProcessContainer",
        "isolation_session" => "IsolationSession",
        var other => other.Length == 0 ? other : char.ToUpperInvariant(other[0]) + other[1..],
    };

    // ---- Start and end ----

    public void EnsureStarted() => Start(null);

    /// <summary>How long the last part of the start took: running the module's server, in milliseconds.</summary>
    internal double ReadyTime { get; private set; }
    internal StartTimes? Times { get; private set; }

    /// <param name="prepared">The contained PowerShell to use. Otherwise it is one from the warm pool, or a new one.</param>
    internal void Start(ServerConnection? prepared)
    {
        if (State == MxcSessionState.Open) return;
        lock (_startLock)
        {
            if (State == MxcSessionState.Open) return;
            ThrowIfOver();
            State = MxcSessionState.Starting;
            ServerConnection? connection = prepared;
            try
            {
                var request = ServerLaunch.Request(Policy, Options.AllowUnenforced, ContainerList.Session);
                connection ??= WarmPool.Take(request) ?? ServerConnection.Open(request, ContainerList.Session, (s, r) =>
                {
                    lock (Gate) { ThrowIfOver(); _server = s; _runspace = r; }
                });
                lock (Gate) { _server = connection.Server; _runspace = connection.Runspace; }
                Times = connection.Times;
                // What the container has is what it was started with, which in a pool was earlier.
                _state.Started(connection.Server.Request.Process.Environment);
                connection.Server.Describe(ContainerList.Session);
                connection.Runspace.StateChanged += (_, e) =>
                {
                    if (e.RunspaceStateInfo.State is RunspaceState.Broken or RunspaceState.Closed) ThreadPool.QueueUserWorkItem(_ => Break(null));
                };
                lock (Gate) ThrowIfOver();
                var clock = System.Diagnostics.Stopwatch.StartNew();
                StartPipeline();
                WaitUntilReady();
                ReadyTime = clock.Elapsed.TotalMilliseconds;
                lock (Gate)
                {
                    ThrowIfOver();
                    State = MxcSessionState.Open;
                }
            }
            catch (Exception e)
            {
                var failure = e as MxcException ?? new MxcException("MxcServerFailed",
                    $"The contained PowerShell server for MXC policy '{Policy}' could not be prepared for session '{Name}'. {ContainerFault.CompareStart} The reason: {e.Message}", null, Policy, e);
                Break(failure);
                connection?.Dispose();      // when the session was closed before it had one
                throw failure;
            }
        }
        Preload();
    }

    /// <summary>
    /// With an eager start the container imports the modules now, while the host goes on. Nobody waits for it: a module
    /// that fails to load is reported by the first command that needs it.
    /// </summary>
    private void Preload()
    {
        lock (Gate) if (Options.Start != MxcStart.Eager || State != MxcSessionState.Open || !_modulesChanged || _modules.Count == 0) return;
        try
        {
            SendModules();
            Open("query", static header => header["q"] = "load", new List<object?>(), null, background: true);
        }
        catch (MxcException) { /* The session is over, and the first command says why. */ }
    }

    private void StartPipeline()
    {
        var pipeline = System.Management.Automation.PowerShell.Create();
        pipeline.Runspace = _runspace;
        pipeline.AddCommand("Start-MxcServer").AddParameter("Token", _token)
            .AddParameter("LanguageMode", Options.LanguageMode.ToString()).AddParameter("EndpointLanguageMode", Options.EndpointLanguageMode.ToString());
        var input = new PSDataCollection<PSObject>();
        var output = new PSDataCollection<PSObject>();
        // The transport raises these one at a time, in the order the container wrote them, whichever stream it was.
        output.DataAdded += (_, _) => Each(output.ReadAll(), Receive);
        pipeline.Streams.Error.DataAdded += (_, _) => Each(pipeline.Streams.Error.ReadAll(), ReceiveError);
        void Each<T>(IEnumerable<T> items, Action<T> receive)
        {
            if (Volatile.Read(ref _pipeline) != pipeline) return;      // it is over, and another has taken its place
            foreach (var item in items) { Arrive(); Guarded(() => receive(item)); }
            Settle();
        }
        pipeline.InvocationStateChanged += (_, e) =>
        {
            if (e.InvocationStateInfo.State is PSInvocationState.Completed or PSInvocationState.Failed or PSInvocationState.Stopped)
                ThreadPool.QueueUserWorkItem(_ => PipelineEnded(pipeline, e.InvocationStateInfo.Reason));
        };
        lock (Gate)
        {
            _incoming = new Framing(_token);
            _target = null;
            _targetStage = -1;
            _pipeline = pipeline;
            _input = input;
            _released = 0;
        }
        _server!.Watch(pipeline.InstanceId);
        pipeline.BeginInvoke(input, output);
        Volatile.Write(ref _begun, input);
    }

    private void WaitUntilReady()
    {
        var deadline = Environment.TickCount64 + (long)MxcRemotingService.OpenTimeout.TotalMilliseconds;
        lock (Gate)
        {
            while (!_ready)
            {
                ThrowIfOver();
                var left = deadline - Environment.TickCount64;
                if (left <= 0) throw NotReady();
                Monitor.Wait(Gate, (int)left);
            }
        }
    }

    private MxcException NotReady() =>
        ContainerFault.NotResponding(Policy, "did not become ready");

    private void ThrowIfOver()
    {
        if (State == MxcSessionState.Closed) throw new MxcException("MxcSessionClosed", $"The command was not run: the MXC session '{Name}' is closed. {ContainerFault.Renew}", null, Policy);
        if (State != MxcSessionState.Broken) return;
        lock (Gate)
        {
            // Break says why only when the container is gone, because its exit code is part of the answer.
            var deadline = Environment.TickCount64 + (long)EndLimit.TotalMilliseconds;
            while (_failure is null && deadline - Environment.TickCount64 is > 0 and var left) Monitor.Wait(Gate, (int)left);
            throw new MxcException("MxcSessionBroken", $"The command was not run: the MXC session '{Name}' has ended. {ContainerFault.Renew} Why it ended: " +
                (_failure?.Message ?? "that is not known yet, because its container is still being ended. Get-MxcContainer shows whether it is still there."), _failure?.Field, Policy, _failure);
        }
    }

    private void PipelineEnded(System.Management.Automation.PowerShell pipeline, Exception? reason)
    {
        bool restart;
        MxcInvocation[] stopped;
        lock (Gate)
        {
            if (_pipeline != pipeline) return;
            restart = _interrupting && State == MxcSessionState.Open;
            _interrupting = false;
            stopped = _open.Values.ToArray();
            if (restart)
            {
                _ready = false;
                _open.Clear();
                foreach (var i in stopped) i.End(Stopped());
            }
        }
        if (!restart)
        {
            Break(reason is null ? null : new MxcException("MxcServerFailed", $"The contained server of MXC session '{Name}' failed. {ContainerFault.Renew} The reason: {reason.Message}", null, Policy, reason));
            return;
        }
        pipeline.Dispose();
        try { StartPipeline(); }
        catch (Exception e) { Break(new MxcException("MxcServerFailed", $"MXC session '{Name}' could not go on after a command was stopped, so its container was ended. {ContainerFault.Renew} The reason: {e.Message}", null, Policy, e)); return; }
        // The server takes a new pipeline only once the interrupted command is off its thread. The engine can also lose
        // a stop that meets a nested pipeline just as that one ends, and then the command runs on for ever.
        _ = Task.Delay(StopLimit).ContinueWith(_ => { if (!_ready && _pipeline != pipeline) Break(StopFailed()); }, TaskScheduler.Default);
    }

    /// <summary>Ends the container and everything that waits for it.</summary>
    private void Break(MxcException? why, bool closed = false)
    {
        lock (Gate)
        {
            if (State is MxcSessionState.Closed or MxcSessionState.Broken) return;
            State = closed ? MxcSessionState.Closed : MxcSessionState.Broken;
        }
        try { _server?.Process?.Dispose(); }
        catch (Exception) { /* Dispose comes here and must not throw. A container that could not be ended is still in Get-MxcContainer. */ }
        lock (Gate)
        {
            if (!closed && _server?.Violation is { } violation) why = new MxcException(violation.ErrorId, $"The container of MXC session '{Name}' was ended: {violation.Message}", null, Policy, violation);
            _failure = why ?? new MxcException(closed ? "MxcSessionEnded" : "MxcServerFailed", closed
                ? $"The MXC session '{Name}' was closed, and with it ended the commands that ran in it. {ContainerFault.Renew}"
                : _server?.DescribeExit() ?? $"The container of MXC session '{Name}' ended before its server ran. {ContainerFault.CompareStart}", null, Policy);
            foreach (var i in _open.Values) i.End(_failure);
            _open.Clear();
            _stopTimer?.Dispose();
            Monitor.PulseAll(Gate);
        }
        // The process is gone already, so this only lets go of the client's half.
        ThreadPool.QueueUserWorkItem(_ =>
        {
            try { _runspace?.Dispose(); _pipeline?.Dispose(); }
            catch (Exception) { /* On a pool thread, where it would end the host. The session has reported its end already. */ }
        });
        _closed(this);
    }

    public void Dispose() => Break(null, closed: true);

    // ---- Sending ----

    internal JsonObject Header(string kind, int id) => new() { ["k"] = kind, ["i"] = id };

    internal void Send(JsonObject header, params object?[] payload)
    {
        if (_objects.Originals(payload) is { } live) header["live"] = live;
        lock (_sendLock)
        {
            PSDataCollection<PSObject>? input;
            lock (Gate)
            {
                // Only while an interrupted pipeline is being replaced.
                while (!_ready && State == MxcSessionState.Open) Monitor.Wait(Gate);
                if (State != MxcSessionState.Open) return;  // whoever waits for an answer has been told
                input = _input;
            }
            Add(input!, header, payload);
        }
    }

    /// <param name="records">How many more records the container may send.</param>
    /// <param name="room">There is room for more bytes.</param>
    /// <param name="later">There is none, and the container will hear when there is.</param>
    internal void SendCredit(int id, int records, bool room, bool later = false)
    {
        var header = Header("credit", id);
        header["n"] = records;
        if (room) header["room"] = true;
        if (later) header["later"] = true;
        Send(header);
    }

    // ---- Receiving (transport thread) ----

    private readonly ReceivedObjects _objects = new();
    private readonly HostEvents _events = new();

    private void Guarded(Action receive)
    {
        try { receive(); }
        catch (Exception e)
        {
            var failure = ContainerFault.Protocol($"The container of MXC session '{Name}' sent something invalid and was ended: {ContainerFault.Clause(e.Message)}.", Policy, e);
            ThreadPool.QueueUserWorkItem(_ => Break(failure));
        }
    }

    // The bytes of the objects that came since the last record. What belongs to no record counts as read, but not while
    // the parts of a message are being kept for the rest of it.
    private long _arrived;
    private long Take() => Interlocked.Exchange(ref _arrived, 0);
    private void Arrive() => Interlocked.Add(ref _arrived, _server!.NextSize());
    private void Settle() { if (!_incoming.IsPartial) _server!.Read(Take()); }
    internal void WasRead(long bytes) => _server!.Read(bytes);

    private void Receive(PSObject? item)
    {
        if (!_incoming.Feed(item, out var message))
        {
            if (_target is null) throw new FormatException("output that belongs to no command");
            _objects.Add(item);
            Deliver(_target, new MxcRecord(MxcRecordKind.Output, item, _targetStage));
            return;
        }
        if (message is null) return;
        var m = message;
        if (m.Kind == "ready")
        {
            if (m.Text("mode") != Options.LanguageMode.ToString()) throw new FormatException($"the language mode '{Shown(m.Text("mode"))}' in place of the requested {Options.LanguageMode}");
            _state.Confirm(m.Number("n", 0));
            _objects.Count = m.Long("o");
            // Not from the thread that reads. Nobody else sends before the session is ready.
            ThreadPool.QueueUserWorkItem(_ => Guarded(Ready));
            return;
        }
        if (m.Kind == "count") { _objects.Count = m.Long("o"); return; }
        MxcInvocation? invocation;
        lock (Gate) _open.TryGetValue(m.Id, out invocation);
        var stage = m.Number("s");
        if (m.Kind == "to") { _target = invocation ?? new MxcInvocation(this, m.Id, null); _targetStage = stage; return; }
        if (invocation is null) return;     // finished or given up; what is left of it does not matter
        switch (m.Kind)
        {
            case "null": Deliver(invocation, new MxcRecord(MxcRecordKind.Output, null, stage)); break;
            case "text":
                var text = MxcTerminalText.Output(m.Text("m"));
                Deliver(invocation, m.Text("t") switch
                {
                    "W" => new MxcRecord(MxcRecordKind.Warning, new WarningRecord(text), stage),
                    "V" => new MxcRecord(MxcRecordKind.Verbose, new VerboseRecord(text), stage),
                    "D" => new MxcRecord(MxcRecordKind.Debug, new DebugRecord(text), stage),
                    _ => throw new FormatException($"text for the unknown stream '{Shown(m.Text("t"))}'"),
                });
                break;
            case "information": Deliver(invocation, new MxcRecord(MxcRecordKind.Information, HostCalls.Information(m), stage)); break;
            case "progress": Deliver(invocation, new MxcRecord(MxcRecordKind.Progress, HostCalls.Progress(m), stage)); break;
            case "call": Deliver(invocation, new MxcRecord(MxcRecordKind.HostCall, HostCalls.Bind(this, invocation, m), stage), m.Flag("counted")); break;
            case "event":
                if (_events.Bind(invocation, m, Interlocked.Read(ref _arrived)) is { } raise) Deliver(invocation, new MxcRecord(MxcRecordKind.HostCall, raise, stage));
                else Deliver(invocation, new MxcRecord(MxcRecordKind.Warning, new WarningRecord("The contained module raised an event under a name that only this PowerShell itself may use. The event was dropped."), stage));
                break;
            case "processed":
                if (!invocation.MarkOne()) throw new FormatException($"command {m.Id} processed more inputs than it was given, or nobody asked");
                Deliver(invocation, new MxcRecord(MxcRecordKind.InputProcessed, null));
                break;
            case "answer": invocation.Answer = m.Payload[0]?.ToString(); break;
            case "blocked":
                int? room;
                lock (Gate) room = invocation.Extend();
                if (room is null) throw new FormatException($"command {m.Id} wrote far more than anyone read");
                ThreadPool.QueueUserWorkItem(_ => SendCredit(m.Id, room.Value, room: true));    // never write from the thread that reads
                break;
            case "room":
                bool? free;
                lock (Gate) free = invocation.AskRoom();
                if (free is null) throw new FormatException($"command {m.Id} kept asking for room and wrote nothing");
                ThreadPool.QueueUserWorkItem(_ => SendCredit(m.Id, 0, room: free.Value, later: !free.Value));
                break;
            case "fail": invocation.PendingFailure = (m.Flag("so"), stage); _target = invocation; break;
            case "done": Complete(invocation, m); break;
            default: throw new FormatException($"the unknown message '{Shown(m.Kind)}'");
        }
    }

    /// <summary>The container's text, for the middle of a message.</summary>
    private static string Shown(string? text) => MxcTerminalText.Prompt(text, 40);

    /// <summary>An interrupted server drops the messages it had not looked at, so it gets again what is not sent twice.</summary>
    private void Ready()
    {
        PSDataCollection<PSObject> input;
        JsonObject? modules;
        lock (Gate)
        {
            if (State != MxcSessionState.Open) { _ready = true; Monitor.PulseAll(Gate); return; }     // the first start
            input = _input!;
            _modulesChanged = true;
            modules = ModulesHeader();
        }
        var changes = _state.Unconfirmed();
        if (changes.Length > 0) Add(input, new JsonObject { ["k"] = "state", ["all"] = new JsonArray(changes) });
        if (modules is not null) Add(input, modules);
        lock (Gate) { _ready = true; Monitor.PulseAll(Gate); }
    }

    private void Add(PSDataCollection<PSObject> input, JsonObject header, params object?[] payload)
    {
        try
        {
            foreach (var part in _outgoing.Encode(header, payload)) input.Add(PSObject.AsPSObject(part));
            // The collection keeps all that was ever sent, and only the engine can tell it not to. From BeginInvoke on, the
            // engine has written an object to the pipe's queue when Add returns, and never looks at it again.
            if (Volatile.Read(ref _begun) == input) for (; _released < input.Count; _released++) input[_released] = null!;
        }
        catch (InvalidOperationException) { /* Closed meanwhile. Whoever waits for an answer has been told. */ }
    }

    private void ReceiveError(ErrorRecord record)
    {
        if (_target is null) throw new FormatException("an error that belongs to no command");
        if (_target.PendingFailure is { } failure)
        {
            _target.PendingFailure = null;
            _target.Failure = new MxcTerminatingException(record, failure.StatementOnly, failure.Stage);
            return;
        }
        Deliver(_target, new MxcRecord(MxcRecordKind.Error, record, _targetStage));
    }

    private void Deliver(MxcInvocation invocation, MxcRecord record, bool counted = true)
    {
        lock (Gate)
            if (!invocation.Add(record, counted, Take())) throw new FormatException($"command {invocation.Id} wrote more than it was allowed to");
    }

    private void Complete(MxcInvocation invocation, Message m)
    {
        // Numbers that have come apart would exchange objects for the wrong ones.
        if (m.Long("o") != _objects.Count) throw new FormatException($"{_objects.Count} objects where it says it wrote {m.Long("o")}");
        _state.Confirm(m.Number("n", 0));
        var exit = m.Number("exit", int.MinValue);
        lock (Gate)
        {
            _open.Remove(invocation.Id);
            if (exit != int.MinValue) invocation.LastExitCode = exit;
            if (m.Header["ok"] is JsonValue ok && ok.TryGetValue(out bool succeeded)) invocation.Succeeded = succeeded;
            var end = m.Text("how") == "stopped" ? Stopped() : (Exception?)invocation.Failure;
            if (_state.FlowsBack && m.Header["back"] is JsonObject changes && invocation.Context is { } context) invocation.EndAfter(() => Backflow(changes, context), end);
            else invocation.End(end);
        }
        // A new target must be named before any more output.
        if (_target == invocation) _target = null;
    }

    /// <summary>Runs on the caller's thread, which is the only one that may touch its session state.</summary>
    private IEnumerable<MxcRecord> Backflow(JsonObject changes, MxcInvocationContext context) =>
        _state.Apply(changes, context.SessionState, context.ModuleName).Select(static line =>
        {
            var record = new InformationRecord(line, HostCalls.OwnSource);
            record.Tags.Add(HostCalls.BackflowTag);
            return new MxcRecord(MxcRecordKind.Information, record, 0);
        });

    private MxcException StopFailed() => new("MxcStopFailed", $"A contained command did not stop within {StopLimit.TotalSeconds:0.#} seconds, so the container of MXC session '{Name}' was ended, and with it what its modules remembered. {ContainerFault.Renew}", null, Policy);
    private MxcException Stopped() => new("MxcInvocationStopped", $"The contained command in MXC session '{Name}' was stopped before its end, because its caller was. What it had done by then stays done; the session can be used on.", null, Policy);

    // ---- Stopping ----

    internal void StopInvocation(MxcInvocation invocation)
    {
        if (State != MxcSessionState.Open) return;
        lock (Gate) _stopTimer ??= new Timer(_ => CheckStops(), null, StopGrace, StopGrace);
        ThreadPool.QueueUserWorkItem(_ => Send(Header("stop", invocation.Id)));
    }

    /// <summary>
    /// A command that is busy does not see the request to stop. Interrupting it interrupts all of them, so that waits
    /// until all of them are to stop: normally at once, since Ctrl-C stops the whole host pipeline.
    /// </summary>
    private void CheckStops()
    {
        System.Management.Automation.PowerShell? interrupt = null;
        lock (Gate)
        {
            var stopping = _open.Values.Where(static i => i.Stopping).ToArray();
            if (stopping.Length == 0) { _stopTimer?.Dispose(); _stopTimer = null; return; }
            if (_open.Values.Any(static i => i is { Stopping: false, Background: false })) return;
            var now = Environment.TickCount64;
            if (stopping.All(i => now - i.StopRequested >= StopGrace.TotalMilliseconds) && !_interrupting) { _interrupting = true; interrupt = _pipeline; }
            else if (stopping.Any(i => now - i.StopRequested >= StopLimit.TotalMilliseconds))
            {
                ThreadPool.QueueUserWorkItem(_ => Break(StopFailed()));
            }
        }
        try { interrupt?.BeginStop(null, null); }
        catch (ObjectDisposedException) { /* The pipeline ended by itself meanwhile. */ }
    }

    // ---- Commands ----

    /// <summary>The oldest unanswered call to the host among the other invocations.</summary>
    internal MxcInvocation? OldestWaitingCall(MxcInvocation asking)
    {
        MxcInvocation? oldest = null;
        foreach (var i in _open.Values)
            if (i != asking && i.HasWaitingCall && (oldest is null || i.CallWaitingSince < oldest.CallWaitingSince)) oldest = i;
        return oldest;
    }

    public void AddModule(string moduleManifestPath, IReadOnlyList<MxcComputedMember>? computedMembers = null)
    {
        ArgumentException.ThrowIfNullOrEmpty(moduleManifestPath);
        lock (Gate) { _modules[moduleManifestPath] = computedMembers?.ToArray() ?? Array.Empty<MxcComputedMember>(); _modulesChanged = true; }
        if (Options.Start == MxcStart.Eager) ThreadPool.QueueUserWorkItem(_ => Preload());
    }

    public void RemoveModule(string moduleManifestPath)
    {
        lock (Gate) { if (!_modules.Remove(moduleManifestPath)) return; _modulesChanged = true; }
        SendModules();
    }

    private void SendModules()
    {
        JsonObject? header;
        lock (Gate) header = ModulesHeader();
        if (header is not null) Send(header);
    }

    /// <summary>A module of the session, by the path that the container has it at. A name stays as it is.</summary>
    private string? InContainer(string? module)
    {
        if (module is null || !WslcPaths.Applies(Policy)) return module;
        lock (Gate)
        {
            if (!_modules.ContainsKey(module)) return module;
            if (!_places.TryGetValue(module, out var place)) _places[module] = place = WslcPaths.ToContainer(Policy, module);
            return place;
        }
    }

    private JsonObject? ModulesHeader()
    {
        if (!_modulesChanged || State != MxcSessionState.Open) return null;
        _modulesChanged = false;
            // The scripts are opaque text here; only the container compiles them.
            var computed = _modules.SelectMany(m => m.Value.Select(c => (JsonNode?)new JsonObject { ["m"] = InContainer(m.Key), ["t"] = c.TypeName, ["n"] = c.Name, ["s"] = c.Script })).ToArray();
        return new JsonObject { ["k"] = "modules", ["paths"] = new JsonArray(_modules.Keys.Select(p => (JsonNode?)InContainer(p)).ToArray()), ["computed"] = new JsonArray(computed) };
    }

    public IMxcInvocation Invoke(IReadOnlyList<MxcStage> stages, MxcInvocationContext context)
    {
        ArgumentNullException.ThrowIfNull(stages);
        ArgumentNullException.ThrowIfNull(context);
        if (stages.Count == 0) throw new ArgumentException($"Nothing was run in MXC session '{Name}': a pipeline needs at least one stage, and there are none. Pass one MxcStage for each command.", nameof(stages));
        var arguments = new ArgumentWriter(Options.EndpointLanguageMode, Policy);
        var list = new JsonArray();
        foreach (var stage in stages) list.Add(new JsonObject { ["m"] = InContainer(stage.Module), ["c"] = stage.Command, ["p"] = arguments.Add(stage.Parameters) });
        var shared = new JsonArray();
        foreach (var name in Options.ShareVariable) shared.Add(new JsonObject { ["n"] = name, ["v"] = arguments.Variable(context.SessionState.PSVariable.Get(name)) });
        _state.CheckLocation(context.SessionState);
        EnsureStarted();
        SendModules();
        var label = context.ModuleName is { Length: > 0 } module ? $"MXC {Name}: {module}" : $"MXC {Name}";
        return Open("invoke", header =>
        {
            header["in"] = context.ExpectsInput;
            if (context is { ExpectsInput: true, MarkInput: true }) header["mark"] = true;
            header["stages"] = list;
            arguments.Complete(header);
            header["pref"] = HostState.Preferences(context.SessionState);
            if (shared.Count > 0) header["vars"] = shared;
            if (_state.FlowsBack) header["back"] = true;
        }, arguments.Payload, context.Host is null ? null : new LabelledHost(context.Host, label, Options.NoHostPrompt), context);
    }

    private MxcInvocation Open(string kind, Action<JsonObject> fill, List<object?> payload, LabelledHost? host, MxcInvocationContext? context = null, bool background = false)
    {
        var invocation = new MxcInvocation(this, Interlocked.Increment(ref _nextId), host) { Context = context, Background = background };
        var header = Header(kind, invocation.Id);
        fill(header);
        lock (Gate)
        {
            // When all that is open is being stopped, let that finish first. A command sent now would be behind it, and
            // would keep it from being interrupted. StopLimit bounds the wait.
            while (State == MxcSessionState.Open && _open.Values.Any(static i => i.Stopping) && _open.Values.All(static i => i.Stopping || i.Background)) Monitor.Wait(Gate, StopGrace);
            ThrowIfOver();
            _open[invocation.Id] = invocation;
        }
        if (context is null) { Send(header, payload.ToArray()); return invocation; }
        lock (_state.Lock)
        {
            if (_state.Changes(context.SessionState, context.Host, context.ModuleName, out var warning) is { } changes) header["st"] = changes;
            if (warning is not null) lock (Gate) invocation.Add(new MxcRecord(MxcRecordKind.Warning, new WarningRecord(warning), 0), counted: false);
            Send(header, payload.ToArray());
        }
        return invocation;
    }

    // ---- Questions ----

    public string GetModuleMetadataJson(string moduleManifestPath) => Ask("metadata", moduleManifestPath, null, null, null, null, MetadataTimeout);

    public string GetDynamicParametersJson(string moduleManifestPath, string command, IReadOnlyList<MxcParameter> bound) =>
        Ask("dynamic", moduleManifestPath, command, null, null, bound, QueryTimeout);

    public string CompleteArgumentJson(string moduleManifestPath, string command, string parameter, string wordToComplete, IReadOnlyList<MxcParameter> bound) =>
        Ask("complete", moduleManifestPath, command, parameter, wordToComplete, bound, QueryTimeout);

    private string Ask(string question, string module, string? command, string? parameter, string? word, IReadOnlyList<MxcParameter>? bound, TimeSpan timeout)
    {
        // A script block among the bound values says nothing about parameters, and an endpoint may not take it.
        var known = bound?.Where(static p => p.Value is not (ScriptBlock or MxcScriptBlock)).ToArray() ?? Array.Empty<MxcParameter>();
        var arguments = new ArgumentWriter(PSLanguageMode.NoLanguage, Policy);
        var list = arguments.Add(known);
        lock (Gate) if (!_modules.ContainsKey(module)) throw new MxcException("MxcModuleNotDeclared", $"The {question} question about '{module}' was not asked: the module is not part of MXC session '{Name}'. Import it into the session with Import-MxcModule -MxcSession.", null, Policy);
        EnsureStarted();
        SendModules();
        using var asked = Open("query", header =>
        {
            header["q"] = question; header["module"] = InContainer(module); header["command"] = command; header["parameter"] = parameter; header["word"] = word; header["p"] = list;
        }, arguments.Payload, null);
        var deadline = Environment.TickCount64 + (long)timeout.TotalMilliseconds;
        var about = command is null ? "" : $" about its command '{command}'";
        MxcRecord? record;
        // Another invocation's call to the host, which this one waits behind, is this caller's to run.
        while (asked.TryRead(out record, (int)Math.Max(0, deadline - Environment.TickCount64)) && record is { Kind: MxcRecordKind.HostCall, Data: Action call }) call();
        if (record is null)
            throw new MxcException("MxcQueryTimeout", $"The contained module '{Path.GetFileNameWithoutExtension(module)}' did not answer the {question} question{about} within {timeout.TotalSeconds:0.#} seconds. " +
                $"{(question == "metadata" ? "Look for what makes its import slow" : "Look for what is slow in the command's dynamicparam block or argument completers")}, or for a command that keeps the session busy.", null, Policy);
        return record.Data switch
        {
            MxcException e => throw e,
            Exception e => throw new MxcException("MxcModuleFailed", $"The contained module '{Path.GetFileNameWithoutExtension(module)}' could not answer the {question} question{about}. Check that MXC policy '{Policy}' grants read access to the module's folder and to the modules it needs. The reason: {e.Message}", null, Policy, e),
            _ => asked.Answer ?? throw ContainerFault.Protocol($"The container of MXC session '{Name}' gave no answer to the {question} question{about}.", Policy),
        };
    }
}
