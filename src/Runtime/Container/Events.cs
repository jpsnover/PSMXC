using System.Management.Automation;
using System.Text.Json.Nodes;
using Microsoft.PowerShell.Mxc.Wire;

namespace Microsoft.PowerShell.Mxc.Container;

// Events that a module raises and does not handle itself go to the caller's event queue, as they would without a
// container. They keep their place among the module's records. One raised while nothing runs goes with the next call.
internal sealed partial class Server
{
    private const int MaxEvents = 1000;
    private const int MaxKeptEvents = 10000;
    private readonly Queue<PSEventArgs> _events = new();    // under its own lock: timers raise events on any thread
    private int _lostEvents;

    /// <summary>
    /// Whether the module has left the event in its queue. It stays there after it was sent, because the module may still
    /// wait for it, but not for ever: nobody else can empty this queue.
    /// </summary>
    private bool IsWaiting(PSEventArgs e)
    {
        var received = _runspace.Events.ReceivedEvents;
        lock (received.SyncRoot)
        {
            var found = false;
            for (var i = received.Count - 1; i >= 0 && !found; i--) found = ReferenceEquals(received[i], e);
            while (received.Count > MaxKeptEvents) received.RemoveAt(0);
            return found;
        }
    }

    private void WatchEvents() => _runspace.Events.ReceivedEvents.PSEventReceived += (_, e) =>
    {
        if (e.SourceIdentifier.StartsWith("PowerShell.", StringComparison.OrdinalIgnoreCase)) return;   // the engine's own, about this process
        lock (_events)
        {
            if (_events.Count == MaxEvents) { _events.Dequeue(); _lostEvents++; }
            _events.Enqueue(e);
        }
    };

    private void SendEvents(Operation o)
    {
        while (true)
        {
            PSEventArgs? e;
            int lost;
            lock (_events)
            {
                if (!_events.TryDequeue(out e)) return;
                (lost, _lostEvents) = (_lostEvents, 0);
            }
            if (lost > 0) Warn($"{lost} events were lost, because more than {MaxEvents} were raised while the module had nothing to write.");
            if (!IsWaiting(e)) continue;
            var undo = new Stack<Action>();
            try
            {
                var payload = new[] { e.Sender, e.MessageData }.Concat(e.SourceArgs ?? Array.Empty<object>()).Select(v => v is null ? null : Sendable(v, undo)).ToArray();
                if (payload.Length > Framing.MaxPayload) throw new PSArgumentException($"it has {payload.Length - 2} arguments, and at most {Framing.MaxPayload - 2} can be sent. Raise it with one array as its MessageData");
                TakeCredit(o);
                Send(new JsonObject { ["k"] = "event", ["i"] = o.Id, ["s"] = o.Stage, ["source"] = e.SourceIdentifier }, payload);
            }
            catch (Exception x) when (x is not PipelineStoppedException) { Warn($"The event '{e.SourceIdentifier}' could not be sent to the host, which therefore does not see it: {x.Message}"); }
            finally { while (undo.TryPop(out var step)) step(); }
        }

        void Warn(string text) { TakeCredit(o); EmitTo(o, "W", text); }
    }

    /// <summary>
    /// Throws now if the value cannot be serialized. Found out only while the message is being written, that would leave
    /// half a message and end the session.
    /// </summary>
    private static object Sendable(object value, Stack<Action> undo)
    {
        if (Snapshot.IsConstant(value)) return value;
        var sent = Snapshot.Of(PSObject.AsPSObject(value), undo);
        _ = PSSerializer.Serialize(sent, 1);
        return sent;
    }
}
