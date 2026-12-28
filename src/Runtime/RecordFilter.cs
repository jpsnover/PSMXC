using System.Buffers.Binary;
using System.Text;
using System.Xml;

namespace Microsoft.PowerShell.Mxc.Runtime;

/// <summary>
/// Takes the host's own tag and source out of the information records of an ordinary remoting session, whose records go
/// from the engine straight to whoever runs a command there. Such a record is held back until it is complete, and the
/// engine gets what this class has read and written itself, so it cannot find anything in it that was not seen here.
/// Everything else passes as it came. The packets must have been accepted by <see cref="ReceiveLimit"/>, which also
/// limits what is held here.
/// </summary>
internal sealed class RecordFilter
{
    private const uint InformationRecord = 0x41011;
    private const int HeaderSize = 21, StartSize = 40;      // of a fragment, and of what comes before a message's XML
    private const int FragmentSize = 32 << 10;

    private enum Kind { Unknown, Passes, Held }

    private sealed class Message
    {
        internal readonly byte[] Header = new byte[HeaderSize];
        internal int HeaderBytes, Left;
        internal bool Open;
        internal Kind Kind;
        internal readonly MemoryStream Raw = new();     // fragments of a message whose type has not come yet
        internal MemoryStream Body = new();
    }

    private readonly Dictionary<string, Message> _open = new(StringComparer.Ordinal);

    /// <returns>The packets for the engine to read in place of this one.</returns>
    internal IReadOnlyList<string> Pass(string packet)
    {
        if (!packet.StartsWith("<Data ", StringComparison.Ordinal)) return new[] { packet };
        var (start, end) = (packet.IndexOf('>') + 1, packet.LastIndexOf('<'));
        var opening = packet[..start];
        var data = Convert.FromBase64String(packet[start..end]).AsSpan();
        if (!_open.TryGetValue(opening, out var m)) _open[opening] = m = new Message();

        var packets = new List<string>();
        var passing = new MemoryStream();
        void Flush()
        {
            if (passing.Length > 0) packets.Add(opening + Convert.ToBase64String(passing.GetBuffer(), 0, (int)passing.Length) + "</Data>");
            passing.SetLength(0);
        }
        var changed = m.Raw.Length > 0 || m.Kind == Kind.Held;
        while (data.Length > 0)
        {
            if (m.HeaderBytes < HeaderSize)
            {
                var part = data[..Math.Min(HeaderSize - m.HeaderBytes, data.Length)];
                part.CopyTo(m.Header.AsSpan(m.HeaderBytes));
                m.HeaderBytes += part.Length;
                data = data[part.Length..];
                if (m.Kind == Kind.Unknown) m.Raw.Write(part); else if (m.Kind == Kind.Passes) passing.Write(part);
                if (m.HeaderBytes < HeaderSize) break;
                m.Open = true;
                m.Left = BinaryPrimitives.ReadInt32BigEndian(m.Header.AsSpan(HeaderSize - 4));
            }
            var body = data[..Math.Min(m.Left, data.Length)];
            data = data[body.Length..];
            m.Left -= body.Length;
            var over = m.Left == 0 && (m.Header[16] & 2) != 0;
            if (m.Kind == Kind.Passes) passing.Write(body); else m.Body.Write(body);
            if (m.Kind == Kind.Unknown)
            {
                m.Raw.Write(body);
                var typed = m.Body.Length >= 8;
                if (typed && BinaryPrimitives.ReadUInt32LittleEndian(m.Body.GetBuffer().AsSpan(4)) == InformationRecord) m.Kind = Kind.Held;
                else if (typed || over) { m.Kind = Kind.Passes; m.Raw.WriteTo(passing); m.Body.SetLength(0); }
                if (m.Kind != Kind.Unknown) m.Raw.SetLength(0);
            }
            changed |= m.Kind == Kind.Held;
            if (m.Left > 0) break;
            m.HeaderBytes = 0;
            if (!over) continue;
            if (m.Kind == Kind.Held)
            {
                Flush();
                foreach (var fragment in Fragments(BinaryPrimitives.ReadInt64BigEndian(m.Header), Rewrite(m.Body))) { passing.Write(fragment); Flush(); }
                m.Body = new MemoryStream();
            }
            (m.Open, m.Kind) = (false, Kind.Unknown);
        }
        if (!m.Open && m.HeaderBytes == 0) _open.Remove(opening);
        if (!changed && m.Raw.Length == 0) return new[] { packet };
        Flush();
        return packets;
    }

    private static IEnumerable<byte[]> Fragments(long id, byte[] message)
    {
        for (int at = 0, n = 0; at < message.Length; at += FragmentSize, n++)
        {
            var size = Math.Min(FragmentSize, message.Length - at);
            var fragment = new byte[HeaderSize + size];
            BinaryPrimitives.WriteInt64BigEndian(fragment, id);
            BinaryPrimitives.WriteInt64BigEndian(fragment.AsSpan(8), n);
            fragment[16] = (byte)((at == 0 ? 1 : 0) | (at + size == message.Length ? 2 : 0));
            BinaryPrimitives.WriteInt32BigEndian(fragment.AsSpan(HeaderSize - 4), size);
            message.AsSpan(at, size).CopyTo(fragment.AsSpan(HeaderSize));
            yield return fragment;
        }
    }

    private static byte[] Rewrite(MemoryStream message)
    {
        try
        {
            if (message.Length <= StartSize) throw new XmlException("It has no content.");
            return Rewrite(message, everything: false) ?? Rewrite(message, everything: true)!;
        }
        catch (Exception e) when (e is XmlException or ArgumentException or InvalidOperationException)
        {
            throw ContainerFault.Protocol($"The container sent an information record that cannot be read: {ContainerFault.Clause(e.Message)}.", inner: e);
        }
    }

    /// <summary>
    /// Writes the record's XML again without the text that only the host may use, wherever it stands: a tag goes away as a
    /// whole, a source stays as an empty one. The data of the record is left as it is, unless <paramref name="everything"/>.
    /// </summary>
    /// <returns>Null when a part outside of the data refers to another one, which could be in the data.</returns>
    private static byte[]? Rewrite(MemoryStream message, bool everything)
    {
        var buffer = message.GetBuffer();
        var result = new MemoryStream((int)message.Length);
        result.Write(buffer, 0, StartSize);
        // As the engine reads it, but comments and the like are not skipped: they would cut a text in two.
        var reading = new XmlReaderSettings { CheckCharacters = false, DtdProcessing = DtdProcessing.Prohibit, XmlResolver = null, MaxCharactersFromEntities = 1024 };
        var writing = new XmlWriterSettings
        {
            CheckCharacters = false, OmitXmlDeclaration = true, ConformanceLevel = ConformanceLevel.Fragment, NewLineHandling = NewLineHandling.Entitize, Encoding = new UTF8Encoding(false),
        };
        using (var reader = XmlReader.Create(new MemoryStream(buffer, StartSize, (int)message.Length - StartSize), reading))
        using (var writer = XmlWriter.Create(result, writing))
        {
            var members = false;
            var inData = false;
            for (var more = reader.Read(); more;)
            {
                switch (reader.NodeType)
                {
                    case XmlNodeType.Element:
                        // <Obj><MS> <Obj N="MessageData">...</Obj> <S N="Source">...</S> <Obj N="Tags">...<LST><S>...</S></LST></Obj> ... </MS></Obj>
                        if (reader.Depth == 1) members = reader.LocalName == "MS";
                        if (!inData && !everything)
                        {
                            if (reader.LocalName == "Ref") return null;
                            inData = reader is { Depth: 2, IsEmptyElement: false } && members && reader.GetAttribute("N") == "MessageData";
                        }
                        var (prefix, name, space, empty) = (reader.Prefix, reader.LocalName, reader.NamespaceURI, reader.IsEmptyElement);
                        if (!inData && !empty && !reader.HasAttributes)
                        {
                            more = reader.Read();
                            if (more && reader.NodeType == XmlNodeType.Text && IsHosts(reader.Value))
                            {
                                if (!reader.Read() || reader.NodeType != XmlNodeType.EndElement) throw new XmlException("It has text that is cut in two.");
                                more = reader.Read();
                            }
                            else writer.WriteStartElement(prefix, name, space);
                            continue;       // with the node that came after it
                        }
                        writer.WriteStartElement(prefix, name, space);
                        writer.WriteAttributes(reader, defattr: false);
                        if (empty) writer.WriteEndElement();
                        break;
                    case XmlNodeType.EndElement:
                        if (reader.Depth == 2) inData = false;
                        writer.WriteFullEndElement();
                        break;
                    case XmlNodeType.Text:
                        if (inData || !IsHosts(reader.Value)) writer.WriteString(reader.Value);
                        // The engine's sender never puts an element beside a text. A tag could be spread around one.
                        if (!(more = reader.Read()) || reader.NodeType != XmlNodeType.EndElement) throw new XmlException("It has text that is cut in two.");
                        continue;
                    case XmlNodeType.Whitespace or XmlNodeType.SignificantWhitespace:
                        writer.WriteWhitespace(reader.Value);
                        break;
                    default: throw new XmlException($"It has a part of the kind {reader.NodeType}.");
                }
                more = reader.Read();
            }
        }
        return result.ToArray();
    }

    // The engine writes some characters as _x001B_.
    private static bool IsHosts(string text) => HostCalls.IsHosts(XmlConvert.DecodeName(text));
}
