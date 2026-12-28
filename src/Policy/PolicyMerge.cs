using System.Management.Automation;
using System.Text.Json.Nodes;

namespace Microsoft.PowerShell.Mxc;

public enum MxcMergeMode { Intersect, Union }

/// <summary>docs/design.md D5. Intersect never grants what either side does not; no merge drops a deny.</summary>
internal static class PolicyMerge
{
    public static MxcPolicy Merge(MxcPolicy left, MxcPolicy right, MxcMergeMode mode)
    {
        PolicyValidator.Validate(left);
        PolicyValidator.Validate(right);
        var intersect = mode == MxcMergeMode.Intersect;
        var result = new MxcPolicy
        {
            Name = left.Name,
            Containment = Containment(left, right),
            EgressDefaultAllow = Both(intersect, left.EgressDefaultAllow, right.EgressDefaultAllow),
            IngressDefaultAllow = Both(intersect, left.IngressDefaultAllow, right.IngressDefaultAllow),
            HostLoopbackAllow = Both(intersect, left.HostLoopbackAllow, right.HostLoopbackAllow),
            // The stricter value of 'disable' is true, so it combines the other way round.
            UiDisable = !Both(intersect, !left.UiDisable, !right.UiDisable),
            UiInjection = Both(intersect, left.UiInjection, right.UiInjection),
            Clipboard = Clipboard(left.Clipboard, right.Clipboard, intersect),
            Sidecar = Sidecar(left.Sidecar, right.Sidecar, intersect),
        };
        Files(left, right, intersect, result);
        Egress(left, right, intersect, result);

        var capabilities = intersect
            ? left.Capabilities.Intersect(right.Capabilities, StringComparer.OrdinalIgnoreCase)
            : left.Capabilities.Union(right.Capabilities, StringComparer.OrdinalIgnoreCase);
        result.Capabilities.AddRange(capabilities.Distinct(StringComparer.OrdinalIgnoreCase));
        Extensions(left, right, intersect, result);
        PolicyValidator.Validate(result);
        return result;
    }

    private static bool Both(bool intersect, bool a, bool b) => intersect ? a && b : a || b;

    private static string Containment(MxcPolicy left, MxcPolicy right)
    {
        var a = left.Containment.ToLowerInvariant();
        var b = right.Containment.ToLowerInvariant();
        if (a == b) return a;
        // 'process' is an intent; a process backend is a more exact way to say it.
        if (a == "process" && b is "processcontainer" or "bubblewrap" or "seatbelt") return b;
        if (b == "process" && a is "processcontainer" or "bubblewrap" or "seatbelt") return a;
        throw PolicyValidator.Invalid("containment", $"'{a}' and '{b}' cannot be merged", left, "MxcMergeConflict",
            "Merge policies with the same containment, or one of 'process' with one that names a process backend.", NotMerged);
    }

    private static MxcClipboard Clipboard(MxcClipboard a, MxcClipboard b, bool intersect)
    {
        // Read and write are bits; All is both.
        static int Bits(MxcClipboard c) => c switch { MxcClipboard.Read => 1, MxcClipboard.Write => 2, MxcClipboard.All => 3, _ => 0 };
        var bits = intersect ? Bits(a) & Bits(b) : Bits(a) | Bits(b);
        return bits switch { 1 => MxcClipboard.Read, 2 => MxcClipboard.Write, 3 => MxcClipboard.All, _ => MxcClipboard.None };
    }

    private static void Files(MxcPolicy left, MxcPolicy right, bool intersect, MxcPolicy result)
    {
        var a = new FileRuleSet(left);
        var b = new FileRuleSet(right);
        var entries = new List<(string Path, FileAccessLevel Level)>();
        foreach (var path in a.Paths.Concat(b.Paths).Distinct(PathRules.Comparer))
        {
            var (la, da) = a.Evaluate(path);
            var (lb, db) = b.Evaluate(path);
            var level = intersect ? (FileAccessLevel)Math.Min((int)la, (int)lb)
                : da || db ? FileAccessLevel.None
                : (FileAccessLevel)Math.Max((int)la, (int)lb);
            if (level != FileAccessLevel.None) entries.Add((path, level));
            else if (a.IsDenyRule(path) || b.IsDenyRule(path)) entries.Add((path, FileAccessLevel.None));
        }

        foreach (var (path, level) in entries)
        {
            if (level == FileAccessLevel.None) { result.DeniedPaths.Add(path); continue; }
            // Drop a grant that the nearest rule above it already gives.
            var parent = entries.Where(e => !string.Equals(e.Path, path, PathRules.Comparison) && PathRules.IsUnder(path, e.Path))
                .OrderByDescending(e => e.Path.Length).Select(e => (FileAccessLevel?)e.Level).FirstOrDefault();
            if (parent == level) continue;
            (level == FileAccessLevel.Write ? result.ReadWritePaths : result.ReadOnlyPaths).Add(path);
        }

        if (new FileRuleSet(result).HasOwnMounts) KeepLinks(a, b, intersect, result);

        // Keep each deny as it was written too, in case it names a link.
        foreach (var path in left.DeniedPaths.Concat(right.DeniedPaths))
            if (PathRules.Problem(path, out var n) is null && !result.DeniedPaths.Contains(n, PathRules.Comparer))
                result.DeniedPaths.Add(n);
    }

    /// <summary>
    /// The grants above name real folders, and a container built from them lacks the links the inputs wrote. Grant
    /// what the result already grants under the link's name too, when both sides had the link (either, for a union).
    /// </summary>
    private static void KeepLinks(FileRuleSet a, FileRuleSet b, bool intersect, MxcPolicy result)
    {
        var links = new HashSet<string>(PathRules.Comparer);
        foreach (var written in a.Written.Concat(b.Written)) PathRules.Physical(written, links);
        foreach (var link in links.Order(PathRules.Comparer))
        {
            if (!(intersect ? a.Brings(link) && b.Brings(link) : a.Brings(link) || b.Brings(link))) continue;
            var rules = new FileRuleSet(result);
            if (rules.Brings(link) || PathRules.Physical(link) is not { } target) continue;
            foreach (var grant in result.ReadOnlyPaths.Concat(result.ReadWritePaths).ToList())
            {
                var spelled = PathRules.IsUnder(target, grant) ? link
                    : PathRules.IsUnder(grant, target) ? Path.Combine(link, Path.GetRelativePath(target, grant))
                    : null;
                if (spelled is null || PathRules.Physical(spelled) is not { } real) continue;
                var level = rules.Evaluate(real).Level;
                if (level == FileAccessLevel.None) continue;
                var list = level == FileAccessLevel.Write ? result.ReadWritePaths : result.ReadOnlyPaths;
                if (!list.Contains(spelled, PathRules.Comparer)) list.Add(spelled);
            }
        }
    }

    private static void Egress(MxcPolicy left, MxcPolicy right, bool intersect, MxcPolicy result)
    {
        // Deny beats allow, so the denies of both sides always apply.
        result.EgressDeny.AddRange(left.EgressDeny.Concat(right.EgressDeny).Distinct());
        if (!intersect)
        {
            result.EgressAllow.AddRange(left.EgressAllow.Concat(right.EgressAllow).Distinct());
            return;
        }
        if (left.EgressDefaultAllow && right.EgressDefaultAllow) return;
        if (left.EgressDefaultAllow) { result.EgressAllow.AddRange(right.EgressAllow.Distinct()); return; }
        if (right.EgressDefaultAllow) { result.EgressAllow.AddRange(left.EgressAllow.Distinct()); return; }
        foreach (var a in left.EgressAllow)
            foreach (var b in right.EgressAllow)
                if (Overlap(a, b) is { } rule && !result.EgressAllow.Contains(rule))
                    result.EgressAllow.Add(rule);
    }

    private static MxcNetworkRule? Overlap(MxcNetworkRule a, MxcNetworkRule b)
    {
        Cidr.Problem(a.Cidr, out var ca);
        Cidr.Problem(b.Cidr, out var cb);
        MxcNetworkRule narrow;
        Cidr cidr;
        if (ca.Contains(cb)) { narrow = b; cidr = cb; }
        else if (cb.Contains(ca)) { narrow = a; cidr = ca; }
        else return null;

        static string? Normalize(string? p) => p?.ToLowerInvariant() is var l && l == "any" ? null : l;
        var pa = Normalize(a.Protocol);
        var pb = Normalize(b.Protocol);
        if (pa is not null && pb is not null && pa != pb) return null;
        if (a.Port is not null && b.Port is not null && a.Port != b.Port) return null;
        var protocol = pa ?? pb;
        var port = a.Port ?? b.Port;
        // ICMP has no ports, so a port-limited rule on the other side never matched it.
        if (protocol == "icmp" && port is not null) return null;
        var other = ReferenceEquals(narrow, a) ? b : a;
        var host = narrow.HostName ?? (other.Cidr == narrow.Cidr ? other.HostName : null);
        return new MxcNetworkRule(cidr.ToString(), protocol, port, host);
    }

    // ----- sidecar -----

    private static MxcSidecar Sidecar(MxcSidecar a, MxcSidecar b, bool intersect)
    {
        static int Sync(MxcStateSync s) => s switch { MxcStateSync.None => 0, MxcStateSync.HostToContainer => 1, _ => 2 };
        static int Location(MxcUngrantedLocation l) => l switch { MxcUngrantedLocation.Ignore => 2, MxcUngrantedLocation.Warn => 1, _ => 0 };
        static int Looseness(PSLanguageMode m) => m switch
        {
            PSLanguageMode.NoLanguage => 0,
            PSLanguageMode.RestrictedLanguage => 1,
            PSLanguageMode.ConstrainedLanguage => 2,
            _ => 3,
        };
        T Pick<T>(T x, T y, Func<T, int> looseness) => (looseness(x) <= looseness(y)) == intersect ? x : y;

        return new MxcSidecar
        {
            EnvironmentAllow = intersect ? CommonPatterns(a.EnvironmentAllow, b.EnvironmentAllow) : a.EnvironmentAllow.Union(b.EnvironmentAllow).ToList(),
            // Never drop a deny.
            EnvironmentDeny = a.EnvironmentDeny.Union(b.EnvironmentDeny, StringComparer.OrdinalIgnoreCase).ToList(),
            EnvironmentBackflow = intersect ? CommonPatterns(a.EnvironmentBackflow, b.EnvironmentBackflow) : a.EnvironmentBackflow.Union(b.EnvironmentBackflow).ToList(),
            StateSync = Pick(a.StateSync, b.StateSync, Sync),
            OnUngrantedLocation = Pick(a.OnUngrantedLocation, b.OnUngrantedLocation, Location),
            LanguageMode = Pick(a.LanguageMode, b.LanguageMode, Looseness),
            EndpointLanguageMode = Pick(a.EndpointLanguageMode, b.EndpointLanguageMode, Looseness),
            FusionPreference = Fusion(a.FusionPreference, b.FusionPreference, intersect),
        };
    }

    private static MxcFusionPreference? Fusion(MxcFusionPreference? a, MxcFusionPreference? b, bool intersect)
    {
        if (a == b) return a;
        if (intersect)
        {
            if (a == MxcFusionPreference.None || b == MxcFusionPreference.None) return MxcFusionPreference.None;
            if (a == MxcFusionPreference.Proxies || b == MxcFusionPreference.Proxies) return MxcFusionPreference.Proxies;
            return null;
        }
        if (a == MxcFusionPreference.ProxiesAndPureFilters || b == MxcFusionPreference.ProxiesAndPureFilters) return MxcFusionPreference.ProxiesAndPureFilters;
        if (a == MxcFusionPreference.Proxies || b == MxcFusionPreference.Proxies) return MxcFusionPreference.Proxies;
        return null;
    }

    /// <summary>Patterns matching only names that both lists match. May match fewer, never more.</summary>
    private static List<string> CommonPatterns(List<string> a, List<string> b) =>
        a.Where(x => b.Any(y => Covers(y, x))).Concat(b.Where(y => a.Any(x => Covers(x, y)))).Distinct().ToList();

    /// <summary>True when every name matching <paramref name="narrow"/> also matches <paramref name="wide"/>.</summary>
    private static bool Covers(string wide, string narrow)
    {
        if (wide == "*" || string.Equals(wide, narrow, StringComparison.Ordinal)) return true;
        if (narrow.IndexOfAny(new[] { '?', '[', '`' }) >= 0 || wide.IndexOfAny(new[] { '?', '[', '`' }) >= 0) return false;
        // A '*' in the narrow pattern is matched as a literal, which only a '*' in the wide one can absorb.
        // Case as the allow filter treats it: ignored on Windows only.
        var options = WildcardOptions.CultureInvariant | (OperatingSystem.IsWindows() ? WildcardOptions.IgnoreCase : WildcardOptions.None);
        return WildcardPattern.Get(wide, options).IsMatch(narrow);
    }

    // ----- unmodelled sections -----

    private static void Extensions(MxcPolicy left, MxcPolicy right, bool intersect, MxcPolicy result)
    {
        foreach (var name in PolicyValidator.ExtensionSections)
        {
            var a = left.ExtensionJson.TryGetValue(name, out var l) ? JsonNode.Parse(l) : null;
            var b = right.ExtensionJson.TryGetValue(name, out var r) ? JsonNode.Parse(r) : null;
            if (a is null && b is null) continue;
            var merged = name switch
            {
                // Annotations carry no permission; the launch fills 'process'.
                "$schema" or "_comment" or "containerId" => a ?? b,
                "process" => Same(a, b) ? a : null,
                "lifecycle" => Booleans(name, a, b, intersect, allows: new[] { "preservePolicy" }, restricts: new[] { "destroyOnExit" }),
                "fallback" => Booleans(name, a, b, intersect, allows: new[] { "allowDaclMutation" }),
                "telemetry" => Booleans(name, a, b, intersect, allows: new[] { "enabled" }),
                "seatbelt" => Booleans(name, a, b, intersect, allows: new[] { "guiAccess", "keychainAccess", "nestedPty" }, sets: new[] { "extraMachLookups" }),
                "processContainer" => ProcessContainer(left, right, a as JsonObject, b as JsonObject, intersect),
                "runtimeConfig" => Proxy(left, right, a, b, intersect, result),
                // A backend setting on one side only: intersect goes without it, union keeps it.
                _ =>Same(a, b) ? a : a is not null && b is not null ? throw Conflict(name) : intersect ? null : a ?? b,
            };
            if (merged is JsonObject { Count: 0 }) continue;
            if (merged is not null) result.ExtensionJson[name] = PolicyJson.Write(merged, indented: false);
        }
    }

    /// <summary>
    /// A proxy is the container's only way out. Against a side with no limit on egress, the proxy is the limit that
    /// stays. Any other side has limits the proxy does not carry, so nothing goes out.
    /// </summary>
    private static JsonNode? Proxy(MxcPolicy left, MxcPolicy right, JsonNode? a, JsonNode? b, bool intersect, MxcPolicy result)
    {
        if (Same(a, b)) return a;
        if (a is not null && b is not null) throw Conflict("runtimeConfig");
        var one = a ?? b;
        if (!intersect) return one;
        if (one?["networkProxy"] is null) return null;
        var other = a is null ? left : right;
        if (other.EgressDefaultAllow && other.EgressDeny.Count == 0) return one;
        result.EgressDefaultAllow = false;
        result.EgressAllow.Clear();
        return null;
    }

    private static JsonNode? ProcessContainer(MxcPolicy left, MxcPolicy right, JsonObject? a, JsonObject? b, bool intersect)
    {
        a ??= new();
        b ??= new();
        var result = new JsonObject();
        foreach (var key in a.Select(p => p.Key).Union(b.Select(p => p.Key)).ToList())
        {
            var x = a[key];
            var y = b[key];
            var field = "processContainer." + key;
            JsonNode? value = key switch
            {
                "leastPrivilege" => JsonValue.Create(Flag(x) == true || Flag(y) == true ? intersect || (Flag(x) == true && Flag(y) == true) : false),
                "ui" => Booleans(field, x, y, intersect, allows: new[] { "desktopSystemControl", "ime" }),
                "filesystem" => Enumerate(left, right, x, y, intersect),
                _ => Same(x, y) ? x : x is not null && y is not null ? throw Conflict(field) : intersect ? null : x ?? y,
            };
            if (value is JsonObject { Count: 0 }) continue;
            if (value is not null) result[key] = value.DeepClone();
        }
        return result;
    }

    private static JsonNode Enumerate(MxcPolicy left, MxcPolicy right, JsonNode? x, JsonNode? y, bool intersect)
    {
        static List<string> Paths(JsonNode? n) =>
            (n?["enumeratePaths"] as JsonArray)?.Select(p => p!.GetValue<string>()).ToList() ?? new();
        var a = Paths(x);
        var b = Paths(y);
        static string? Real(string path) => PathRules.Problem(path, out var n) is null ? PathRules.Physical(n) : null;

        // A path survives an intersection when the other side lets it be listed, by an enumerate rule or a read grant.
        static bool Lists(MxcPolicy policy, List<string> enumerate, string full)
        {
            var (level, denied) = new FileRuleSet(policy).Evaluate(full);
            return !denied && (level != FileAccessLevel.None || enumerate.Any(e => Real(e) is { } r && PathRules.IsUnder(full, r)));
        }

        // It survives a union unless the other side denies it, so that a union never weakens a deny.
        static bool NotDenied(MxcPolicy policy, string path) =>
            policy.DeniedPaths.Count == 0 || (Real(path) is { } full && !new FileRuleSet(policy).Evaluate(full).Denied);

        // An intersection names real folders, as it does for grants.
        var merged = intersect
            ? a.Select(Real).OfType<string>().Where(p => Lists(right, b, p))
                .Concat(b.Select(Real).OfType<string>().Where(p => Lists(left, a, p)))
            : a.Where(p => NotDenied(right, p)).Concat(b.Where(p => NotDenied(left, p)));
        var paths = merged.Distinct(PathRules.Comparer).ToList();
        var result = new JsonObject();
        if (paths.Count > 0) result["enumeratePaths"] = new JsonArray(paths.Select(p => (JsonNode?)JsonValue.Create(p)).ToArray());
        return result;
    }

    /// <summary>
    /// An object of switches. <paramref name="allows"/> widen when true and are off when left out;
    /// <paramref name="restricts"/> narrow when true and are on when left out.
    /// </summary>
    private static JsonObject Booleans(string section, JsonNode? a, JsonNode? b, bool intersect,
        string[]? allows = null, string[]? restricts = null, string[]? sets = null)
    {
        var x = a as JsonObject ?? new();
        var y = b as JsonObject ?? new();
        var result = new JsonObject();
        foreach (var key in x.Select(p => p.Key).Union(y.Select(p => p.Key)).ToList())
        {
            if (allows?.Contains(key) == true)
                result[key] = Both(intersect, Flag(x[key]) == true, Flag(y[key]) == true);
            else if (restricts?.Contains(key) == true)
                result[key] = Both(!intersect, Flag(x[key]) != false, Flag(y[key]) != false);
            else if (sets?.Contains(key) == true)
            {
                static IEnumerable<string> Items(JsonNode? n) => (n as JsonArray)?.Select(i => i!.ToJsonString()) ?? Enumerable.Empty<string>();
                var items = intersect ? Items(x[key]).Intersect(Items(y[key])) : Items(x[key]).Union(Items(y[key]));
                result[key] = new JsonArray(items.Select(i => JsonNode.Parse(i)).ToArray());
            }
            else if (Same(x[key], y[key])) result[key] = x[key]?.DeepClone();
            else if (x[key] is not null && y[key] is not null) throw Conflict($"{section}.{key}");
            else if (!intersect) result[key] = (x[key] ?? y[key])!.DeepClone();
        }
        return result;
    }

    private static bool? Flag(JsonNode? n) => n is JsonValue v && v.TryGetValue(out bool b) ? b : null;

    private static bool Same(JsonNode? a, JsonNode? b) => JsonNode.DeepEquals(a, b);

    private static MxcException Conflict(string field) =>
        PolicyValidator.Invalid(field, "differs between the policies and has no safe combination", errorId: "MxcMergeConflict",
            next: $"Make {field} the same in both policies, or leave it out of one.", goal: NotMerged);

    private const string NotMerged = "The MXC policies were not merged";
}
