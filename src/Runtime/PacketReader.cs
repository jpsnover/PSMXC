using System.Text;

namespace Microsoft.PowerShell.Mxc.Runtime;

/// <summary>
/// Reads PSRP packets, one per line, from an untrusted stream. Anything else is skipped: a program the module starts
/// can inherit the server's stdout and print to it. Memory use is bounded however long a line is.
/// </summary>
internal sealed class PacketReader
{
    // The engine sends fragments of 32 KB, or about 44 KB as base64.
    internal const int MaxLine = 1 << 20;
    // All that a server may send. The element names come from the engine's OutOfProcessUtils.
    private static readonly string[] s_elements = { "<Data ", "<DataAck ", "<CommandAck ", "<CloseAck ", "<SignalAck " };

    private readonly Stream _stream;
    private readonly byte[] _buffer = new byte[64 * 1024];
    private readonly MemoryStream _line = new();
    private int _start, _end;

    internal PacketReader(Stream stream) => _stream = stream;

    /// <summary>The next packet, or null at the end of the stream.</summary>
    internal string? ReadPacket()
    {
        while (ReadLine(out var line))
            if (line is not null && s_elements.Any(e => line.StartsWith(e, StringComparison.Ordinal))) return line;
        return null;
    }

    /// <param name="line">Null for a line that is too long to be a packet.</param>
    private bool ReadLine(out string? line)
    {
        _line.SetLength(0);
        var tooLong = false;
        while (true)
        {
            if (_start == _end)
            {
                _start = 0;
                _end = _stream.Read(_buffer, 0, _buffer.Length);
                if (_end <= 0) { _end = 0; line = null; return false; } // An unterminated last line is not a packet.
            }
            var newline = Array.IndexOf(_buffer, (byte)'\n', _start, _end - _start);
            var count = (newline < 0 ? _end : newline) - _start;
            if (!tooLong && _line.Length + count > MaxLine) { tooLong = true; _line.SetLength(0); }
            if (!tooLong) _line.Write(_buffer, _start, count);
            _start = newline < 0 ? _end : newline + 1;
            if (newline < 0) continue;
            line = tooLong ? null : Encoding.UTF8.GetString(_line.GetBuffer(), 0, (int)_line.Length).Trim('\r', '\uFEFF');
            return true;
        }
    }
}
