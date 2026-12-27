using System.Collections;
using System.Management.Automation;
using System.Runtime.CompilerServices;
using System.Text.Json.Nodes;

namespace Microsoft.PowerShell.Mxc.Runtime;

/// <summary>
/// Which of the container's objects each received copy stands for. A copy that is passed back is sent with that number,
/// and the container uses its original. The number is kept beside the object, so users never see it, and it means
/// nothing to another session. A copy that was changed here has lost its number: the change must not be ignored.
/// </summary>
internal sealed class ReceivedObjects
{
    private sealed record Stamp(long Id, ulong Fingerprint);
    private readonly ConditionalWeakTable<object, Stamp> _stamps = new();

    /// <summary>How many objects have arrived. Used by the thread that reads only.</summary>
    internal long Count { get; set; }

    internal void Add(object? value)
    {
        Count++;
        if (Key(value) is { } key && Fingerprint.TryCompute(value, out var print)) _stamps.AddOrUpdate(key, new Stamp(Count, print));
    }

    /// <summary>
    /// Names the originals of what is about to be sent: for each place in the payload a number, or for a list one per
    /// element, with 0 for those that have none.
    /// </summary>
    internal JsonObject? Originals(object?[] payload)
    {
        JsonObject? found = null;
        for (var i = 0; i < payload.Length; i++)
        {
            JsonNode? ids = null;
            if (Id(payload[i]) is > 0 and var id) ids = id;
            else if ((payload[i] is PSObject p ? p.BaseObject : payload[i]) is IList list and not byte[])
            {
                var all = new long[list.Count];
                var any = false;
                for (var k = 0; k < all.Length; k++) any |= (all[k] = Id(list[k])) > 0;
                if (any) ids = new JsonArray(all.Select(static n => (JsonNode?)n).ToArray());
            }
            if (ids is not null) (found ??= new())[i.ToString(System.Globalization.CultureInfo.InvariantCulture)] = ids;
        }
        return found;
    }

    private long Id(object? value) =>
        Key(value) is { } key && _stamps.TryGetValue(key, out var stamp) && Fingerprint.TryCompute(value, out var print) && print == stamp.Fingerprint ? stamp.Id : 0;

    /// <summary>
    /// What stays the same object while PowerShell wraps and unwraps it: the wrapper of a property bag, or else what is
    /// wrapped. Null for values without an identity.
    /// </summary>
    private static object? Key(object? value)
    {
        if (value is not PSObject p) return value is null or string or ValueType ? null : value;
        return p.BaseObject switch { PSCustomObject => p, string or ValueType => null, var o => o };
    }
}

/// <summary>
/// A number for everything an object holds, to tell whether it was changed. It reads data only: a script or a .NET
/// property is never run.
/// </summary>
internal static class Fingerprint
{
    private const int MaxValues = 20000;
    private const int MaxDepth = 60;

    /// <returns>False for an object that is too large, or holds something whose changes would go unnoticed.</returns>
    internal static bool TryCompute(object? value, out ulong print)
    {
        print = 14695981039346656037;
        var left = MaxValues;
        return Add(ref print, value, ref left, 0);
    }

    private static void Mix(ref ulong print, int part) => print = System.Numerics.BitOperations.RotateLeft((print ^ (uint)part) * 1099511628211, 23);

    private static bool Add(ref ulong print, object? value, ref int left, int depth)
    {
        if (--left < 0 || depth > MaxDepth) return false;
        var p = value as PSObject ?? (value is ICollection ? PSObject.AsPSObject(value) : null);
        if (p is not null)
        {
            var isBag = p.BaseObject is PSCustomObject;
            if (isBag) foreach (var name in p.TypeNames) Mix(ref print, name.GetHashCode());
            foreach (var property in p.Properties)
            {
                // What the engine read from the container is a PSProperty of a bag, and only data.
                var isData = property is PSNoteProperty || (isBag && property is PSProperty);
                if (!property.IsInstance && !(isBag && isData)) continue;
                if (property is PSProperty && !isBag) continue;
                Mix(ref print, property.Name.GetHashCode());
                // One of another kind was added here. That it is there is enough.
                if (isData && !Add(ref print, property.Value, ref left, depth + 1)) return false;
            }
            if (isBag) return true;
            value = p.BaseObject;
        }
        switch (value)
        {
            case null: Mix(ref print, 1); return true;
            case string s: Mix(ref print, s.Length); Mix(ref print, s.GetHashCode()); return true;
            case ValueType or Version or Uri or System.Net.IPAddress: Mix(ref print, value.GetHashCode()); return true;
            // Files carry one, through their drive.
            case PSCredential c: Mix(ref print, c.UserName?.GetHashCode() ?? 0); Mix(ref print, RuntimeHelpers.GetHashCode(c)); return true;
            case System.Security.SecureString s: Mix(ref print, s.Length); Mix(ref print, RuntimeHelpers.GetHashCode(s)); return true;
            case System.Xml.XmlNode x: Mix(ref print, x.OuterXml.GetHashCode()); return true;
            case byte[] bytes:
                var hash = new HashCode();
                hash.AddBytes(bytes);
                Mix(ref print, hash.ToHashCode());
                return true;
            case IDictionary table:
                Mix(ref print, table.Count);
                foreach (DictionaryEntry e in table)
                    if (!Add(ref print, e.Key, ref left, depth + 1) || !Add(ref print, e.Value, ref left, depth + 1)) return false;
                return true;
            case ICollection items and (IList or Queue or Stack):
                Mix(ref print, items.Count);
                foreach (var item in items) if (!Add(ref print, item, ref left, depth + 1)) return false;
                return true;
            default: return false;
        }
    }
}
