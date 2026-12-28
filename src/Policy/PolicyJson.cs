using System.Management.Automation;
using System.Text.Encodings.Web;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace Microsoft.PowerShell.Mxc;

/// <summary>The MXC 1.0.0 document and the PowerShell sidecar. Reading is strict: nothing is silently ignored.</summary>
internal static class PolicyJson
{
    private static readonly JsonSerializerOptions s_indented = new() { WriteIndented = true, Encoder = JavaScriptEncoder.UnsafeRelaxedJsonEscaping };
    private static readonly JsonSerializerOptions s_compact = new() { Encoder = JavaScriptEncoder.UnsafeRelaxedJsonEscaping };

    public static string Write(JsonNode node, bool indented) => node.ToJsonString(indented ? s_indented : s_compact);

    // ----- writing -----

    /// <param name="canonical">Sorted and de-duplicated, for hashing: rule order does not matter.</param>
    public static JsonObject Document(MxcPolicy policy, MxcProcessSpec? process, bool canonical = false)
    {
        var doc = new JsonObject { ["version"] = policy.Version, ["containment"] = policy.Containment.ToLowerInvariant() };

        var filesystem = new JsonObject();
        AddPaths(filesystem, "readonlyPaths", policy.ReadOnlyPaths, canonical);
        AddPaths(filesystem, "readwritePaths", policy.ReadWritePaths, canonical);
        AddPaths(filesystem, "deniedPaths", policy.DeniedPaths, canonical);
        if (filesystem.Count > 0) doc["filesystem"] = filesystem;

        var egress = new JsonObject { ["default"] = Action(policy.EgressDefaultAllow) };
        if (policy.EgressAllow.Count > 0) egress["allow"] = Rules(policy.EgressAllow, canonical);
        if (policy.EgressDeny.Count > 0) egress["deny"] = Rules(policy.EgressDeny, canonical);
        doc["network"] = new JsonObject
        {
            ["egress"] = egress,
            ["ingress"] = new JsonObject { ["default"] = Action(policy.IngressDefaultAllow), ["hostLoopback"] = Action(policy.HostLoopbackAllow) },
        };
        doc["ui"] = new JsonObject
        {
            ["disable"] = policy.UiDisable,
            ["clipboard"] = policy.Clipboard.ToString().ToLowerInvariant(),
            ["injection"] = policy.UiInjection,
        };

        foreach (var name in PolicyValidator.ExtensionSections)
        {
            if (name == "processContainer" || (name == "process" && process is not null)) continue;
            if (policy.ExtensionJson.TryGetValue(name, out var json)) doc[name] = canonical ? Sorted(JsonNode.Parse(json)) : JsonNode.Parse(json);
        }

        var container = policy.ExtensionJson.TryGetValue("processContainer", out var pc) ? (JsonObject)JsonNode.Parse(pc)! : new JsonObject();
        if (policy.Capabilities.Count > 0)
        {
            IEnumerable<string> names = policy.Capabilities;
            if (canonical) names = names.Distinct(StringComparer.OrdinalIgnoreCase).OrderBy(n => n, StringComparer.OrdinalIgnoreCase);
            container["capabilities"] = Strings(names);
        }
        if (container.Count > 0) doc["processContainer"] = canonical ? Sorted(container) : container;

        if (process is not null)
        {
            var p = new JsonObject { ["commandLine"] = process.CommandLine };
            if (!string.IsNullOrEmpty(process.WorkingDirectory)) p["cwd"] = process.WorkingDirectory;
            p["env"] = Strings(process.Environment.OrderBy(e => e.Key, StringComparer.Ordinal).Select(e => $"{e.Key}={e.Value}"));
            p["inheritDefaultEnv"] = false;
            if (process.TimeoutMilliseconds > 0) p["timeout"] = process.TimeoutMilliseconds;
            doc["process"] = p;
        }
        return doc;
    }

    public static JsonObject Sidecar(MxcPolicy policy, bool canonical = false)
    {
        var s = policy.Sidecar;
        IEnumerable<string> Order(IEnumerable<string> values) =>
            canonical ? values.Distinct(StringComparer.Ordinal).OrderBy(v => v, StringComparer.Ordinal) : values;

        var doc = new JsonObject();
        if (!canonical && policy.Name is not null) doc["name"] = policy.Name;
        doc["environment"] = new JsonObject { ["allow"] = Strings(Order(s.EnvironmentAllow)), ["deny"] = Strings(Order(s.EnvironmentDeny)) };
        doc["stateSync"] = s.StateSync.ToString();
        doc["onUngrantedLocation"] = s.OnUngrantedLocation.ToString();
        doc["environmentBackflow"] = Strings(Order(s.EnvironmentBackflow));
        doc["languageMode"] = s.LanguageMode.ToString();
        doc["endpointLanguageMode"] = s.EndpointLanguageMode.ToString();
        if (s.FusionPreference is { } fusion) doc["fusionPreference"] = fusion.ToString();

        var names = policy.EgressAllow.Select(r => (List: "allow", Rule: r)).Concat(policy.EgressDeny.Select(r => (List: "deny", Rule: r)))
            .Where(x => x.Rule.HostName is not null)
            .Select(x => new[] { x.List, x.Rule.Cidr, Protocol(x.Rule) ?? "", x.Rule.Port?.ToString(System.Globalization.CultureInfo.InvariantCulture) ?? "", x.Rule.HostName! });
        if (canonical) names = names.OrderBy(n => string.Join('|', n), StringComparer.Ordinal);
        var hostNames = new JsonArray();
        foreach (var n in names)
        {
            var entry = new JsonObject { ["list"] = n[0], ["cidr"] = n[1] };
            if (n[2].Length > 0) entry["protocol"] = n[2];
            if (n[3].Length > 0) entry["port"] = int.Parse(n[3], System.Globalization.CultureInfo.InvariantCulture);
            entry["hostName"] = n[4];
            hostNames.Add((JsonNode)entry);
        }
        if (hostNames.Count > 0) doc["hostNames"] = hostNames;
        return doc;
    }

    private static string Action(bool allow) => allow ? "allow" : "deny";

    private static string? Protocol(MxcNetworkRule rule)
    {
        var p = rule.Protocol?.ToLowerInvariant();
        return p == "any" ? null : p;
    }

    private static JsonArray Strings(IEnumerable<string> values)
    {
        var array = new JsonArray();
        foreach (var v in values) array.Add((JsonNode?)JsonValue.Create(v));
        return array;
    }

    private static void AddPaths(JsonObject target, string name, List<string> paths, bool canonical)
    {
        var normalized = paths.Select(p => PathRules.Problem(p, out var n, allowRoot: true) is null ? n : p);
        if (canonical)
        {
            if (!OperatingSystem.IsLinux()) normalized = normalized.Select(p => p.ToUpperInvariant());
            normalized = normalized.OrderBy(p => p, StringComparer.Ordinal);
        }
        var list = normalized.Distinct(PathRules.Comparer).ToList();
        if (list.Count > 0) target[name] = Strings(list);
    }

    private static JsonArray Rules(List<MxcNetworkRule> rules, bool canonical)
    {
        var items = rules.Select(r => (Cidr: CanonicalCidr(r.Cidr), Protocol: Protocol(r), r.Port)).Distinct();
        if (canonical) items = items.OrderBy(r => r.Cidr, StringComparer.Ordinal).ThenBy(r => r.Protocol, StringComparer.Ordinal).ThenBy(r => r.Port);
        var array = new JsonArray();
        foreach (var (cidr, protocol, port) in items)
        {
            var rule = new JsonObject { ["to"] = new JsonArray((JsonNode)new JsonObject { ["cidr"] = cidr }) };
            if (protocol is not null || port is not null)
            {
                var selector = new JsonObject();
                if (protocol is not null) selector["protocol"] = protocol;
                if (port is not null) selector["port"] = port.Value;
                rule["ports"] = new JsonArray((JsonNode)selector);
            }
            array.Add((JsonNode)rule);
        }
        return array;
    }

    private static string CanonicalCidr(string text) => Cidr.Problem(text, out var cidr) is null ? cidr.ToString() : text;

    private static JsonNode? Sorted(JsonNode? node) => node switch
    {
        JsonObject o => new JsonObject(o.OrderBy(p => p.Key, StringComparer.Ordinal).Select(p => KeyValuePair.Create(p.Key, Sorted(p.Value)))),
        JsonArray a => new JsonArray(a.Select(Sorted).ToArray()),
        _ => node?.DeepClone(),
    };

    // ----- reading -----

    public static MxcPolicy Parse(string json)
    {
        using var document = ParseStrict(json, "policy");
        var root = document.RootElement;
        var policy = new MxcPolicy { Version = "" };
        foreach (var p in Members(root, "policy"))
        {
            switch (p.Name)
            {
                case "version": policy.Version = Text(p.Value, "version"); break;
                case "containment": policy.Containment = Text(p.Value, "containment"); break;
                case "filesystem": ReadFilesystem(p.Value, policy); break;
                case "network": ReadNetwork(p.Value, policy); break;
                case "ui": ReadUi(p.Value, policy); break;
                case "processContainer": ReadProcessContainer(p.Value, policy); break;
                default:
                    if (!PolicyValidator.ExtensionSections.Contains(p.Name)) throw Unknown(p.Name);
                    policy.ExtensionJson[p.Name] = p.Value.GetRawText();
                    break;
            }
        }
        // MXC spells containment in lower case and rejects anything else.
        if (policy.Version == PolicyValidator.SchemaVersion && policy.Containment != policy.Containment.ToLowerInvariant())
            throw PolicyValidator.Invalid("containment", $"'{policy.Containment}' must be lower case");
        PolicyValidator.Validate(policy);
        return policy;
    }

    public static void ReadSidecar(string json, MxcPolicy policy)
    {
        using var document = ParseStrict(json, "powershell");
        var s = policy.Sidecar;
        var hostNames = new List<(string List, string Cidr, string? Protocol, int? Port, string HostName)>();
        foreach (var p in Members(document.RootElement, "powershell"))
        {
            var field = "powershell." + p.Name;
            switch (p.Name)
            {
                case "name": policy.Name = Text(p.Value, field); break;
                case "environment":
                    foreach (var e in Members(p.Value, field))
                    {
                        if (e.Name == "allow") s.EnvironmentAllow = TextList(e.Value, field + ".allow");
                        else if (e.Name == "deny") s.EnvironmentDeny = TextList(e.Value, field + ".deny");
                        else throw Unknown($"{field}.{e.Name}");
                    }
                    break;
                case "stateSync": s.StateSync = Named<MxcStateSync>(p.Value, field); break;
                case "onUngrantedLocation": s.OnUngrantedLocation = Named<MxcUngrantedLocation>(p.Value, field); break;
                case "environmentBackflow": s.EnvironmentBackflow = TextList(p.Value, field); break;
                case "languageMode": s.LanguageMode = Named<PSLanguageMode>(p.Value, field); break;
                case "endpointLanguageMode": s.EndpointLanguageMode = Named<PSLanguageMode>(p.Value, field); break;
                case "fusionPreference":
                    s.FusionPreference = p.Value.ValueKind == JsonValueKind.Null ? null : Named<MxcFusionPreference>(p.Value, field);
                    break;
                case "hostNames":
                    foreach (var item in Items(p.Value, field))
                    {
                        string list = "allow", cidr = "", host = "";
                        string? protocol = null;
                        int? port = null;
                        foreach (var e in Members(item, field))
                        {
                            if (e.Name == "list") list = Text(e.Value, field + ".list");
                            else if (e.Name == "cidr") cidr = Text(e.Value, field + ".cidr");
                            else if (e.Name == "protocol") protocol = Text(e.Value, field + ".protocol");
                            else if (e.Name == "port") port = Number(e.Value, field + ".port");
                            else if (e.Name == "hostName") host = Text(e.Value, field + ".hostName");
                            else throw Unknown($"{field}.{e.Name}");
                        }
                        hostNames.Add((list, cidr, protocol, port, host));
                    }
                    break;
                default: throw Unknown(field);
            }
        }
        // Names are labels on rules the MXC document already has; they can never add one.
        foreach (var (list, cidr, protocol, port, host) in hostNames)
        {
            var rules = list == "deny" ? policy.EgressDeny : policy.EgressAllow;
            for (var i = 0; i < rules.Count; i++)
                if (rules[i].Cidr == cidr && Protocol(rules[i]) == protocol && rules[i].Port == port)
                    rules[i] = rules[i] with { HostName = host };
        }
        PolicyValidator.Validate(policy);
    }

    private static void ReadFilesystem(JsonElement element, MxcPolicy policy)
    {
        foreach (var p in Members(element, "filesystem"))
        {
            var target = p.Name switch
            {
                "readonlyPaths" => policy.ReadOnlyPaths,
                "readwritePaths" => policy.ReadWritePaths,
                "deniedPaths" => policy.DeniedPaths,
                _ => throw Unknown("filesystem." + p.Name),
            };
            target.AddRange(TextList(p.Value, "filesystem." + p.Name));
        }
    }

    private static void ReadNetwork(JsonElement element, MxcPolicy policy)
    {
        foreach (var p in Members(element, "network"))
        {
            if (p.Name == "egress")
            {
                foreach (var e in Members(p.Value, "network.egress"))
                {
                    if (e.Name == "default") policy.EgressDefaultAllow = Allow(e.Value, "network.egress.default");
                    else if (e.Name == "allow") ReadRules(e.Value, "network.egress.allow", policy.EgressAllow);
                    else if (e.Name == "deny") ReadRules(e.Value, "network.egress.deny", policy.EgressDeny);
                    else throw Unknown("network.egress." + e.Name);
                }
            }
            else if (p.Name == "ingress")
            {
                foreach (var e in Members(p.Value, "network.ingress"))
                {
                    if (e.Name == "default") policy.IngressDefaultAllow = Allow(e.Value, "network.ingress.default");
                    else if (e.Name == "hostLoopback") policy.HostLoopbackAllow = Allow(e.Value, "network.ingress.hostLoopback");
                    else throw Unknown("network.ingress." + e.Name);
                }
            }
            else throw Unknown("network." + p.Name);
        }
    }

    private static void ReadRules(JsonElement element, string field, List<MxcNetworkRule> target)
    {
        var index = 0;
        foreach (var item in Items(element, field))
        {
            var at = $"{field}[{index++}]";
            List<Cidr>? peers = null;
            List<(string? Protocol, int? Port)>? ports = null;
            foreach (var p in Members(item, at))
            {
                if (p.Name == "to")
                {
                    peers = new();
                    var j = 0;
                    foreach (var peer in Items(p.Value, at + ".to")) peers.AddRange(ReadPeer(peer, $"{at}.to[{j++}]"));
                    if (j == 0) throw PolicyValidator.Invalid(at + ".to", "must not be empty");
                }
                else if (p.Name == "ports")
                {
                    ports = new();
                    var j = 0;
                    foreach (var selector in Items(p.Value, at + ".ports")) ports.Add(ReadPort(selector, $"{at}.ports[{j++}]"));
                    if (j == 0) throw PolicyValidator.Invalid(at + ".ports", "must not be empty");
                }
                else throw Unknown($"{at}.{p.Name}");
            }
            // An omitted 'to' matches both IP families.
            peers ??= new() { new Cidr(false, 0, 0), new Cidr(true, 0, 0) };
            ports ??= new() { (null, null) };
            foreach (var peer in peers)
                foreach (var (protocol, port) in ports)
                    target.Add(new MxcNetworkRule(peer.ToString(), protocol, port));
        }
    }

    private static List<Cidr> ReadPeer(JsonElement element, string field)
    {
        Cidr? block = null;
        var excluded = new List<Cidr>();
        foreach (var p in Members(element, field))
        {
            if (p.Name == "cidr") block = ReadCidr(p.Value, field + ".cidr");
            else if (p.Name == "except") excluded.AddRange(Items(p.Value, field + ".except").Select(x => ReadCidr(x, field + ".except")));
            else throw Unknown($"{field}.{p.Name}");
        }
        var result = new List<Cidr> { block ?? throw PolicyValidator.Invalid(field + ".cidr", "is missing") };
        // 'except' is rewritten as the blocks that remain, which means the same thing.
        foreach (var x in excluded)
        {
            if (!block.Value.Contains(x)) throw PolicyValidator.Invalid(field + ".except", $"'{x}' is not inside '{block}'");
            result = result.SelectMany(b => b.Subtract(x)).ToList();
        }
        return result;
    }

    private static Cidr ReadCidr(JsonElement element, string field)
    {
        var text = Text(element, field);
        var problem = Cidr.Problem(text, out var cidr);
        return problem is null ? cidr : throw PolicyValidator.Invalid(field, $"'{text}' {problem}");
    }

    private static (string?, int?) ReadPort(JsonElement element, string field)
    {
        string? protocol = null;
        int? port = null;
        foreach (var p in Members(element, field))
        {
            if (p.Name == "protocol") protocol = Text(p.Value, field + ".protocol");
            else if (p.Name == "port") port = Number(p.Value, field + ".port");
            else if (p.Name == "endPort") throw PolicyValidator.Invalid(field + ".endPort", "port ranges are not supported; list the ports");
            else throw Unknown($"{field}.{p.Name}");
        }
        return (protocol == "any" ? null : protocol, port);
    }

    private static void ReadUi(JsonElement element, MxcPolicy policy)
    {
        foreach (var p in Members(element, "ui"))
        {
            if (p.Name == "disable") policy.UiDisable = Flag(p.Value, "ui.disable");
            else if (p.Name == "injection") policy.UiInjection = Flag(p.Value, "ui.injection");
            else if (p.Name == "clipboard") policy.Clipboard = Named<MxcClipboard>(p.Value, "ui.clipboard", lowerCase: true);
            else throw Unknown("ui." + p.Name);
        }
    }

    private static void ReadProcessContainer(JsonElement element, MxcPolicy policy)
    {
        var rest = new JsonObject();
        foreach (var p in Members(element, "processContainer"))
        {
            if (p.Name == "capabilities") policy.Capabilities.AddRange(TextList(p.Value, "processContainer.capabilities"));
            else rest[p.Name] = JsonNode.Parse(p.Value.GetRawText());
        }
        if (rest.Count > 0) policy.ExtensionJson["processContainer"] = Write(rest, indented: false);
    }

    private static MxcException Unknown(string field)
    {
        var hint = field switch
        {
            "network.allowedHosts" or "network.blockedHosts" => "is retired; use network.egress allow and deny CIDR rules",
            "network.defaultPolicy" => "is retired; use network.egress.default",
            _ => "is not a known field",
        };
        return PolicyValidator.Invalid(field, hint, next: $"Remove \"{field}\" from the policy file, or correct its spelling.");
    }

    public static JsonDocument ParseStrict(string json, string what)
    {
        JsonDocument document;
        try { document = JsonDocument.Parse(json); }
        catch (JsonException e)
        {
            var file = what == "powershell" ? "the .ps.json file" : "the policy file";
            throw PolicyValidator.Invalid(what, "is not valid JSON: " + e.Message, next: $"Correct the JSON in {file} at the line and position given.", inner: e);
        }
        try { RejectDuplicates(document.RootElement, what); }
        catch { document.Dispose(); throw; }
        return document;
    }

    // Two parsers may pick different copies of a repeated key, so a repeated key is refused.
    private static void RejectDuplicates(JsonElement element, string path)
    {
        if (element.ValueKind == JsonValueKind.Object)
        {
            var seen = new HashSet<string>(StringComparer.Ordinal);
            foreach (var p in element.EnumerateObject())
            {
                if (!seen.Add(p.Name)) throw PolicyValidator.Invalid($"{path}.{p.Name}", "appears twice");
                RejectDuplicates(p.Value, $"{path}.{p.Name}");
            }
        }
        else if (element.ValueKind == JsonValueKind.Array)
        {
            foreach (var item in element.EnumerateArray()) RejectDuplicates(item, path);
        }
    }

    // The kind of what was found, never its text: it may be anything that was put in the file.
    private static MxcException Wrong(JsonElement e, string field, string wanted) =>
        PolicyValidator.Invalid(field, $"must be {wanted}, not {e.ValueKind.ToString().ToLowerInvariant()}");

    private static IEnumerable<JsonProperty> Members(JsonElement e, string field) =>
        e.ValueKind == JsonValueKind.Object ? e.EnumerateObject() : throw Wrong(e, field, "an object");

    private static IEnumerable<JsonElement> Items(JsonElement e, string field) =>
        e.ValueKind == JsonValueKind.Array ? e.EnumerateArray() : throw Wrong(e, field, "an array");

    private static string Text(JsonElement e, string field) =>
        e.ValueKind == JsonValueKind.String ? e.GetString()! : throw Wrong(e, field, "a string");

    private static List<string> TextList(JsonElement e, string field) => Items(e, field).Select(x => Text(x, field)).ToList();

    private static int Number(JsonElement e, string field) =>
        e.ValueKind == JsonValueKind.Number && e.TryGetInt32(out var n) ? n : throw Wrong(e, field, "a whole number");

    private static bool Flag(JsonElement e, string field) => e.ValueKind switch
    {
        JsonValueKind.True => true,
        JsonValueKind.False => false,
        _ => throw Wrong(e, field, "true or false"),
    };

    private static bool Allow(JsonElement e, string field) => Text(e, field) switch
    {
        "allow" => true,
        "deny" => false,
        var other => throw PolicyValidator.Invalid(field, $"'{other}' is not 'allow' or 'deny'"),
    };

    // Enum.TryParse also takes numbers; only the names are accepted.
    private static T Named<T>(JsonElement e, string field, bool lowerCase = false) where T : struct, Enum
    {
        var text = Text(e, field);
        foreach (var value in Enum.GetValues<T>())
        {
            var name = value.ToString()!;
            if (text == (lowerCase ? name.ToLowerInvariant() : name)) return value;
        }
        var names = string.Join(", ", Enum.GetNames<T>().Select(n => lowerCase ? n.ToLowerInvariant() : n));
        throw PolicyValidator.Invalid(field, $"'{text}' is not one of {names}");
    }
}
