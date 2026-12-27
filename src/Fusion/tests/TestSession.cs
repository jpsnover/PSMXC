// Test double of IMxcSession. Each invocation is a real pipeline in another runspace; every object that crosses is
// serialized and counted. It is not a container and must never leave the tests folder.
using System;
using System.Collections;
using System.Collections.Concurrent;
using System.Collections.Generic;
using System.Linq;
using System.Management.Automation;
using System.Management.Automation.Runspaces;
using System.Threading;
using Microsoft.PowerShell.Mxc;

public sealed class TestSession : IMxcSession
{
    readonly string _modulePath;
    readonly ConcurrentBag<Runspace> _idle = new();
    int _crossings, _starts;
    public TestSession(string name, string modulePath) { Name = name; _modulePath = modulePath; }
    public string Id { get; } = Guid.NewGuid().ToString("n");
    public string Name { get; }
    public MxcPolicy Policy { get; set; } = new();
    public MxcSessionOptions Options { get; } = new();
    public MxcSessionState State { get; set; } = MxcSessionState.NotStarted;
    public int? ProcessId => null;
    public int StartDelay { get; set; }
    public Exception StartFailure { get; set; }
    public int Starts => _starts;
    /// <summary>Objects that crossed the boundary, in either direction.</summary>
    public int Crossings { get => _crossings; set => _crossings = value; }
    /// <summary>Every pipeline that was sent, as "A|B|C".</summary>
    public List<string> Sent { get; } = new();
    public List<IReadOnlyList<MxcStage>> Stages { get; } = new();
    /// <summary>For each invocation, whether the host waits for every input.</summary>
    public List<bool> Marked { get; } = new();
    public ConcurrentQueue<TestInvocation> Invocations { get; } = new();
    /// <summary>What invocations say about $?: "Unknown", "True", "False", or "Real": an error whose id starts with Hard fails.</summary>
    public string Status { get; set; } = "Unknown";
    /// <summary>Record placed before the output of the next invocation.</summary>
    public MxcRecord Inject { get; set; }

    /// <summary>Answer every call with nothing, at once. For timing the host's side.</summary>
    public bool Instant { get; set; }
    public int InstantErrors { get; set; }

    public void EnsureStarted()
    {
        lock (_idle)
        {
            if (State == MxcSessionState.Open) return;
            Thread.Sleep(StartDelay);
            if (StartFailure != null) throw StartFailure;
            _starts++; State = MxcSessionState.Open;
        }
    }
    public void Reset() { Crossings = 0; Sent.Clear(); Stages.Clear(); Marked.Clear(); Invocations.Clear(); }
    public void AddModule(string path, IReadOnlyList<MxcComputedMember> computed = null) { }
    public void RemoveModule(string path) { }
    public string GetModuleMetadataJson(string path) => throw new NotSupportedException();
    public string GetDynamicParametersJson(string path, string command, IReadOnlyList<MxcParameter> bound) => throw new NotSupportedException();
    public string CompleteArgumentJson(string path, string command, string parameter, string word, IReadOnlyList<MxcParameter> bound) => throw new NotSupportedException();

    public IMxcInvocation Invoke(IReadOnlyList<MxcStage> stages, MxcInvocationContext context)
    {
        if (State != MxcSessionState.Open) throw new InvalidOperationException("The invoker must start the session first.");
        if (Instant) return new InstantInvocation { Errors = InstantErrors };
        Sent.Add(string.Join("|", stages.Select(s => s.Command))); Stages.Add(stages); Marked.Add(context.MarkInput);
        if (!_idle.TryTake(out var runspace))
        {
            var iss = InitialSessionState.CreateDefault2(); iss.ImportPSModule(new[] { _modulePath });
            if (OperatingSystem.IsWindows()) iss.ExecutionPolicy = Microsoft.PowerShell.ExecutionPolicy.Bypass;
            runspace = RunspaceFactory.CreateRunspace(iss); runspace.Open();
        }
        foreach (var name in new[] { "ErrorActionPreference", "VerbosePreference", "DebugPreference", "WarningPreference", "InformationPreference", "WhatIfPreference" })
            runspace.SessionStateProxy.SetVariable(name, context.SessionState.PSVariable.GetValue(name));
        // As Runtime does: silenced errors still have to reach the host, which records them.
        if (LanguagePrimitives.TryConvertTo(context.SessionState.PSVariable.GetValue("ErrorActionPreference"), out ActionPreference action) && action == ActionPreference.SilentlyContinue)
            runspace.SessionStateProxy.SetVariable("ErrorActionPreference", ActionPreference.Continue);
        var i = new TestInvocation(this, runspace, stages, context.ExpectsInput, context.MarkInput, Inject);
        Inject = null; Invocations.Enqueue(i);
        return i;
    }
    internal void Return(Runspace r) => _idle.Add(r);
    internal object Cross(object value)
    {
        Interlocked.Increment(ref _crossings);
        return value == null ? null : PSSerializer.Deserialize(PSSerializer.Serialize(value, 3));
    }
    internal static object Argument(object value, Runspace runspace)
    {
        if (value is PSObject p && p.BaseObject is not PSCustomObject) value = p.BaseObject;
        if (value is ScriptBlock) throw new InvalidOperationException("A raw ScriptBlock was sent.");
        if (value is MxcScriptBlock block)
        {
            using var ps = PowerShell.Create(); ps.Runspace = runspace;
            var variables = new Hashtable(); foreach (var kv in block.Variables) variables[kv.Key] = Argument(kv.Value, runspace);
            return ps.AddScript("param($__t, $__v) foreach ($__k in $__v.Keys) { Set-Variable -Name $__k -Value $__v[$__k] }; [scriptblock]::Create($__t).GetNewClosure()", true)
                .AddArgument(block.Text).AddArgument(variables).Invoke()[0].BaseObject;
        }
        if (value is IDictionary d) { var h = new Hashtable(StringComparer.OrdinalIgnoreCase); foreach (DictionaryEntry e in d) h[e.Key] = Argument(e.Value, runspace); return h; }
        if (value is object[] a) return a.Select(x => Argument(x, runspace)).ToArray();
        return value == null ? null : PSSerializer.Deserialize(PSSerializer.Serialize(value, 3));
    }
    public void Dispose() { while (_idle.TryTake(out var r)) r.Dispose(); State = MxcSessionState.Closed; }
}

public sealed class InstantInvocation : IMxcInvocation
{
    public int? LastExitCode => null;
    public void WriteInput(object value) { }
    public void CompleteInput() { }
    public int Errors { get; set; }
    public bool TryRead(out MxcRecord record, int timeout)
    {
        record = Errors-- > 0 ? new MxcRecord(MxcRecordKind.Error, new ErrorRecord(new Exception("x"), "X", ErrorCategory.NotSpecified, null), 0) : new MxcRecord(MxcRecordKind.Completed, null);
        return true;
    }
    public void Stop() { }
    public void Dispose() { }
}

public sealed class TestInvocation : IMxcInvocation
{
    readonly TestSession _session; readonly Runspace _runspace; readonly PowerShell _ps = PowerShell.Create();
    readonly PSDataCollection<object> _input = new(); readonly BlockingCollection<MxcRecord> _records = new();
    readonly ManualResetEventSlim _done = new(); readonly List<string> _names;
    public bool Stopped { get; private set; }
    public bool Disposed { get; private set; }
    public int? LastExitCode { get; private set; }
    public bool? Succeeded { get; private set; }

    internal TestInvocation(TestSession session, Runspace runspace, IReadOnlyList<MxcStage> stages, bool expectsInput, bool markInput, MxcRecord inject)
    {
        _session = session; _runspace = runspace; _ps.Runspace = runspace; _names = stages.Select(x => x.Command).ToList();
        runspace.SessionStateProxy.SetVariable("LASTEXITCODE", null);
        if (inject != null) _records.Add(inject);
        // A stage writes its object only once every later stage has finished with it.
        if (markInput) _ps.AddScript("param($Mark, [Parameter(ValueFromPipeline)] $InputObject) process { , $InputObject; $Mark.Invoke() }", true)
            .AddParameter("Mark", new Action(() => _records.Add(new MxcRecord(MxcRecordKind.InputProcessed, null))));
        foreach (var stage in stages)
        {
            _ps.AddCommand(stage.Command);
            foreach (var p in stage.Parameters) { var v = TestSession.Argument(p.Value, runspace); if (p.Name == null) _ps.AddArgument(v); else _ps.AddParameter(p.Name, v); }
        }
        var output = new PSDataCollection<PSObject>();
        output.DataAdded += (s, e) => { var o = output[e.Index]; _records.Add(new MxcRecord(MxcRecordKind.Output, session.Cross(o), stages.Count - 1)); };
        var st = _ps.Streams;
        st.Error.DataAdded += (s, e) => { var r = st.Error[e.Index]; _records.Add(new MxcRecord(MxcRecordKind.Error, r, Stage(r.InvocationInfo))); };
        st.Warning.DataAdded += (s, e) => { var r = st.Warning[e.Index]; _records.Add(new MxcRecord(MxcRecordKind.Warning, r, Stage(r.InvocationInfo))); };
        st.Verbose.DataAdded += (s, e) => { var r = st.Verbose[e.Index]; _records.Add(new MxcRecord(MxcRecordKind.Verbose, r, Stage(r.InvocationInfo))); };
        st.Debug.DataAdded += (s, e) => { var r = st.Debug[e.Index]; _records.Add(new MxcRecord(MxcRecordKind.Debug, r, Stage(r.InvocationInfo))); };
        // The engine gives an information record no invocation, so the double finds the stage by the command that emits one.
        var talker = stages.ToList().FindIndex(x => x.Command == "Write-WidgetStreams");
        st.Information.DataAdded += (s, e) => _records.Add(new MxcRecord(MxcRecordKind.Information, st.Information[e.Index], talker));
        st.Progress.DataAdded += (s, e) => _records.Add(new MxcRecord(MxcRecordKind.Progress, st.Progress[e.Index]));
        if (!expectsInput) _input.Complete();
        _ps.InvocationStateChanged += (s, e) =>
        {
            if (e.InvocationStateInfo.State is not (PSInvocationState.Completed or PSInvocationState.Failed or PSInvocationState.Stopped)) return;
            LastExitCode = _runspace.SessionStateProxy.GetVariable("LASTEXITCODE") as int?;
            Succeeded = _session.Status switch
            {
                "True" => true, "False" => false,
                "Real" => !_ps.Streams.Error.Any(r => r.FullyQualifiedErrorId.StartsWith("Hard", StringComparison.Ordinal)), _ => null,
            };
            object failure = null;
            if (e.InvocationStateInfo.Reason is { } x)
            {
                var er = (x as IContainsErrorRecord)?.ErrorRecord ?? new ErrorRecord(x, "Unknown", ErrorCategory.NotSpecified, null);
                failure = new MxcTerminatingException(er, x is CmdletInvocationException, Stage(er.InvocationInfo));
            }
            _records.Add(new MxcRecord(MxcRecordKind.Completed, failure)); _done.Set();
        };
        _ps.BeginInvoke(expectsInput ? _input : new PSDataCollection<object>(Array.Empty<object>()), output);
    }
    // The engine copies a record's invocation without its pipeline position, so the command name identifies the stage.
    int Stage(InvocationInfo i) => i?.MyCommand == null ? -1 : _names.IndexOf(i.MyCommand.Name);
    public void WriteInput(object value) { var v = _session.Cross(value); if (_input.IsOpen) _input.Add(v); }
    public void CompleteInput() => _input.Complete();
    public bool TryRead(out MxcRecord record, int timeout) => _records.TryTake(out record, timeout);
    // Stopping while a nested command is just ending can lose the stop or crash the process in PowerShell 7.7.1. So a
    // finite pipeline may finish, and only an endless one, which has no nested commands, is stopped.
    public void Stop() { Stopped = true; _input.Complete(); if (!_done.Wait(250)) _ps.BeginStop(null, null); }
    public void Dispose()
    {
        if (Disposed) return; Disposed = true;
        if (_done.Wait(5000)) { _ps.Dispose(); _session.Return(_runspace); }
    }
}

/// <summary>Passes everything on to a real session and notes what was sent, as "A|B|C".</summary>
public sealed class SpySession : IMxcSession
{
    readonly IMxcSession _real;
    public SpySession(IMxcSession real) => _real = real;
    public ConcurrentQueue<string> Sent { get; } = new();
    public string Id => _real.Id;
    public string Name => _real.Name;
    public MxcPolicy Policy => _real.Policy;
    public MxcSessionOptions Options => _real.Options;
    public MxcSessionState State => _real.State;
    public int? ProcessId => _real.ProcessId;
    public void EnsureStarted() => _real.EnsureStarted();
    public void AddModule(string path, IReadOnlyList<MxcComputedMember> computed = null) => _real.AddModule(path, computed);
    public void RemoveModule(string path) => _real.RemoveModule(path);
    public string GetModuleMetadataJson(string path) => _real.GetModuleMetadataJson(path);
    public string GetDynamicParametersJson(string path, string command, IReadOnlyList<MxcParameter> bound) => _real.GetDynamicParametersJson(path, command, bound);
    public string CompleteArgumentJson(string path, string command, string parameter, string word, IReadOnlyList<MxcParameter> bound) => _real.CompleteArgumentJson(path, command, parameter, word, bound);
    public IMxcInvocation Invoke(IReadOnlyList<MxcStage> stages, MxcInvocationContext context)
    {
        Sent.Enqueue(string.Join("|", stages.Select(s => s.Command)));
        return new SpyInvocation(this, _real.Invoke(stages, context));
    }
    int _crossings;
    /// <summary>Objects that crossed the boundary, in either direction.</summary>
    public int Crossings => _crossings;
    public void Reset() { Sent.Clear(); _crossings = 0; }
    public void Dispose() => _real.Dispose();

    sealed class SpyInvocation : IMxcInvocation
    {
        readonly SpySession _spy; readonly IMxcInvocation _real;
        internal SpyInvocation(SpySession spy, IMxcInvocation real) { _spy = spy; _real = real; }
        public void WriteInput(object value) { Interlocked.Increment(ref _spy._crossings); _real.WriteInput(value); }
        public void CompleteInput() => _real.CompleteInput();
        public bool TryRead(out MxcRecord record, int timeout)
        {
            var read = _real.TryRead(out record, timeout);
            if (read && record.Kind == MxcRecordKind.Output) Interlocked.Increment(ref _spy._crossings);
            return read;
        }
        public void Stop() => _real.Stop();
        public int? LastExitCode => _real.LastExitCode;
        public bool? Succeeded => _real.Succeeded;
        public void Dispose() => _real.Dispose();
    }
}
