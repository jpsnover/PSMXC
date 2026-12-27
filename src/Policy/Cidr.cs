using System.Globalization;
using System.Net;
using System.Net.Sockets;
using System.Text.RegularExpressions;

namespace Microsoft.PowerShell.Mxc;

/// <summary>A network CIDR block. Two blocks are either nested or disjoint.</summary>
internal readonly partial record struct Cidr(bool IsV6, UInt128 Network, int Prefix)
{
    private int Bits => IsV6 ? 128 : 32;

    // IPAddress.TryParse also accepts "10", "010.0.0.1" (octal) and "0x0a.1"; a policy must not be ambiguous.
    [GeneratedRegex(@"^((25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)\.){3}(25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)$")]
    private static partial Regex DottedQuad();

    [GeneratedRegex(@"^[0-9A-Fa-f:.]+$")]
    private static partial Regex V6Characters();

    public static string? Problem(string? text, out Cidr cidr)
    {
        cidr = default;
        var slash = text?.IndexOf('/') ?? -1;
        if (text is null || slash <= 0) return "is not an address/prefix CIDR";
        var address = text[..slash];
        var v6 = address.Contains(':');
        if (!(v6 ? V6Characters() : DottedQuad()).IsMatch(address) || !IPAddress.TryParse(address, out var ip)
            || ip.AddressFamily != (v6 ? AddressFamily.InterNetworkV6 : AddressFamily.InterNetwork))
            return "does not have a valid IP address";
        if (!int.TryParse(text[(slash + 1)..], NumberStyles.None, CultureInfo.InvariantCulture, out var prefix)
            || prefix > (v6 ? 128 : 32))
            return $"has a prefix length outside 0-{(v6 ? 128 : 32)}";
        var value = ToValue(ip);
        cidr = new Cidr(v6, value, prefix);
        if ((value & cidr.HostMask) != 0) return "has host bits set below its prefix";
        return null;
    }

    public static Cidr FromAddress(IPAddress ip)
    {
        var v6 = ip.AddressFamily == AddressFamily.InterNetworkV6;
        return new Cidr(v6, ToValue(ip), v6 ? 128 : 32);
    }

    private UInt128 HostMask
    {
        get
        {
            var hostBits = Bits - Prefix;
            return hostBits >= 128 ? UInt128.MaxValue : (UInt128.One << hostBits) - 1;
        }
    }

    public bool Contains(Cidr other) =>
        IsV6 == other.IsV6 && Prefix <= other.Prefix && (other.Network & ~HostMask) == Network;

    /// <summary>The blocks that together cover this block except <paramref name="excluded"/>.</summary>
    public IEnumerable<Cidr> Subtract(Cidr excluded)
    {
        if (excluded.Contains(this)) yield break;
        if (!Contains(excluded)) { yield return this; yield break; }
        var lower = new Cidr(IsV6, Network, Prefix + 1);
        var upper = new Cidr(IsV6, Network | (UInt128.One << (Bits - Prefix - 1)), Prefix + 1);
        foreach (var half in new[] { lower, upper })
            foreach (var part in half.Subtract(excluded))
                yield return part;
    }

    public override string ToString()
    {
        var bytes = new byte[Bits / 8];
        var value = Network;
        for (var i = bytes.Length - 1; i >= 0; i--) { bytes[i] = (byte)(value & 0xff); value >>= 8; }
        return $"{new IPAddress(bytes)}/{Prefix.ToString(CultureInfo.InvariantCulture)}";
    }

    private static UInt128 ToValue(IPAddress ip)
    {
        UInt128 value = 0;
        foreach (var b in ip.GetAddressBytes()) value = (value << 8) | b;
        return value;
    }
}
