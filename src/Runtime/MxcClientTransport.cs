using System.Collections.Concurrent;
using System.Management.Automation.Internal;
using System.Management.Automation.Remoting;
using System.Management.Automation.Remoting.Client;
using System.Text;

namespace Microsoft.PowerShell.Mxc.Runtime;

/// <summary>
/// PSRP over the contained process's pipes. The peer is hostile: nothing it sends, and no silence from it, may block
/// the host for good, and only well-formed packets reach the engine.
/// </summary>
internal sealed class MxcClientTransport : ClientSessionTransportManagerBase
{
    /// <summary>How long a server may take to acknowledge a close before its container is killed.</summary>
    private static readonly TimeSpan CloseGrace = TimeSpan.FromSeconds(5);

    private readonly MxcServerProcess _server;
    private LineWriter? _writer;
    private Timer? _closeTimer;
    private volatile bool _closing;

    internal MxcClientTransport(MxcServerProcess server, Guid runspaceId, PSRemotingCryptoHelper cryptoHelper)
        : base(runspaceId, cryptoHelper) => _server = server;

    public override void CreateAsync()
    {
        var process = _server.Start();
        _writer = new LineWriter(process.StandardInput!, process.Kill);
        SetMessageWriter(_writer);
        new Thread(() => ReadLoop(process)) { IsBackground = true, Name = "MXC PSRP reader" }.Start();
        SendOneItem();
    }

    private void ReadLoop(IMxcProcess process)
    {
        try
        {
            var reader = new PacketReader(process.StandardOutput!);
            var limit = new ReceiveLimit(ReceiveLimit.MaxObject, _server.Receive, _server.Completed);
            // A session's own server sends its records in another way, which checks them (HostCalls).
            var records = _server.MaxUnread is null ? new RecordFilter() : null;
            while (reader.ReadPacket() is { } packet)
            {
                if (!limit.Accept(packet)) continue;
                if (packet.StartsWith("<CloseAck", StringComparison.Ordinal) && packet.Contains(Guid.Empty.ToString(), StringComparison.Ordinal))
                {
                    if (!_closing) continue; // Unasked for, so not an acknowledgement.
                    break;
                }
                _writer!.Answered(packet);
                if (records is null) HandleOutputDataReceived(packet);
                else foreach (var checkedPacket in records.Pass(packet)) HandleOutputDataReceived(checkedPacket);
            }
        }
        catch (MxcException e) { _server.Violation = e; }
        catch (Exception) { /* This thread has no caller: an error that got away would end the user's PowerShell. What follows reports the end. */ }

        // The container is gone before the engine hears about it.
        var reason = _closing ? null : _server.DescribeExit();
        process.Dispose();
        if (!_closing && reason is not null)
            RaiseErrorHandler(new TransportErrorOccuredEventArgs(new PSRemotingTransportException(reason), TransportMethodEnum.ReceiveShellOutputEx));
        // The engine waits for an answer to every close and stop it sends, for commands as well as the session. Without
        // them the runspace would stay in Closing, and the host process could not exit.
        _writer!.AnswerForServer(HandleOutputDataReceived);
    }

    public override void CloseAsync()
    {
        _closing = true;
        base.CloseAsync();
        if (_server.Process is { } process)
            _closeTimer ??= new Timer(_ => process.Kill(), null, CloseGrace, Timeout.InfiniteTimeSpan);
    }

    protected override void CleanupConnection()
    {
        _closeTimer?.Dispose();
        _writer?.Dispose();
        _server.Process?.Dispose();
    }

    protected override void Dispose(bool isDisposing)
    {
        base.Dispose(isDisposing);
        if (isDisposing) CleanupConnection();
    }

    /// <summary>
    /// Writes whole lines from its own thread. The engine writes while holding its session lock, so a container that
    /// stops reading must never block the writer's caller.
    /// </summary>
    private sealed class LineWriter : TextWriter
    {
        private readonly BlockingCollection<string> _lines = new();
        private readonly Stream _stream;
        private readonly Action _failed;
        private readonly HashSet<string> _unanswered = new(StringComparer.Ordinal);
        private Action<string>? _answer;

        internal LineWriter(Stream stream, Action failed)
        {
            _stream = stream;
            _failed = failed;
            new Thread(Pump) { IsBackground = true, Name = "MXC PSRP writer" }.Start();
        }

        public override Encoding Encoding => Encoding.UTF8;
        public override void Write(char value) => throw new NotSupportedException("LineWriter.Write takes no single characters, because it sends whole lines. Call WriteLine.");
        public override void WriteLine(string? value)
        {
            var expected = Answer(value ?? "");
            lock (_unanswered)
            {
                if (_answer is { } answer)
                {
                    if (expected is not null) Reply(answer, expected);
                    return;     // Nobody is there to read anything else.
                }
                if (expected is not null) _unanswered.Add(expected);
            }
            try { _lines.Add(value + "\n"); }
            catch (InvalidOperationException) { /* Closed meanwhile, so nobody reads it. */ }
        }

        /// <summary>The packet that answers a close or a stop, as the engine's own server writes it; null for other packets.</summary>
        private static string? Answer(string packet)
        {
            var (start, end) = (packet.IndexOf('\''), packet.LastIndexOf('\''));
            if (end <= start) return null;
            var id = packet[(start + 1)..end];
            return packet.StartsWith("<Close ", StringComparison.Ordinal) ? $"<CloseAck PSGuid='{id}' />"
                : packet.StartsWith("<Signal ", StringComparison.Ordinal) ? $"<SignalAck PSGuid='{id}' />" : null;
        }

        internal void Answered(string packet) { lock (_unanswered) _unanswered.Remove(packet.TrimEnd()); }

        /// <summary>From now on every close and stop is answered here, including those already sent.</summary>
        internal void AnswerForServer(Action<string> answer)
        {
            lock (_unanswered)
            {
                _answer = answer;
                // Commands before the session (the all-zero id), which ends everything.
                foreach (var packet in _unanswered.OrderBy(static p => p.Contains(Guid.Empty.ToString(), StringComparison.Ordinal))) Reply(answer, packet);
                _unanswered.Clear();
            }
        }

        // One after another, and never on the caller's thread, which may hold the engine's locks.
        private Task _replies = Task.CompletedTask;
        private void Reply(Action<string> answer, string packet) =>
            _replies = _replies.ContinueWith(_ => answer(packet), CancellationToken.None, TaskContinuationOptions.None, TaskScheduler.Default);

        private void Pump()
        {
            try
            {
                foreach (var line in _lines.GetConsumingEnumerable())
                {
                    _stream.Write(Encoding.UTF8.GetBytes(line));
                    _stream.Flush();
                }
            }
            catch (Exception)
            {
                // The MXC SDK has error types of its own. A server that cannot be written to is of no use; the reader reports its end.
                try { _failed(); }
                catch (Exception) { /* This thread has no caller either. A container that could not be ended is still in Get-MxcContainer. */ }
            }
        }

        protected override void Dispose(bool disposing)
        {
            try { _lines.CompleteAdding(); }
            catch (ObjectDisposedException) { /* Disposed before. */ }
            base.Dispose(disposing);
        }
    }
}
