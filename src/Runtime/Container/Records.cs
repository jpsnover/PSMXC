using System.Management.Automation;
using System.Text.Json.Nodes;
using Microsoft.PowerShell.Mxc.Wire;

namespace Microsoft.PowerShell.Mxc.Container;

// Every stream but output, and calls to the host. The engine raises DataAdded on the module's thread, inside the call
// that wrote the record, so the running stage is the one that wrote it.
internal sealed partial class Server
{
    private readonly Dictionary<int, Message> _replies = new();
    private int _calls;
    private bool _echo;     // the engine is about to repeat a Write-Host record to the host interface

    private void Forward(PSDataStreams streams)
    {
        streams.Error.DataAdded += (_, _) => { foreach (var r in streams.Error.ReadAll()) EmitError(r); };
        streams.Warning.DataAdded += (_, _) => { foreach (var r in streams.Warning.ReadAll()) EmitText("W", r.Message); };
        streams.Verbose.DataAdded += (_, _) => { foreach (var r in streams.Verbose.ReadAll()) EmitText("V", r.Message); };
        streams.Debug.DataAdded += (_, _) => { foreach (var r in streams.Debug.ReadAll()) EmitText("D", r.Message); };
        streams.Information.DataAdded += (_, _) => { foreach (var r in streams.Information.ReadAll()) EmitInformation(r); };
        streams.Progress.DataAdded += (_, _) => { foreach (var r in streams.Progress.ReadAll()) EmitProgress(r); };
    }

    /// <summary>The invocation a record belongs to, or null when nobody is to see it.</summary>
    private Operation? Writer()
    {
        if (_current is not { IsQuery: false } o) return null;
        SendEvents(o);
        TakeCredit(o);
        return o;
    }

    private void EmitError(ErrorRecord record)
    {
        if (Writer() is not { } o) return;
        Aim(o);
        Post(new Outgoing { Error = record }, wait: true);
    }

    private void EmitText(string stream, string? message)
    {
        if (Writer() is { } o) EmitTo(o, stream, message);
    }

    private void EmitTo(Operation o, string stream, string? message) =>
        Send(new JsonObject { ["k"] = "text", ["i"] = o.Id, ["s"] = o.Stage, ["t"] = stream, ["m"] = message ?? "" });

    private void EmitProgress(ProgressRecord r)
    {
        if (Writer() is not { } o) return;
        Send(new JsonObject
        {
            ["k"] = "progress", ["i"] = o.Id, ["s"] = o.Stage, ["id"] = r.ActivityId, ["parent"] = r.ParentActivityId, ["activity"] = r.Activity,
            ["status"] = r.StatusDescription, ["operation"] = r.CurrentOperation, ["percent"] = r.PercentComplete, ["seconds"] = r.SecondsRemaining,
            ["completed"] = r.RecordType == ProgressRecordType.Completed,
        });
    }

    private void EmitInformation(InformationRecord r)
    {
        _echo = r.Tags.Contains("PSHOST") && !r.Tags.Contains("FORWARDED");
        if (Writer() is not { } o) return;
        var header = new JsonObject
        {
            ["k"] = "information", ["i"] = o.Id, ["s"] = o.Stage, ["source"] = r.Source,
            ["tags"] = new JsonArray(r.Tags.Select(static t => (JsonNode?)t).ToArray()),
        };
        var data = r.MessageData is PSObject p ? p.BaseObject : r.MessageData;
        if (data is HostInformationMessage h)
        {
            header["host"] = new JsonObject
            {
                ["m"] = h.Message, ["nn"] = h.NoNewLine, ["fg"] = h.ForegroundColor?.ToString(), ["bg"] = h.BackgroundColor?.ToString(),
            };
            Send(header);
        }
        else
        {
            var undo = new Stack<Action>();
            try { Send(header, r.MessageData is null ? null : Snapshot.Of(PSObject.AsPSObject(r.MessageData), undo)); }
            finally { while (undo.TryPop(out var step)) step(); }
        }
    }

    /// <summary>
    /// True for the interface call with which the engine shows a Write-Host record that was just sent. Passing both on
    /// would print the text twice.
    /// </summary>
    internal bool IsEcho()
    {
        if (!_echo || Thread.CurrentThread != _thread) return false;
        _echo = false;
        return true;
    }

    /// <summary>Tells the host something that needs no answer.</summary>
    internal void Tell(string method, params JsonNode?[] arguments)
    {
        var header = new JsonObject { ["k"] = "call", ["m"] = method, ["a"] = new JsonArray(arguments) };
        if (Thread.CurrentThread != _thread)
        {
            // Shown once the module's own thread next has something to send or waits.
            if (_current is not { IsQuery: false } busy) return;
            header["i"] = busy.Id;
        }
        else if (Writer() is { } o) { header["i"] = o.Id; header["s"] = o.Stage; }
        else return;
        header["counted"] = Thread.CurrentThread == _thread;
        Send(header);
    }

    /// <summary>Asks the host, and lets other invocations run until it answers.</summary>
    internal Message Ask(string method, params JsonNode?[] arguments)
    {
        if (Thread.CurrentThread != _thread) throw new PSNotSupportedException($"A contained module can call the host's {method} only from its own thread, not from thread {Environment.CurrentManagedThreadId}. Ask before you start the thread, and hand it the answer.");
        if (_current is not { IsQuery: false } o) throw new PSNotSupportedException($"A contained module cannot call the host's {method} while it loads or answers a question about its parameters, because no command waits for the answer. Ask from within a command.");
        var n = ++_calls;
        Send(new JsonObject { ["k"] = "call", ["i"] = o.Id, ["s"] = o.Stage, ["n"] = n, ["m"] = method, ["a"] = new JsonArray(arguments) });
        PumpUntil(() => _replies.ContainsKey(n) || o.Stopping, null);
        if (!_replies.Remove(n, out var reply)) throw new PipelineStoppedException();
        return reply.Text("error") is { } error ? throw new System.Management.Automation.Host.HostException(error) : reply;
    }
}
