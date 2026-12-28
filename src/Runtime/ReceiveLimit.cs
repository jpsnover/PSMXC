using System.Buffers;
using System.Buffers.Binary;
using System.Text.RegularExpressions;

namespace Microsoft.PowerShell.Mxc.Runtime;

/// <summary>
/// Counts what the engine holds of objects that have not arrived completely. A remoting object comes in fragments, and
/// the engine keeps them until the last one, so a container could fill the host's memory with an object that never ends.
/// Packets and fragments are let through only as the engine's own sender writes them: its receiver takes more than that,
/// and what it reads differently from this class would not be counted or checked.
/// </summary>
internal sealed partial class ReceiveLimit
{
    /// <summary>The same as PowerShell's default for ordinary remoting.</summary>
    internal static long MaxObject { get; set; } = 200L << 20;
    private const int HeaderSize = 21;      // object id 8, fragment id 8, flags 1, length 4
    private const int First = 1, End = 2;   // flags
    private const int MaxStreams = 1000;
    private const int StartSize = 40;       // whom it is for 4, type of message 4, runspace 16, pipeline 16

    private sealed class Partial
    {
        internal bool Open;             // a message has begun, and its last fragment has not come
        internal long ObjectId, FragmentId;
        internal readonly byte[] Header = new byte[HeaderSize];
        internal int HeaderBytes;
        internal int Left;
        internal long Size;
        internal readonly byte[] Start = new byte[StartSize];
        internal int StartBytes;
    }

    private readonly Dictionary<string, Partial> _partial = new(StringComparer.Ordinal);
    private readonly long _max;
    private long _held;

    private readonly Action<long>? _received;
    private readonly Action<string, uint, Guid, long>? _completed;

    /// <param name="received">Told of bytes as they come in, encoded as they are in the pipe.</param>
    /// <param name="completed">Told of each object that is complete, before the engine gets it: its stream, type of
    /// message, pipeline and bytes. These bytes are exactly those that were told of before. The type is 0 for an object
    /// too short to have one.</param>
    internal ReceiveLimit(long max, Action<long>? received = null, Action<string, uint, Guid, long>? completed = null) => (_max, _received, _completed) = (max, received, completed);

    private static long Encoded(long size) => size * 4 / 3;

    // Exactly as the engine's OutOfProcessUtils writes them, and one to a line: the engine would read all there are. A
    // server never uses the stream PromptResponse, which the engine puts together separately from the other.
    [GeneratedRegex(@"\A<Data (Stream='Default' PSGuid='[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}')>([A-Za-z0-9+/=]+)</Data>\z", RegexOptions.CultureInvariant)]
    private static partial Regex DataPacket();
    [GeneratedRegex(@"\A<(?:Data|Command|Close|Signal)Ack PSGuid='[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}' />\z", RegexOptions.CultureInvariant)]
    private static partial Regex AckPacket();

    /// <returns>False for a packet the engine must not get. Throws when a limit is passed or fragments are out of order.</returns>
    internal bool Accept(string packet)
    {
        if (AckPacket().IsMatch(packet)) return true;
        if (DataPacket().Match(packet) is not { Success: true } match) return false;
        var text = match.Groups[2].ValueSpan;
        var bytes = ArrayPool<byte>.Shared.Rent(text.Length / 4 * 3 + 3);
        try
        {
            if (!Convert.TryFromBase64Chars(text, bytes, out var count)) return false;
            Count(match.Groups[1].Value, bytes.AsSpan(0, count));
            return true;
        }
        finally { ArrayPool<byte>.Shared.Return(bytes); }
    }

    private void Count(string stream, ReadOnlySpan<byte> data)
    {
        if (!_partial.TryGetValue(stream, out var p))
        {
            if (_partial.Count >= MaxStreams) throw ContainerFault.TooLarge($"The container began too many objects without finishing them (more than {MaxStreams}).");
            _partial[stream] = p = new Partial();
        }
        while (data.Length > 0)
        {
            if (p.HeaderBytes < HeaderSize)
            {
                var part = Math.Min(HeaderSize - p.HeaderBytes, data.Length);
                data[..part].CopyTo(p.Header.AsSpan(p.HeaderBytes));
                p.HeaderBytes += part;
                data = data[part..];
                if (p.HeaderBytes < HeaderSize) break;
                Begin(p);
            }
            var body = Math.Min(p.Left, data.Length);
            var start = Math.Min(body, StartSize - p.StartBytes);
            data[..start].CopyTo(p.Start.AsSpan(p.StartBytes));
            p.StartBytes += start;
            _received?.Invoke(Encoded(p.Size + body) - Encoded(p.Size));
            data = data[body..];
            p.Left -= body;
            p.Size += body;
            _held += body;
            if (_held > _max) throw ContainerFault.TooLarge($"The container sent an object of more than {_max >> 20} MB.");
            if (p.Left > 0) break;
            p.HeaderBytes = 0;
            if ((p.Header[16] & End) == 0) continue;
            p.Open = false;
            var whole = p.StartBytes == StartSize;
            _completed?.Invoke(stream, whole ? BinaryPrimitives.ReadUInt32LittleEndian(p.Start.AsSpan(4)) : 0, whole ? new Guid(p.Start.AsSpan(24)) : Guid.Empty, Encoded(p.Size));
            _held -= p.Size;
            (p.Size, p.StartBytes) = (0, 0);
        }
        if (!p.Open && p.HeaderBytes == 0) _partial.Remove(stream);
    }

    /// <summary>Takes the header of a fragment, which must be the next one the engine's sender would write.</summary>
    private static void Begin(Partial p)
    {
        var header = p.Header.AsSpan();
        var (id, fragment, flags) = (BinaryPrimitives.ReadInt64BigEndian(header), BinaryPrimitives.ReadInt64BigEndian(header[8..]), header[16]);
        p.Left = BinaryPrimitives.ReadInt32BigEndian(header[(HeaderSize - 4)..]);
        // The engine ignores the sign of each number, and leaves an empty fragment until the next one comes.
        var wrong = p.Left <= 0 ? "its length is not valid"
            : (flags & ~(First | End)) != 0 ? "it has unknown flags"
            : id <= 0 ? "its object id is not valid"
            : (flags & First) != 0 == p.Open ? p.Open ? "it begins a message inside another" : "it belongs to no message"
            : p.Open && id != p.ObjectId ? "it belongs to another message"
            : fragment != (p.Open ? p.FragmentId + 1 : 0) ? "its number is out of order"
            : null;
        if (wrong is not null) throw ContainerFault.Protocol($"The container sent an invalid fragment: {wrong} (object {id}, fragment {fragment}, {p.Left} bytes).");
        (p.Open, p.ObjectId, p.FragmentId) = (true, id, fragment);
    }
}
