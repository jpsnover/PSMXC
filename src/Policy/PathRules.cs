using System.Net;
using System.Net.NetworkInformation;
using System.Text.RegularExpressions;

namespace Microsoft.PowerShell.Mxc;

internal enum FileAccessLevel { None, Read, Write }

internal enum PathPlace { Local, Share, Unknown }

/// <summary>What a container has where the host has a link: the same link, one straight to its end, or nothing.</summary>
internal enum LinkStep { Follow, Jump, Absent }

/// <summary>Path checks and comparisons. Everything here fails closed: what cannot be resolved is not granted.</summary>
internal static partial class PathRules
{
    /// <summary>The start of a device path, after its prefix, that names a disk on this machine.</summary>
    [GeneratedRegex(@"^([A-Za-z]:|Volume\{[0-9A-Fa-f]{8}(-[0-9A-Fa-f]{4}){3}-[0-9A-Fa-f]{12}\})(?=\\|$)")]
    public static partial Regex DriveOrVolume();

    public static readonly StringComparison Comparison =
        OperatingSystem.IsLinux() ? StringComparison.Ordinal : StringComparison.OrdinalIgnoreCase;

    public static readonly StringComparer Comparer =
        OperatingSystem.IsLinux() ? StringComparer.Ordinal : StringComparer.OrdinalIgnoreCase;

    private static readonly char[] s_separators =
        OperatingSystem.IsWindows() ? new[] { '\\', '/' } : new[] { '/' };

    /// <summary>Why a path cannot be used in a policy, or null. <paramref name="normalized"/> is set on success.</summary>
    public static string? Problem(string? path, out string normalized, bool allowRoot = false)
    {
        normalized = "";
        if (string.IsNullOrWhiteSpace(path)) return "is empty";
        if (path.Length > 32767) return "is longer than any path can be";
        if (path.Any(char.IsControl)) return "contains a control character";
        if (IsDevicePath(path)) return "is a device path";
        if (!Path.IsPathFullyQualified(path)) return "is not fully qualified";
        if (path.Split(s_separators).Any(s => s == "..")) return "contains '..'";
        var full = Path.TrimEndingDirectorySeparator(Path.GetFullPath(path));
        if (OperatingSystem.IsWindows() && WindowsProblem(full) is { } impossible) return impossible;
        if (!allowRoot)
        {
            // Legal in a Linux or macOS name, so only one that names nothing is taken for a pattern.
            if (!OperatingSystem.IsWindows() && full.IndexOfAny(new[] { '*', '?' }) >= 0 && !Path.Exists(full))
                return "contains '*' or '?', and wildcards are not supported in a file rule";
            if (IsRoot(full)) return "is a volume root, which does not cascade to its contents";
            // A server that does not answer would stall every validation, so a share is not followed.
            if (!full.StartsWith(@"\\", StringComparison.Ordinal) && LeadsToRoot(full))
                return "is a link to a volume root, which does not cascade to its contents";
        }
        normalized = full;
        return null;
    }

    /// <summary>Windows' <c>\\?\</c>, <c>\\.\</c> and <c>\??\</c> forms, which spell a path a second way.</summary>
    public static bool IsDevicePath(string path) =>
        OperatingSystem.IsWindows() && path.Length >= 4 && IsSeparator(path[0]) && IsSeparator(path[3])
        && (IsSeparator(path[1]) && path[2] is '?' or '.' || path[1] == '?' && path[2] == '?');

    /// <summary>
    /// Whether following a path would reach for another computer, told without reaching for it: for a path that
    /// contained code chose. A mapped drive is not one, because the user connected it. Only Windows has such paths.
    /// </summary>
    public static bool ReachesShare(string path, int depth = 0)
    {
        if (!OperatingSystem.IsWindows() || path.Length > 32767) return false;
        var full = path.Replace('/', '\\');
        if (IsDevicePath(full))
        {
            // Only a drive or a volume is surely on this machine: any other device path can lead to a server.
            if (!full.StartsWith(@"\\?\", StringComparison.Ordinal) || !DriveOrVolume().IsMatch(full[4..])) return true;
            // A drive is checked like any other path.
            if (full[5] == ':') full = full[4..];
        }
        else if (full.StartsWith(@"\\", StringComparison.Ordinal)) return true;
        if (!Path.IsPathFullyQualified(full)) return false;
        var current = Path.GetPathRoot(full)!;
        if (current.Length >= 2 && current[1] == ':' && LinkLookups.Subst(current[..2]) is { } folder
            && depth <= MaxLinks && ReachesShare(folder, depth + 1)) return true;
        foreach (var segment in full[current.Length..].Split(s_separators, StringSplitOptions.RemoveEmptyEntries))
        {
            current = Path.Combine(current, segment);
            // What cannot be told here cannot be followed either.
            if (!LinkLookups.TryTarget(current, out var target)) return false;
            if (target is not null && (depth > MaxLinks || ReachesShare(target, depth + 1))) return true;
        }
        return false;
    }

    /// <summary>Names Windows cannot have. A rule with one would fail at launch, or name nothing.</summary>
    private static string? WindowsProblem(string full)
    {
        // Device names such as NUL normalize to \\.\NUL.
        if (full.StartsWith(@"\\.\", StringComparison.Ordinal) || full.StartsWith(@"\\?\", StringComparison.Ordinal)) return "names a device";
        foreach (var segment in full[(Path.GetPathRoot(full) ?? "").Length..].Split(s_separators, StringSplitOptions.RemoveEmptyEntries))
        {
            var at = segment.IndexOfAny(new[] { '*', '?' });
            if (at >= 0) return "contains '*' or '?', and wildcards are not supported in a file rule";
            at = segment.IndexOfAny(new[] { '<', '>', '|', '"', ':' });
            if (at >= 0) return $"has '{segment[at]}' in a name, which Windows does not allow";
            if (segment.EndsWith(' ') || segment.EndsWith('.')) return "has a name ending in a space or a dot, which Windows does not allow";
        }
        return null;
    }

    /// <summary>
    /// Why a rule may not name this path, or null. A Windows process container applies file rules by name, so a share
    /// of this machine is a second name for a folder: a deny written with it does nothing, and a grant written with it
    /// gets around the local deny and read-only rules. Shares that may be this machine are enforcement gaps instead.
    /// </summary>
    public static string? ShareProblem(string normalized) =>
        Locate(normalized, out var share) == PathPlace.Share && share is not null && NamesThisMachine(share)
            ? "reaches this machine through a network share, where local file rules do not apply; use the local path"
            : null;

    /// <summary>
    /// Where a path leads. <paramref name="share"/> is the share's path, or null for a mapped drive whose server cannot
    /// be found. Unknown means its links cannot be followed. Only Windows tells shares apart.
    /// </summary>
    public static PathPlace Locate(string full, out string? share)
    {
        share = null;
        if (!OperatingSystem.IsWindows()) return Physical(full) is null ? PathPlace.Unknown : PathPlace.Local;
        // A share is not followed: a server that does not answer would stall every validation.
        if (full.StartsWith(@"\\", StringComparison.Ordinal))
        {
            share = full;
            return PathPlace.Share;
        }
        var physical = Physical(full);
        var target = physical ?? full;
        if (target.StartsWith(@"\\", StringComparison.Ordinal)) share = target;
        else
        {
            var type = target.Length >= 2 && target[1] == ':' ? new DriveInfo(target[..1]).DriveType : DriveType.Unknown;
            // A drive that is not there may be mapped to anything later.
            if (type is DriveType.NoRootDirectory or DriveType.Unknown) return PathPlace.Unknown;
            if (type != DriveType.Network) return physical is null ? PathPlace.Unknown : PathPlace.Local;
            if (WindowsPaths.MappedShare(target[..2]) is { } mapped) share = mapped + target[2..];
        }
        return PathPlace.Share;
    }
    private static bool NamesThisMachine(string share)
    {
        // A mapped drive letter does not say which server it is.
        if (!share.StartsWith(@"\\", StringComparison.Ordinal)) return false;
        // '@' introduces the port or SSL of a WebDAV share.
        var host = share[2..].Split('\\')[0].Split('@')[0].TrimEnd('.');
        const string V6Suffix = ".ipv6-literal.net";
        if (host.EndsWith(V6Suffix, StringComparison.OrdinalIgnoreCase))
            host = host[..^V6Suffix.Length].Replace('-', ':').Split('s')[0];
        if (host.Equals("localhost", StringComparison.OrdinalIgnoreCase)) return true;
        // The NetBIOS name is cut at 15 characters; the DNS host name is not. Either may carry a domain.
        foreach (var name in new[] { Environment.MachineName, Dns.GetHostName() })
            if (host.Equals(name, StringComparison.OrdinalIgnoreCase) || host.StartsWith(name + ".", StringComparison.OrdinalIgnoreCase))
                return true;
        if (!IPAddress.TryParse(host, out var address)) return false;
        // By bytes: a link-local address of this machine carries a scope id that the name in a share does not.
        var bytes = address.GetAddressBytes();
        return IPAddress.IsLoopback(address) || address.Equals(IPAddress.Any) || address.Equals(IPAddress.IPv6Any)
            || NetworkInterface.GetAllNetworkInterfaces().SelectMany(i => i.GetIPProperties().UnicastAddresses)
                .Any(a => a.Address.GetAddressBytes().AsSpan().SequenceEqual(bytes));
    }

    public static bool IsRoot(string full) =>
        string.Equals(full.TrimEnd(s_separators), (Path.GetPathRoot(full) ?? "").TrimEnd(s_separators), Comparison);

    public static bool IsUnder(string child, string parent) => IsUnder(child, parent, Comparison);

    public static bool IsUnder(string child, string parent, StringComparison comparison)
    {
        if (string.Equals(child, parent, comparison)) return true;
        var prefix = Path.EndsInDirectorySeparator(parent) ? parent : parent + Path.DirectorySeparatorChar;
        return child.StartsWith(prefix, comparison);
    }

    private static bool LeadsToRoot(string full) => Physical(full) is { } physical && IsRoot(physical);

    // At least as many links as any of the kernels follows, so what we cannot resolve they cannot either.
    private const int MaxLinks = 64;

    /// <summary>
    /// The path with every symbolic link and junction followed; null when that cannot be determined.
    /// <paramref name="links"/> receives where each link followed on the way is.
    /// </summary>
    public static string? Physical(string full, ICollection<string>? links = null) =>
        OperatingSystem.IsWindows() ? PhysicalWindows(full, 0, links) : PhysicalUnix(full, links);

    /// <summary>
    /// Walks a path as a container would see it, asking <paramref name="atLink"/> about each link by where it is.
    /// Null when a link is absent there, or the path cannot be followed. Not for Windows.
    /// </summary>
    public static string? Walk(string full, Func<string, LinkStep> atLink) => PhysicalUnix(full, null, atLink);

    /// <summary>One component at a time, as the kernel does: '..' in a link's target climbs from the real folder.</summary>
    private static string? PhysicalUnix(string full, ICollection<string>? links, Func<string, LinkStep>? atLink = null)
    {
        var current = "/";
        var pending = new Stack<string>();
        void Push(string path)
        {
            var parts = path.Split('/', StringSplitOptions.RemoveEmptyEntries);
            for (var i = parts.Length - 1; i >= 0; i--) pending.Push(parts[i]);
        }

        Push(full);
        var followed = 0;
        while (pending.TryPop(out var segment))
        {
            if (segment == ".") continue;
            if (segment == "..")
            {
                // Only a link's target holds '..', and the kernel cannot climb out of what does not exist.
                if (!Directory.Exists(current)) return null;
                current = Path.GetDirectoryName(current) ?? current;
                continue;
            }
            var next = Path.Combine(current, segment);
            if (!LinkLookups.TryTarget(next, out var target)) return null;
            if (target is null) { current = next; continue; }
            if (++followed > MaxLinks) return null;
            links?.Add(next);
            var step = atLink?.Invoke(next) ?? LinkStep.Follow;
            if (step == LinkStep.Absent) return null;
            if (step == LinkStep.Jump)
            {
                // Straight to where it leads: nothing the link's own target goes through is needed.
                if (PhysicalUnix(next, null) is not { } end) return null;
                current = end;
                continue;
            }
            if (target.StartsWith('/')) current = "/";
            Push(target);
        }
        return current;
    }

    // Windows resolves '..' in a link's target as text, which is what ResolveLinkTarget does.
    private static string? PhysicalWindows(string full, int depth, ICollection<string>? links)
    {
        if (depth > MaxLinks) return null;
        var current = Path.GetPathRoot(full) ?? "";
        if (current.Length >= 2 && current[1] == ':')
        {
            // Most paths have no other name, and one look shows it. Otherwise each part is asked about.
            if (LinkLookups.IsOwnName(full)) return full;
            // Unless the folder has none: then only the last name is in question, a link or not there yet.
            if (Path.GetDirectoryName(full) is { Length: > 0 } parent && LinkLookups.IsOwnName(parent)) current = parent;
            // A subst drive is another name for a folder, which would otherwise compare as a different one.
            else if (LinkLookups.Subst(current[..2]) is { } folder)
                return PhysicalWindows(Path.TrimEndingDirectorySeparator(Path.Combine(folder, full[current.Length..])), depth + 1, links);
        }
        foreach (var segment in full[current.Length..].Split(s_separators, StringSplitOptions.RemoveEmptyEntries))
        {
            var next = Path.Combine(current, segment);
            // So is an 8.3 short name; they all have a '~'.
            if (segment.Contains('~'))
            {
                if (WindowsPaths.LongName(next) is not { } named) return null;
                next = named;
            }
            if (!LinkLookups.TryTarget(next, out var target)) return null;
            if (target is not null)
            {
                // A link to a device that is no disk leads where rules cannot, and may lead to a server.
                if (IsDevicePath(target)) return null;
                links?.Add(next);
                if (PhysicalWindows(Path.TrimEndingDirectorySeparator(target), depth + 1, links) is not { } resolved) return null;
                next = resolved;
            }
            current = next;
        }
        return current;
    }

    private static bool IsSeparator(char c) => c is '\\' or '/';
}

/// <summary>
/// The file rules of one policy, evaluated the way its backend applies them. In the Windows process container and
/// Bubblewrap the most specific rule wins, so a grant below a denied folder is a grant; in Seatbelt a deny always
/// wins (docs/design.md). Rules on the same path: deny, then read-only.
/// </summary>
internal sealed class FileRuleSet
{
    internal enum RuleKind { Deny, Read, Write }

    private readonly List<(string Path, RuleKind Kind)> _rules = new();
    // Denies and read-only rules on a disk that ignores case, which hold here for every spelling (D42).
    private readonly HashSet<string> _anyCase = new(StringComparer.Ordinal);
    private readonly bool _trusted;
    private readonly List<string> _written = new();
    private readonly bool _denyAlwaysWins;
    private readonly StringComparison _grants;

    /// <param name="grantsInAnyCase">
    /// For a check that must not miss a writable folder: a read-write grant then counts however its case is written,
    /// as on a disk that ignores case, while a deny or a read-only rule holds only as spelled (docs/design.md D42).
    /// </param>
    public FileRuleSet(MxcPolicy policy, bool grantsInAnyCase = false)
    {
        _trusted = grantsInAnyCase;
        _grants = grantsInAnyCase ? StringComparison.OrdinalIgnoreCase : PathRules.Comparison;
        var backend = Backends.Resolve(policy.Containment, Backends.Current);
        _denyAlwaysWins = backend == Backends.Seatbelt;
        HasOwnMounts = Backends.Current == MxcPlatform.Linux && backend is Backends.Bubblewrap or Backends.Lxc;
        Add(policy.DeniedPaths, RuleKind.Deny);
        Add(policy.ReadOnlyPaths, RuleKind.Read);
        Add(policy.ReadWritePaths, RuleKind.Write);
    }

    /// <summary>
    /// True when the backend builds the container's file system from the grants, so a link exists there only if a
    /// grant brings it.
    /// </summary>
    public bool HasOwnMounts { get; }

    /// <summary>The grants as written, links and all.</summary>
    public IReadOnlyList<string> Written => _written;

    /// <summary>
    /// A link is in a container with its own mounts when it lies in a granted folder, as it is on the host; or when a
    /// grant is written through it, and then it is made anew, straight to where it leads.
    /// </summary>
    public bool Brings(string link) => Covers(link) || Remade.Contains(link);

    /// <summary>Whether a path can be followed inside a container with its own mounts.</summary>
    public bool Reaches(string path) => PathRules.Walk(path,
        link => Covers(link) ? LinkStep.Follow : Remade.Contains(link) ? LinkStep.Jump : LinkStep.Absent) is not null;

    private bool Covers(string location) => Evaluate(location).Level != FileAccessLevel.None;

    private HashSet<string>? _remade;

    private HashSet<string> Remade
    {
        get
        {
            if (_remade is not null) return _remade;
            var remade = new HashSet<string>(PathRules.Comparer);
            foreach (var grant in _written)
            {
                // A grant that a deny cancels brings nothing with it.
                if (PathRules.Physical(grant) is not { } end || !Covers(end)) continue;
                PathRules.Walk(grant, link =>
                {
                    if (Covers(link)) return LinkStep.Follow;
                    remade.Add(link);
                    return LinkStep.Jump;
                });
            }
            return _remade = remade;
        }
    }

    public IEnumerable<string> Paths => _rules.Select(r => r.Path);

    public IEnumerable<string> Grants => _rules.Where(r => r.Kind != RuleKind.Deny).Select(r => r.Path);

    /// <summary>Whether the container can rename this folder or link, given where the folder or link is.</summary>
    public bool CanRename(string path) =>
        Path.GetDirectoryName(path) is { Length: > 0 } parent
        && Evaluate(parent).Level == FileAccessLevel.Write && Evaluate(path).Level == FileAccessLevel.Write
        // A mount point cannot be renamed. A read-write rule inside a writable folder is not one: it is not sent (D41).
        && !(HasOwnMounts && _rules.Any(r => r.Kind != RuleKind.Write && string.Equals(r.Path, path, PathRules.Comparison)));

    public bool IsDenyRule(string physical) =>
        _rules.Any(r => r.Kind == RuleKind.Deny && string.Equals(r.Path, physical, PathRules.Comparison));

    /// <param name="physical">A path already passed through <see cref="PathRules.Physical"/>.</param>
    public (FileAccessLevel Level, bool Denied) Evaluate(string physical)
    {
        var best = -1;
        var kind = RuleKind.Write;
        foreach (var (path, k) in _rules)
        {
            if (!PathRules.IsUnder(physical, path, k == RuleKind.Write ? _grants : PathRules.Comparison))
            {
                // Another spelling of a denied folder is that folder. A read-only rule then takes writing away, and
                // gives no reading: only the spelling that was granted is in the container.
                if (!_anyCase.Contains(path) || !PathRules.IsUnder(physical, path, StringComparison.OrdinalIgnoreCase)) continue;
                if (k == RuleKind.Read && !_rules.Any(w => w.Kind == RuleKind.Write && PathRules.IsUnder(physical, w.Path, _grants))) continue;
            }
            if (k == RuleKind.Deny && _denyAlwaysWins) return (FileAccessLevel.None, true);
            if (path.Length > best || (path.Length == best && k < kind)) { best = path.Length; kind = k; }
        }
        if (best < 0) return (FileAccessLevel.None, false);
        return kind switch
        {
            RuleKind.Deny => (FileAccessLevel.None, true),
            RuleKind.Read => (FileAccessLevel.Read, false),
            _ => (FileAccessLevel.Write, false),
        };
    }

    private void Add(IEnumerable<string> paths, RuleKind kind)
    {
        foreach (var path in paths)
        {
            if (PathRules.Problem(path, out var normalized, allowRoot: true) is not null) continue;
            if (kind != RuleKind.Deny) _written.Add(normalized);
            var physical = PathRules.Physical(normalized);
            // A check for writable folders takes a restriction only as spelled, which finds more of them.
            if (kind != RuleKind.Write && !_trusted && OperatingSystem.IsLinux() && CaseRules.MayIgnoreCase(physical ?? normalized))
                _anyCase.Add(physical ?? normalized);

            // A grant we cannot resolve grants nothing; a deny we cannot resolve still denies what it names.
            if (physical is not null) _rules.Add((physical, kind));
            else if (kind == RuleKind.Deny) _rules.Add((normalized, kind));
        }
    }
}
