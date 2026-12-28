using System.Collections.Concurrent;
using System.Text;

namespace Microsoft.PowerShell.Mxc;

/// <summary>
/// What a contained command has written and the pipeline has not yet read, with a limit on both: when it is full the
/// readers wait, and so does the command, because nothing takes from its pipes (design D36).
/// </summary>
internal sealed class NativeOutput
{
    // Tests lower these.
    internal static int MaxLineLength { get; set; } = 64 * 1024 * 1024;
    internal static long MaxUnreadBytes { get; set; } = 16 * 1024 * 1024;

    private readonly BlockingCollection<(bool IsError, object Data)> _items = new();
    private readonly object _room = new();
    private long _unread;
    private bool _abandoned;

    public int Count => _items.Count;

    public bool TryTake(out (bool IsError, object Data) item)
    {
        if (!_items.TryTake(out item)) return false;
        Release(item.Data);
        return true;
    }

    /// <summary>Everything still to come, until Complete.</summary>
    public IEnumerable<(bool IsError, object Data)> Remaining()
    {
        foreach (var item in _items.GetConsumingEnumerable())
        {
            Release(item.Data);
            yield return item;
        }
    }

    public void Complete()
    {
        try { _items.CompleteAdding(); }
        catch (ObjectDisposedException) { /* The cmdlet was stopped and disposed of this first: nobody waits for the end. */ }
    }

    /// <summary>Nothing more will be read: readers that wait for room are let go.</summary>
    public void Abandon()
    {
        lock (_room)
        {
            _abandoned = true;
            Monitor.PulseAll(_room);
        }
    }

    public void ReadBytes(Stream stream)
    {
        var buffer = new byte[8192];
        int read;
        while ((read = stream.Read(buffer, 0, buffer.Length)) > 0)
            if (!Add(false, buffer.AsSpan(0, read).ToArray())) return;
    }

    /// <summary>
    /// Splits lines as StreamReader.ReadLine does, handing each on as soon as it is complete, but never holds more of
    /// one than MaxLineLength. Returns false for a longer line.
    /// </summary>
    public bool ReadLines(Stream stream, bool isError, Encoding encoding)
    {
        var decoder = encoding.GetDecoder();
        var bytes = new byte[8192];
        var chars = new char[encoding.GetMaxCharCount(bytes.Length)];
        var line = new StringBuilder();
        var mayHaveMark = encoding.Preamble.Length > 0;
        var afterReturn = false;
        int read;
        do
        {
            read = stream.Read(bytes, 0, bytes.Length);
            ReadOnlySpan<char> rest = chars.AsSpan(0, decoder.GetChars(bytes, 0, read, chars, 0, flush: read == 0));
            if (mayHaveMark && rest.Length > 0)
            {
                if (rest[0] == '\uFEFF') rest = rest[1..];
                mayHaveMark = false;
            }
            while (rest.Length > 0)
            {
                // The second half of a CRLF, which may arrive in the next read.
                if (afterReturn)
                {
                    afterReturn = false;
                    if (rest[0] == '\n') { rest = rest[1..]; continue; }
                }
                var end = rest.IndexOfAny('\r', '\n');
                var part = end < 0 ? rest : rest[..end];
                if ((long)line.Length + part.Length > MaxLineLength) return false;
                line.Append(part);
                if (end < 0) break;
                afterReturn = rest[end] == '\r';
                if (!Add(isError, line.ToString())) return true;
                line.Clear();
                rest = rest[(end + 1)..];
            }
        } while (read > 0);
        if (line.Length > 0) Add(isError, line.ToString());
        return true;
    }

    // Memory held rather than bytes written, so that a flood of empty lines counts too.
    private static long Size(object data) => 128 + (data is string line ? 2L * line.Length : ((byte[])data).Length);

    private bool Add(bool isError, object data)
    {
        var size = Size(data);
        lock (_room)
        {
            // One item larger than the whole limit still passes when nothing else waits.
            while (!_abandoned && _unread > 0 && _unread + size > MaxUnreadBytes) Monitor.Wait(_room);
            if (_abandoned) return false;
            _unread += size;
        }
        try { _items.Add((isError, data)); return true; }
        catch (InvalidOperationException) { return false; } // Stopped.
    }

    private void Release(object data)
    {
        lock (_room)
        {
            _unread -= Size(data);
            Monitor.PulseAll(_room);
        }
    }
}
