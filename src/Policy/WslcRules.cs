using System.Text.Json.Nodes;

namespace Microsoft.PowerShell.Mxc;

/// <summary>
/// What the WSL container backend needs of a policy, checked with MXC 1.3.0 in real containers (docs/design.md D58).
/// The container is Linux. Of this machine it has the granted folders only, mounted under /mnt/&lt;drive&gt; as the
/// policy spells them, and there a capital letter is another name.
/// </summary>
internal static class WslcRules
{
    public static string DefaultStore => Path.Combine(Path.GetTempPath(), "mxc-wslc-sessions");

    /// <summary>Where MXC keeps the images of the containers its lifecycle makes, which are those of sessions.</summary>
    public static string SessionStores => Path.Combine(
        Environment.GetEnvironmentVariable("LOCALAPPDATA") is { Length: > 0 } local ? local : Path.GetTempPath(), "mxc", "wslc-store-slots");

    /// <summary>
    /// MXC has no probe for this backend. True when the WSL that runs containers is installed and images have been
    /// pulled into the default store; null when it is installed and none has, as a policy may name its own store or
    /// image file, or let the first launch pull one. Which images a store holds cannot be read without starting it.
    /// </summary>
    public static bool? Available(string wslFolder, string store) =>
        !Installed(wslFolder) ? false
        : File.Exists(Path.Combine(store, "storage.vhdx")) ? true : null;

    public static bool? Available() => Available(WslFolder, DefaultStore);

    /// <summary>
    /// The default store, when no grant may let a container write it: with WSL containers installed also before it
    /// exists, because whoever makes it then chooses what the first launch runs.
    /// </summary>
    public static string? ProtectedStore(string wslFolder, string store) =>
        Installed(wslFolder) || Directory.Exists(store) ? store : null;

    public static string? ProtectedStore() => ProtectedStore(WslFolder, DefaultStore);

    private static string WslFolder => Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles), "WSL");

    private static bool Installed(string wslFolder) => File.Exists(Path.Combine(wslFolder, "wslc.exe"));

    /// <summary>What no launch can accept, with -AllowUnenforced or without.</summary>
    /// <param name="local">False for a policy looked at on another OS, where its paths cannot be followed.</param>
    public static IEnumerable<(string Field, string Reason)> Refusals(MxcPolicy policy, bool local)
    {
        // MXC refuses these rules.
        if (policy.EgressAllow.FirstOrDefault(r => !string.Equals(r.Protocol, "tcp", StringComparison.OrdinalIgnoreCase)) is { } other)
            yield return ("network.egress.allow", $"a WSL container allows TCP only, and the rule for '{other.Cidr}' is not a TCP rule (-Protocol Tcp)");
        foreach (var (field, rules) in new[] { ("network.egress.allow", policy.EgressAllow), ("network.egress.deny", policy.EgressDeny) })
            if (rules.FirstOrDefault(r => r.Cidr.Contains(':')) is { } six)
                yield return (field, $"a WSL container takes IPv4 rules only, and '{six.Cidr}' is IPv6");
        if (!local) yield break;

        // There is no /mnt/<drive> for a share, and what a container would get of one has not been checked.
        foreach (var (field, paths) in new[] { ("filesystem.readonlyPaths", policy.ReadOnlyPaths), ("filesystem.readwritePaths", policy.ReadWritePaths) })
            // A mapped drive and a link may lead to a share too.
            if (paths.FirstOrDefault(p => PathRules.Problem(p, out var n, allowRoot: true) is null && PathRules.Locate(n, out _) == PathPlace.Share) is { } share)
            {
                yield return (field, $"'{share}' is a network share, and a WSL container takes folders on drives of this machine only");
                yield break;
            }

        using var shared = LinkLookups.Share();
        var readOnly = policy.ReadOnlyPaths.Select(p => new Rule(p)).ToList();
        var readWrite = policy.ReadWritePaths.Select(p => new Rule(p)).ToList();

        foreach (var deny in policy.DeniedPaths.Select(p => new Rule(p)))
            if (readOnly.Concat(readWrite).FirstOrDefault(g => Within(deny, g)) is { } grant)
            {
                yield return ("filesystem.deniedPaths", $"'{deny.Written}' is inside the grant '{grant.Written}', and a WSL container cannot deny a part of a granted folder");
                break;
            }

        // A read-only rule is its own mount. It covers a part of a read-write mount only where its path, as sent,
        // goes through that mount's path; through a junction or another drive letter it is mounted beside it.
        foreach (var wide in readWrite)
        {
            var bare = readOnly.FirstOrDefault(rule => Within(rule, wide)
                && !readOnly.Any(cover => PathRules.IsUnder(cover.Spelled, wide.Spelled, StringComparison.Ordinal) && Within(rule, cover)));
            if (bare is null) continue;
            yield return ("filesystem.readonlyPaths", $"'{bare.Written}' is inside the read-write grant '{wide.Written}' by another name, and a WSL container would let it be written there; write it as a path under that grant");
            break;
        }

        // The next launch runs the image it finds there, with the grants of its own policy.
        var rulesInAnyCase = new FileRuleSet(policy, grantsInAnyCase: true);
        foreach (var (setting, path) in new[] { ("wslc.storagePath", Setting(policy, "storagePath") ?? DefaultStore), ("wslc.imageTarPath", Setting(policy, "imageTarPath")) })
        {
            if (path is null) continue;
            if (!Path.IsPathFullyQualified(path)) yield return (setting, $"'{path}' is not a full path");
            else if (HostFolders.Exposes(policy, rulesInAnyCase, path))
                yield return ("filesystem.readwritePaths", $"contained code could change '{path}', which holds the image a WSL container is made from ({setting})");
        }
    }

    /// <summary>Why a container cannot start in this folder, or null.</summary>
    public static string? WorkingDirectoryProblem(MxcPolicy policy, string folder, string guest = "a WSL container")
    {
        if (folder.Length < 3 || !char.IsAsciiLetter(folder[0]) || folder[1] != ':' || folder[2] is not ('\\' or '/'))
            return $"is not a folder on a drive of this machine, which is what {guest} maps to /mnt/<drive>";
        if (PathRules.Problem(folder, out var normalized, allowRoot: true) is { } problem) return problem;
        if (!Directory.Exists(normalized)) return "is not a folder that exists";
        var path = DiskSpelling(normalized);
        return policy.ReadOnlyPaths.Concat(policy.ReadWritePaths).Any(g => PathRules.IsUnder(path, new Rule(g).Spelled, StringComparison.Ordinal))
            ? null : $"is not inside a folder the policy grants by this path, so {guest} would start in an empty folder";
    }

    /// <summary>
    /// The path with each name as the disk has it, links not followed. Two rules spelled unlike each other are mounted
    /// in two places, so a read-only folder written 'X\Keep' would not cover the 'x\keep' of a read-write grant 'x'.
    /// A name that cannot be looked up stays as written. Windows only.
    /// </summary>
    public static string DiskSpelling(string path)
    {
        var root = Path.GetPathRoot(path) ?? "";
        var current = root.ToUpperInvariant();
        var exact = new EnumerationOptions { MatchType = MatchType.Simple, MatchCasing = MatchCasing.CaseInsensitive, AttributesToSkip = 0 };
        foreach (var segment in path[root.Length..].Split(new[] { '\\', '/' }, StringSplitOptions.RemoveEmptyEntries))
        {
            var name = segment;
            if (name.Contains('~') && WindowsPaths.LongName(Path.Combine(current, name)) is { } full) name = Path.GetFileName(full);
            try
            {
                var found = Directory.EnumerateFileSystemEntries(current, name, exact).Select(Path.GetFileName).ToList();
                // A folder set to tell case apart may hold both 'a' and 'A'.
                if (!found.Contains(name, StringComparer.Ordinal) && found is [{ } only]) name = only;
            }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException)
            {
                // The name stays as written. Every rule and folder is spelled by this same walk and compared with case,
                // so one that cannot be listed is at worst refused.
            }
            current = Path.Combine(current, name);
        }
        return current;
    }

    private static string? Setting(MxcPolicy policy, string name) =>
        policy.ExtensionJson.TryGetValue("wslc", out var json) && JsonNode.Parse(json) is JsonObject section
            && section[name] is JsonValue value && value.TryGetValue(out string? text) ? text : null;

    // A share is not followed: a server that does not answer would stall every validation.
    private static bool IsShare(string path) => path.Replace('/', '\\').StartsWith(@"\\", StringComparison.Ordinal);

    private static bool Within(Rule inner, Rule outer) => PathRules.IsUnder(inner.Place, outer.Place, StringComparison.OrdinalIgnoreCase);

    /// <summary>A rule's path as written, as it is sent, and where its links lead.</summary>
    private sealed class Rule
    {
        public Rule(string written)
        {
            Written = written;
            var normalized = PathRules.Problem(written, out var n, allowRoot: true) is null ? n : written;
            Spelled = IsShare(normalized) ? normalized : DiskSpelling(normalized);
            Place = IsShare(normalized) ? normalized : PathRules.Physical(normalized) ?? normalized;
        }

        public string Written { get; }
        public string Spelled { get; }
        public string Place { get; }
    }
}
