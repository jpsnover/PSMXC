using System.Management.Automation;
using System.Management.Automation.Runspaces;
using System.Runtime.CompilerServices;
using Microsoft.PowerShell.Mxc.Wire;

namespace Microsoft.PowerShell.Mxc.Runtime;

/// <summary>
/// Raises a contained module's events in the caller's runspace. The user's own handlers run on them, so a container may
/// not raise what those rightly take for something else: the engine's events, and those of an object on this machine.
/// </summary>
internal sealed class HostEvents
{
    private const int MaxName = 1000;
    /// <summary>What a session may leave in the event queue of one of the caller's runspaces.</summary>
    internal static int MaxWaiting { get; set; } = 10000;
    internal static long MaxWaitingBytes { get; set; } = 64L << 20;

    private const int MaxWarnings = 100;

    private sealed class Queue
    {
        internal readonly List<(WeakReference<PSEventArgs> Event, long Bytes)> Waiting = new();
        internal long Bytes;
    }

    private readonly ConditionalWeakTable<PSEventManager, Queue> _queues = new();
    private readonly HashSet<string> _warned = new();

    /// <returns>Null when no container may raise it.</returns>
    internal Action? Bind(MxcInvocation invocation, Message m, long bytes)
    {
        var name = m.Text("source");
        if (string.IsNullOrWhiteSpace(name) || name.Length > MaxName || name.Any(char.IsControl) || name.StartsWith("PowerShell.", StringComparison.OrdinalIgnoreCase)) return null;
        if (m.Payload.Length < 2) throw new FormatException($"an event with {m.Payload.Length} of the 2 parts it needs");
        return () =>
        {
            // The caller's: this runs on its pipeline thread.
            if (Runspace.DefaultRunspace?.Events is not { } events) return;
            var queue = _queues.GetOrCreateValue(events);
            string? refused = null;
            lock (_warned)
            {
                if (events.GetEventSubscribers(name).Any(static s => s.SourceObject is not null))
                    refused = $"The contained module raised an event named '{name}', which is the name of a subscription to an object of this session. The event was dropped.";
                else if (!HasRoom(events, queue, bytes))
                    refused = "Events of the contained module were dropped, because too many are waiting in the event queue. Remove-Event makes room.";
                if (refused is not null && (_warned.Count == MaxWarnings || !_warned.Add(refused))) return;
            }
            if (refused is not null) { invocation.Host?.UI?.WriteWarningLine(refused); return; }
            // As New-Event raises them.
            var raised = events.GenerateEvent(name, m.Payload[0], m.Payload[2..]!, m.Payload[1] is { } data ? PSObject.AsPSObject(data) : null!, true, false);
            lock (_warned) { queue.Waiting.Add((new(raised), bytes)); queue.Bytes += bytes; }
        };
    }

    private static bool HasRoom(PSEventManager events, Queue queue, long bytes)
    {
        bool Fits() => queue.Waiting.Count < MaxWaiting && (queue.Bytes + bytes <= MaxWaitingBytes || queue.Waiting.Count == 0);
        if (Fits()) return true;
        HashSet<PSEventArgs> there;
        lock (events.ReceivedEvents.SyncRoot) there = new(events.ReceivedEvents, ReferenceEqualityComparer.Instance);
        queue.Waiting.RemoveAll(w => !w.Event.TryGetTarget(out var e) || !there.Contains(e));
        queue.Bytes = queue.Waiting.Sum(static w => w.Bytes);
        return Fits();
    }
}
