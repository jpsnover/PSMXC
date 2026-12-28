using System.Management.Automation;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace Microsoft.PowerShell.Mxc.Wire;

/// <summary>
/// One message between host and container. On the wire it is a JSON header string followed by its payload objects, each
/// a PSRP object of its own, so a value keeps the depth and type it would have in ordinary remoting.
/// </summary>
internal sealed record Message(JsonObject Header, object?[] Payload)
{
    internal string Kind => Text("k") ?? throw new FormatException("a message has no kind");
    internal int Id => Number("i");
    internal string? Text(string name) => Header[name] is JsonValue v && v.TryGetValue(out string? s) ? s : null;
    internal int Number(string name, int missing = -1) => Header[name] is JsonValue v && v.TryGetValue(out int n) ? n : missing;
    internal long Long(string name) => Header[name] is JsonValue v && v.TryGetValue(out long n) ? n : -1;
    internal bool Flag(string name) => Header[name] is JsonValue v && v.TryGetValue(out bool b) && b;
    internal IEnumerable<JsonNode?> Items(string name) => Header[name] as JsonArray ?? new JsonArray();
}

/// <summary>Splits and joins messages. Text that starts with the token is a header; the host picks a new token per session.</summary>
internal sealed class Framing
{
    internal const int MaxPayload = 10000;
    /// <summary>Records of one invocation the container may send before the host has read any.</summary>
    internal const int Window = 1000;

    private readonly string _token;
    private JsonObject? _header;
    private object?[] _payload = Array.Empty<object?>();
    private HashSet<int> _nulls = new();
    private int _next;

    internal Framing(string token) => _token = token;

    /// <summary>Whether the parts of a message are still arriving.</summary>
    internal bool IsPartial => _header is not null;

    internal IEnumerable<object> Encode(JsonObject header, params object?[] payload)
    {
        if (payload.Length > 0)
        {
            header["c"] = payload.Length;
            var nulls = Enumerable.Range(0, payload.Length).Where(i => payload[i] is null).Select(i => (JsonNode)i).ToArray();
            if (nulls.Length > 0) header["z"] = new JsonArray(nulls);
        }
        yield return _token + header.ToJsonString();
        foreach (var value in payload) if (value is not null) yield return value;
    }

    /// <summary>Takes the next object. Returns true when it was part of a message, which is given once complete.</summary>
    internal bool Feed(object? item, out Message? message)
    {
        message = null;
        if (_header is null)
        {
            if ((item is PSObject p ? p.BaseObject : item) is not string s || !s.StartsWith(_token, StringComparison.Ordinal)) return false;
            try { _header = JsonNode.Parse(s[_token.Length..], documentOptions: new JsonDocumentOptions { MaxDepth = 16 }) as JsonObject; }
            catch (JsonException e) { throw new FormatException("a message header is not JSON", e); }
            if (_header is null) throw new FormatException("a message header is JSON but not an object");
            var probe = new Message(_header, Array.Empty<object?>());
            var count = probe.Number("c", 0);
            if (count is < 0 or > MaxPayload) throw new FormatException($"a message has {count} parts, and at most {MaxPayload} are allowed");
            _payload = count == 0 ? Array.Empty<object?>() : new object?[count];
            _nulls = probe.Items("z").Select(n => n is JsonValue v && v.TryGetValue(out int i) ? i : -1).ToHashSet();
            _next = 0;
        }
        else _payload[_next++] = item;
        while (_next < _payload.Length && _nulls.Contains(_next)) _next++;
        if (_next < _payload.Length) return true;
        message = new Message(_header, _payload);
        _header = null;
        return true;
    }
}
