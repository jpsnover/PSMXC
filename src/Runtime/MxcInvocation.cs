using System.Management.Automation;
using Microsoft.PowerShell.Mxc.Wire;

namespace Microsoft.PowerShell.Mxc.Runtime;

/// <summary>The host's side of one contained pipeline: a queue the session fills and the caller empties.</summary>
internal sealed class MxcInvocation : IMxcInvocation
{
    /// <summary>
    /// How often one invocation may get room for records nobody has read. That happens only while the caller waits for
    /// another invocation that needs this one to go on. Past it, the invocation fails instead of filling memory.
    /// </summary>
    internal const int MaxExtensions = 1000;
    private static readonly TimeSpan s_handOver = TimeSpan.FromMilliseconds(50);

    private readonly MxcSession _session;
    private readonly Queue<(MxcRecord Record, bool Counted, long Bytes)> _records = new();
    private int _room = Framing.Window;     // records the container may still send
    private int _read;                      // records read since it was last given room
    private int _extensions;
    private long _unread;                   // bytes nobody has read
    private bool _roomAsked;                // the container waits until fewer are
    private bool _wroteSinceAsked;
    private bool _inputDone;

    internal MxcInvocation(MxcSession session, int id, LabelledHost? host) { _session = session; Id = id; Host = host; }

    internal int Id { get; }
    internal LabelledHost? Host { get; }
    internal MxcInvocationContext? Context { get; init; }
    internal bool Stopping { get; private set; }
    internal long StopRequested { get; private set; }
    internal bool Discarded { get; private set; }
    /// <summary>Nobody asked for it or waits for it, so it does not keep others from being interrupted.</summary>
    internal bool Background { get; init; }
    /// <summary>Completed was received or made up.</summary>
    internal bool Ended { get; private set; }
    internal (bool StatementOnly, int Stage)? PendingFailure { get; set; }
    internal MxcTerminatingException? Failure { get; set; }
    internal string? Answer { get; set; }
    public int? LastExitCode { get; internal set; }
    public bool? Succeeded { get; internal set; }

    // A call another invocation's caller may have to run, because this one's caller is not reading.
    private long _callWaitingSince;
    private MxcRecord? _call;

    public void WriteInput(object? value)
    {
        if (Ended || Stopping) return;
        Interlocked.Increment(ref _unmarked);
        _session.Send(_session.Header("input", Id), new[] { value });
    }

    // Inputs the container has not yet said to be done with, when it was asked to.
    private int _unmarked;
    internal bool MarkOne() => Context is { ExpectsInput: true, MarkInput: true } && Interlocked.Decrement(ref _unmarked) >= 0;

    public void CompleteInput()
    {
        if (_inputDone) return;
        _inputDone = true;
        if (!Ended && !Stopping) _session.Send(_session.Header("end", Id));
    }

    /// <summary>Called with the session's gate held.</summary>
    /// <returns>False when the container sent more than it was allowed to.</returns>
    /// <param name="bytes">What it took to receive the record.</param>
    internal bool Add(MxcRecord record, bool counted, long bytes = 0)
    {
        if (counted && !Ended && --_room < 0) return false;
        _wroteSinceAsked = true;
        var call = record.Kind == MxcRecordKind.HostCall && !counted;
        if (Ended || Discarded || call) _session.WasRead(bytes);
        if (Ended || Discarded) return true;
        if (call) { _call = record; _callWaitingSince = Environment.TickCount64; }
        else { _records.Enqueue((record, counted, bytes)); _unread += bytes; }
        Monitor.PulseAll(_session.Gate);
        return true;
    }

    internal void End(Exception? failure)
    {
        if (Ended) return;
        if (failure is not null && failure is not MxcTerminatingException) _call = null;
        Add(new MxcRecord(MxcRecordKind.Completed, failure), counted: false);
        Ended = true;
        Monitor.PulseAll(_session.Gate);
    }

    private Exception? _end;
    private bool _ending;

    /// <summary>
    /// Completed comes after <paramref name="last"/>, which the caller runs on its own thread like a call to the host.
    /// </summary>
    internal void EndAfter(Func<IEnumerable<MxcRecord>> last, Exception? failure)
    {
        if (Ended) return;
        _end = failure;
        _ending = true;
        var action = () =>
        {
            lock (_session.Gate) if (Ended) return;
            var records = Array.Empty<MxcRecord>();
            try { records = last().ToArray(); }
            finally
            {
                lock (_session.Gate)
                {
                    foreach (var r in records) Add(r, counted: false);
                    End(_end);
                }
            }
        };
        _records.Enqueue((new MxcRecord(MxcRecordKind.HostCall, action, 0), false, 0));
        Monitor.PulseAll(_session.Gate);
    }

    /// <summary>The container needs room now, though nobody has read. Null when it has had too much already.</summary>
    internal int? Extend()
    {
        if (++_extensions > MaxExtensions) return null;
        _roomAsked = false;
        _room += Framing.Window;
        return Framing.Window;
    }

    /// <summary>
    /// The container asks whether it may write more bytes. True when it may; false when it is told once the caller has
    /// read. Null when it asks again and again without writing, each time for an answer that this side has to keep.
    /// </summary>
    internal bool? AskRoom()
    {
        if (!_wroteSinceAsked && ++_extensions > MaxExtensions) return null;
        _wroteSinceAsked = false;
        _roomAsked = _unread > MxcSession.MaxUnreadPerInvocation;
        return !_roomAsked;
    }

    public bool TryRead(out MxcRecord? record, int millisecondsTimeout)
    {
        var deadline = millisecondsTimeout < 0 ? long.MaxValue : Environment.TickCount64 + millisecondsTimeout;
        var credit = 0;
        var room = false;
        record = null;
        lock (_session.Gate)
        {
            while (true)
            {
                if (_records.TryDequeue(out var next))
                {
                    record = next.Record;
                    _session.WasRead(next.Bytes);
                    _unread -= next.Bytes;
                    if (_roomAsked && _unread <= MxcSession.MaxUnreadPerInvocation) { _roomAsked = false; room = !Ended; }
                    Host?.NoteOutput(record);
                    if (next.Counted && ++_read >= Framing.Window / 2 && !Ended) { credit = _read; _room += _read; _read = 0; }
                    break;
                }
                // Asked after everything it wrote before was read, so a prompt never overtakes output.
                if (_call is not null) { record = _call; _call = null; break; }

                var now = Environment.TickCount64;
                var wait = deadline - now;
                // Its own caller comes first; it is stuck behind this call if it has not taken it by now.
                if (_session.OldestWaitingCall(this) is { } other)
                {
                    var age = now - other._callWaitingSince;
                    if (age >= s_handOver.TotalMilliseconds) { record = other._call; other._call = null; break; }
                    wait = Math.Min(wait, (long)s_handOver.TotalMilliseconds - age);
                }
                if (now >= deadline) return false;
                Monitor.Wait(_session.Gate, (int)Math.Min(wait, int.MaxValue));
            }
        }
        if (credit > 0 || room) _session.SendCredit(Id, credit, room);
        return true;
    }

    internal bool HasWaitingCall => _call is not null && !Ended;
    internal long CallWaitingSince => _callWaitingSince;

    public void Stop()
    {
        lock (_session.Gate)
        {
            if (Ended || Stopping) return;
            Stopping = true;
            // It is over in the container. A caller that stops may not run anything more.
            if (_ending) { End(_end); return; }
            StopRequested = Environment.TickCount64;
        }
        _session.StopInvocation(this);
    }

    public void Dispose()
    {
        Stop();
        lock (_session.Gate) { Discarded = true; _session.WasRead(_unread); _unread = 0; _records.Clear(); _call = null; }
    }
}
