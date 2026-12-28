using System.Collections.Concurrent;
using System.Text;

namespace Microsoft.PowerShell.Mxc.Runtime;

/// <summary>The contained server a connection talks to, and the end of its stderr for error messages.</summary>
internal sealed class MxcServerProcess
{
    private const int ErrorTailSize = 4096;
    private readonly object _lock = new();
    private readonly StringBuilder _errorTail = new();
    private Task? _errorReader;

    internal MxcServerProcess(MxcLaunchRequest request) => Request = HostExecutionPolicy.Fill(request);

    internal MxcLaunchRequest Request { get; }
    internal IMxcProcess? Process { get; private set; }

    /// <summary>What <see cref="ContainerList"/> shows it as.</summary>
    internal string Kind { get; init; } = ContainerList.Remoting;
    internal void Describe(string kind) { if (Process is { } process) ContainerList.Describe(process, kind); }

    /// <summary>Why the host ended the container itself; it takes the place of any other reason.</summary>
    internal MxcException? Violation { get; set; }

    /// <summary>
    /// What a session may hold that nobody has read, in bytes as received. Null when the engine hands records straight
    /// to its caller, as in ordinary remoting.
    /// </summary>
    internal long? MaxUnread { get; init; }
    private long _received, _read;
    private readonly ConcurrentQueue<long> _sizes = new();
    private object? _watched;       // a boxed Guid
    private int _controls, _states;

    /// <summary>The pipeline whose output and errors count as unread until <see cref="Read"/> is told of them.</summary>
    internal void Watch(Guid pipeline)
    {
        Volatile.Write(ref _watched, pipeline);
        Volatile.Write(ref _states, 0);
        while (_sizes.TryDequeue(out var size)) Read(size);     // left by the one before
    }

    /// <summary>The bytes of the next object of the watched pipeline. The engine hands them on in the order they came.</summary>
    internal long NextSize() => _sizes.TryDequeue(out var size) ? size : 0;

    /// <summary>
    /// Refuses what a session's own server never sends. The engine would keep some of it where nobody reads it, such as
    /// warnings and events, or answer it. Ordinary remoting may use all of the protocol.
    /// </summary>
    internal void Completed(string stream, uint type, Guid pipeline, long bytes)
    {
        // What is not output counts as read at once, so its number and size have a limit of their own.
        const int maxControls = 100;
        const long maxControlSize = 1 << 20;
        if (MaxUnread is null) { Read(bytes); return; }
        if (type is not (0x41004 or 0x41005) && bytes > maxControlSize) throw ContainerFault.Protocol($"The container sent a message about its state of more than {maxControlSize >> 20} MB ({bytes} bytes).");
        switch (type)
        {
            // Session capability, encrypted session key, request for the public key; state, private data and initial data of the runspace.
            case 0x10002 or 0x10006 or 0x10007 or 0x21005 or 0x21009 or 0x2100B when IsFrom(Guid.Empty):
                if (++_controls > maxControls) throw ContainerFault.Protocol($"The container sent too many messages about its session (more than {maxControls}).");
                Read(bytes);
                break;
            case 0x41006 when IsFrom(pipeline):     // state of a pipeline
                if (Interlocked.Increment(ref _states) > maxControls) throw ContainerFault.Protocol($"The container sent too many messages about its pipelines (more than {maxControls}).");
                Read(bytes);
                break;
            // Output and errors. The engine goes by the pipeline and not by the stream, and it keeps no order among streams.
            case 0x41004 or 0x41005 when IsFrom(pipeline):
                if (Volatile.Read(ref _watched) is not Guid watched) break;     // while the server is loaded, which writes nothing: counts for good
                if (watched == pipeline) _sizes.Enqueue(bytes); else Read(bytes);       // of one that is over, and is dropped
                break;
            default: throw ContainerFault.Protocol($"The container sent a message that a session does not use (type 0x{type:X5}).");
        }

        bool IsFrom(Guid id) => stream.EndsWith($"'{id}'", StringComparison.Ordinal);
    }

    internal void Read(long bytes) => Interlocked.Add(ref _read, bytes);
    internal void Receive(long bytes)
    {
        if (Interlocked.Add(ref _received, bytes) - Interlocked.Read(ref _read) > MaxUnread)
            throw ContainerFault.TooLarge($"A contained command wrote more than {MaxUnread >> 20} MB that nobody had read yet.");
    }

    internal IMxcProcess Start()
    {
        lock (_lock)
        {
            if (Process is not null) return Process;
            if (Request.InheritConsole)
                throw new MxcException("MxcInheritConsoleNotSupported",
                    $"The contained PowerShell session under policy '{Request.Policy}' was not started: it cannot inherit the console, because its pipes carry the remoting protocol. " +
                    "Set InheritConsole to false in the launch request.", null, Request.Policy);
            var launcher = MxcServices.Get<IMxcLauncher>();
            Process = launcher is MxcLauncher own ? own.StartServer(Request) : launcher.Start(Request);
            Describe(Kind);
            var stderr = Process.StandardError!;
            _errorReader = Task.Factory.StartNew(() => ReadErrors(stderr), CancellationToken.None, TaskCreationOptions.LongRunning, TaskScheduler.Default);
            return Process;
        }
    }

    // Always drained, or a chatty container would block on a full pipe.
    private void ReadErrors(Stream stream)
    {
        try
        {
            using var reader = new StreamReader(stream, Encoding.UTF8);
            var buffer = new char[1024];
            for (int n; (n = reader.Read(buffer, 0, buffer.Length)) > 0;)
                lock (_errorTail)
                {
                    _errorTail.Append(buffer, 0, n);
                    if (_errorTail.Length > ErrorTailSize) _errorTail.Remove(0, _errorTail.Length - ErrorTailSize);
                }
        }
        catch (Exception) { /* The MXC SDK has error types of its own. Whatever it is, the stream is over. */ }
    }

    /// <summary>Why the server went away, in words fit for an error message.</summary>
    internal string DescribeExit()
    {
        if (Violation is { } violation) return $"The container for MXC policy '{Request.Policy}' was ended: {violation.Message}";
        var code = "";
        try
        {
            if (Process is { } p && p.WaitForExitAsync().Wait(2000)) code = $" (exit code {p.WaitForExitAsync().Result})";
            _errorReader?.Wait(500);
        }
        catch (AggregateException e) { code = $" (MXC cannot say how: {ContainerFault.Clause(e.InnerException?.Message ?? e.Message)})"; }
        string tail;
        lock (_errorTail) tail = _errorTail.ToString();
        // Container text, on its way to the console.
        tail = MxcTerminalText.Output(tail).Trim();
        // Last, so that none of it can pass for ours.
        return $"The contained PowerShell server for MXC policy '{Request.Policy}' ended{code}. If a command was running, look in it for what ends the process. If the server was starting: {ContainerFault.CompareStart}" +
            (tail.Length > 0 ? $" It reported: {tail}" : "");
    }
}
