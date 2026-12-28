using System.Globalization;
using System.Management.Automation;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace Microsoft.PowerShell.Mxc.ProxyGeneration;

/// <summary>
/// The metadata document after validation. The document comes from a container or a module package, so it is hostile:
/// every string is checked here, and nothing downstream sees a value that did not pass.
/// </summary>
public sealed class ProxyMetadata
{
    public const int MaxDocumentChars = 64 * 1024 * 1024;
    private const int MaxCommands = 20000, MaxParameters = 1000, MaxListItems = 5000;

    public string Name { get; private init; } = "";
    public Version Version { get; private init; } = new(0, 0);
    public Guid Guid { get; private init; }
    public List<ProxyCommand> Commands { get; } = new();
    public List<ProxyScriptProperty> ScriptProperties { get; } = new();
    /// <summary>Aliases left out, and why.</summary>
    public List<string> Skipped { get; } = new();

    public static ProxyMetadata Parse(string json)
    {
        if (json.Length > MaxDocumentChars) throw Bad("document", $"it has {json.Length} characters, more than {MaxDocumentChars}");
        try
        {
            using var doc = JsonDocument.Parse(json, new JsonDocumentOptions { MaxDepth = 16 });
            return Read(doc.RootElement);
        }
        catch (JsonException e) { throw new MxcException("MxcMetadataInvalid", $"The module metadata is not valid JSON{At(e)}. The server in the container writes it, so check what the module changes or prints while it is imported.", inner: e); }
        // A lone surrogate, raw or escaped.
        catch (Exception e) when (e is InvalidOperationException or ArgumentException) { throw new MxcException("MxcMetadataInvalid", "The module metadata holds text that is not valid Unicode. Look for half of a surrogate pair in the names, values and help of the module's commands, and correct it.", inner: e); }
    }

    /// <summary>Where the JSON goes wrong. Its message is left out: the text is a container's.</summary>
    private static string At(Exception e) => e is JsonException { LineNumber: { } line } j ? $" (line {line + 1}, byte {j.BytePositionInLine + 1})" : "";

    private static ProxyMetadata Read(JsonElement root)
    {
        Expect(root, JsonValueKind.Object, "document");
        if (!root.TryGetProperty("schema", out var schema) || schema.ValueKind != JsonValueKind.Number || !schema.TryGetInt32(out var s) || s != 1)
            throw Bad("schema", "it is missing or not 1, the only one supported");
        if (!root.TryGetProperty("module", out var module)) throw Bad("module", "it is missing");
        Expect(module, JsonValueKind.Object, "module");
        if (!Version.TryParse(Text(module, "version"), out var version)) throw Bad("module.version", $"{Names.Show(Text(module, "version"))} is not a version");
        var guidText = Text(module, "guid");
        var guid = Guid.Empty;
        if (!string.IsNullOrEmpty(guidText) && !Guid.TryParse(guidText, out guid)) throw Bad("module.guid", $"{Names.Show(guidText)} is not a GUID");
        var result = new ProxyMetadata { Name = Names.Require(Names.Module, Text(module, "name"), "module.name"), Version = version, Guid = guid };

        var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        foreach (var item in Items(root, "commands", MaxCommands))
        {
            var command = ProxyCommand.Read(item);
            if (!seen.Add(command.Name)) throw Bad("commands.name", $"'{command.Name}' appears twice");
            result.Commands.Add(command);
        }
        var byName = result.Commands.ToDictionary(c => c.Name, StringComparer.OrdinalIgnoreCase);
        foreach (var item in Items(root, "aliases", MaxCommands))
        {
            Expect(item, JsonValueKind.Object, "aliases");
            var name = Names.Require(Names.CommandAlias, Text(item, "name"), "aliases.name");
            var target = Names.Require(Names.Command, Text(item, "target"), "aliases.target");
            if (!byName.TryGetValue(target, out var command)) result.Skipped.Add($"{name}: its target '{target}' is not a command of this module");
            else if (seen.Add(name)) command.CommandAliases.Add(name);
        }
        foreach (var item in Items(root, "scriptProperties", MaxCommands))
        {
            Expect(item, JsonValueKind.Object, "scriptProperties");
            result.ScriptProperties.Add(new(Names.Require(Names.TypeName, Text(item, "typeName"), "scriptProperties.typeName"),
                Names.RequireText(Text(item, "name"), "scriptProperties.name")));
        }
        return result;
    }

    /// <summary>Validates a list of parameters, as returned for dynamic parameters.</summary>
    public static List<ProxyParameter> ParseParameters(string json)
    {
        if (json.Length > MaxDocumentChars) throw Bad("dynamic parameters", $"the answer has {json.Length} characters, more than {MaxDocumentChars}");
        try
        {
            using var doc = JsonDocument.Parse(json, new JsonDocumentOptions { MaxDepth = 16 });
            return ReadParameters(doc.RootElement, supportsShouldProcess: true);
        }
        catch (Exception e) when (e is JsonException or InvalidOperationException or ArgumentException)
        {
            throw new MxcException("MxcMetadataInvalid", $"The container's answer is not valid JSON{At(e)}.", inner: e);
        }
    }

    internal static List<ProxyParameter> ReadParameters(JsonElement array, bool supportsShouldProcess)
    {
        var result = new List<ProxyParameter>();
        var used = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        foreach (var item in Items(array, "parameters", MaxParameters))
        {
            var p = ProxyParameter.Read(item);
            if (Names.IsCommonParameter(p.Name, supportsShouldProcess)) continue; // CmdletBinding supplies it.
            foreach (var n in p.Aliases.Prepend(p.Name))
            {
                if (!used.Add(n) || Names.IsCommonParameter(n, supportsShouldProcess))
                    throw Bad("parameters.name", $"'{n}' names more than one parameter");
            }
            result.Add(p);
        }
        return result;
    }

    internal static MxcException Bad(string where, string why) =>
        new("MxcMetadataInvalid", $"The module metadata was refused: {where}: {why}. Correct that in the module.", where);

    internal static void Expect(JsonElement e, JsonValueKind kind, string where)
    {
        if (e.ValueKind != kind) throw Bad(where, $"expected {kind}, found {e.ValueKind}");
    }

    internal static bool Has(JsonElement e, string name, out JsonElement value) =>
        e.TryGetProperty(name, out value) && value.ValueKind != JsonValueKind.Null;

    internal static string? Text(JsonElement e, string name)
    {
        if (!Has(e, name, out var v)) return null;
        Expect(v, JsonValueKind.String, name);
        return v.GetString();
    }

    internal static bool Flag(JsonElement e, string name, bool missing = false)
    {
        if (!Has(e, name, out var v)) return missing;
        return v.ValueKind switch { JsonValueKind.True => true, JsonValueKind.False => false, _ => throw Bad(name, $"expected true or false, found {v.ValueKind}") };
    }

    internal static IEnumerable<JsonElement> Items(JsonElement e, string name, int max)
    {
        var v = e;
        if (e.ValueKind == JsonValueKind.Object && !Has(e, name, out v)) yield break;
        Expect(v, JsonValueKind.Array, name);
        if (v.GetArrayLength() > max) throw Bad(name, $"it has {v.GetArrayLength()} items, more than {max}");
        foreach (var item in v.EnumerateArray()) yield return item;
    }

    internal static List<string> Strings(JsonElement e, string name, Func<string?, string> check)
    {
        var list = new List<string>();
        foreach (var item in Items(e, name, MaxListItems))
        {
            Expect(item, JsonValueKind.String, name);
            list.Add(check(item.GetString()));
        }
        return list;
    }
}

public sealed record ProxyScriptProperty(string TypeName, string Name);

public sealed class ProxyCommand
{
    /// <summary>Added to the proxy of a simple function, which takes $input and $args without declaring them.</summary>
    public const string InputParameter = "MxcInputObject", ArgumentsParameter = "MxcArguments";

    public string Name { get; private init; } = "";
    public bool IsCmdlet { get; private init; }
    public string? DefaultParameterSet { get; private init; }
    public bool SupportsShouldProcess { get; private init; }
    public string ConfirmImpact { get; private init; } = "Medium";
    public bool PositionalBinding { get; private init; }
    public List<string> OutputTypes { get; private init; } = new();
    public bool HasDynamicParameters { get; private init; }
    public bool NoFusion { get; private init; }
    public bool IsAdvanced { get; private init; }
    public List<ProxyParameter> Parameters { get; private init; } = new();
    public List<string> CommandAliases { get; } = new();
    public ProxyHelp? Help { get; private init; }

    /// <summary>Parameters supplied by the dynamicparam block: truly dynamic ones, and names a script function cannot declare.</summary>
    public IEnumerable<ProxyParameter> LateParameters => Parameters.Where(p => p.IsDynamic || Names.IsReservedVariable(p.Name));
    public IEnumerable<ProxyParameter> DeclaredParameters => Parameters.Where(p => !p.IsDynamic && !Names.IsReservedVariable(p.Name));

    internal static ProxyCommand Read(JsonElement e)
    {
        ProxyMetadata.Expect(e, JsonValueKind.Object, "commands");
        var name = Names.Require(Names.Command, ProxyMetadata.Text(e, "name"), "commands.name");
        var kind = ProxyMetadata.Text(e, "kind");
        if (kind is null || !(kind.Equals("Cmdlet", StringComparison.OrdinalIgnoreCase) || kind.Equals("Function", StringComparison.OrdinalIgnoreCase) || kind.Equals("Filter", StringComparison.OrdinalIgnoreCase)))
            throw ProxyMetadata.Bad("commands.kind", $"'{name}' has the kind {Names.Show(kind)}, not Cmdlet, Function or Filter");
        var impact = ProxyMetadata.Text(e, "confirmImpact") ?? "Medium";
        if (!Enum.TryParse<ConfirmImpact>(impact, true, out var parsed) || !Enum.IsDefined(parsed)) throw ProxyMetadata.Bad("commands.confirmImpact", $"'{name}' has {Names.Show(impact)}, not one of {string.Join(", ", Enum.GetNames<ConfirmImpact>())}");
        var set = ProxyMetadata.Text(e, "defaultParameterSet");
        var should = ProxyMetadata.Flag(e, "supportsShouldProcess");
        var advanced = ProxyMetadata.Flag(e, "isAdvanced", missing: true);
        var parameters = ProxyMetadata.Has(e, "parameters", out var p) ? ProxyMetadata.ReadParameters(p, should) : new();
        // A value bound to its own parameter of that name could not be told from a loose argument.
        if (!advanced && parameters.SelectMany(x => x.Aliases.Prepend(x.Name)).FirstOrDefault(n => n.Equals(InputParameter, StringComparison.OrdinalIgnoreCase) || n.Equals(ArgumentsParameter, StringComparison.OrdinalIgnoreCase)) is { } taken)
            throw ProxyMetadata.Bad("parameters.name", $"the simple function '{name}' has a parameter '{taken}', a name reserved for its proxy");
        return new ProxyCommand
        {
            Name = name,
            IsCmdlet = kind.Equals("Cmdlet", StringComparison.OrdinalIgnoreCase),
            DefaultParameterSet = string.IsNullOrEmpty(set) ? null : Names.Require(Names.ParameterSet, set, "commands.defaultParameterSet"),
            SupportsShouldProcess = should,
            ConfirmImpact = parsed.ToString(),
            PositionalBinding = ProxyMetadata.Flag(e, "positionalBinding", missing: true),
            OutputTypes = ProxyMetadata.Strings(e, "outputTypes", t => Names.Require(Names.TypeName, t, "commands.outputTypes")),
            HasDynamicParameters = ProxyMetadata.Flag(e, "hasDynamicParameters"),
            NoFusion = ProxyMetadata.Flag(e, "noFusion"),
            IsAdvanced = advanced,
            Parameters = parameters,
            Help = ProxyMetadata.Has(e, "help", out var h) ? ProxyHelp.Read(h) : null,
        };
    }
}

public sealed class ProxyParameter
{
    public string Name { get; private init; } = "";
    public HostType Type { get; private init; } = HostType.Object;
    /// <summary>The type as help shows it: without namespace, and the module's own name for a type the host maps to object.</summary>
    public string TypeLabel { get; private init; } = "Object";
    public List<string> Aliases { get; private init; } = new();
    public bool IsPath { get; private init; }
    public bool IsDynamic { get; private init; }
    public bool HasCompleter { get; private init; }
    public List<string> ValidateSet { get; private init; } = new();
    public List<string> EnumNames { get; private init; } = new();
    public bool AllowNull { get; private init; }
    public bool AllowEmptyString { get; private init; }
    public bool AllowEmptyCollection { get; private init; }
    public List<ProxyParameterSet> Sets { get; private init; } = new();

    internal static ProxyParameter Read(JsonElement e)
    {
        ProxyMetadata.Expect(e, JsonValueKind.Object, "parameters");
        var name = Names.Require(Names.Parameter, ProxyMetadata.Text(e, "name"), "parameters.name");
        var typeName = ProxyMetadata.Text(e, "typeName");
        var type = HostType.Map(typeName);
        var p = new ProxyParameter
        {
            Name = name,
            Type = type,
            TypeLabel = type.Label(typeName),
            Aliases = ProxyMetadata.Strings(e, "aliases", a => Names.Require(Names.ParameterAlias, a, "parameters.aliases")),
            IsPath = ProxyMetadata.Flag(e, "isPath") || Names.IsPathParameter(name),
            IsDynamic = ProxyMetadata.Flag(e, "isDynamic"),
            HasCompleter = ProxyMetadata.Flag(e, "hasCompleter"),
            ValidateSet = ProxyMetadata.Strings(e, "validateSet", v => Names.RequireText(v, "parameters.validateSet")),
            EnumNames = ProxyMetadata.Strings(e, "enumNames", v => Names.Require(Names.Parameter, v, "parameters.enumNames")),
            AllowNull = ProxyMetadata.Flag(e, "allowNull"),
            AllowEmptyString = ProxyMetadata.Flag(e, "allowEmptyString"),
            AllowEmptyCollection = ProxyMetadata.Flag(e, "allowEmptyCollection"),
        };
        foreach (var s in ProxyMetadata.Items(e, "sets", 100)) p.Sets.Add(ProxyParameterSet.Read(s));
        if (p.Sets.Select(s => s.Name ?? "").Distinct(StringComparer.OrdinalIgnoreCase).Count() != p.Sets.Count)
            throw ProxyMetadata.Bad("parameters.sets", $"'{name}' lists a parameter set twice");
        return p;
    }
}

/// <param name="Name">Null for every set.</param>
/// <param name="Position">Null for a named parameter.</param>
public sealed record ProxyParameterSet(string? Name, int? Position, bool Mandatory, bool ValueFromPipeline,
    bool ValueFromPipelineByPropertyName, bool ValueFromRemainingArguments)
{
    internal static ProxyParameterSet Read(JsonElement e)
    {
        ProxyMetadata.Expect(e, JsonValueKind.Object, "sets");
        var name = ProxyMetadata.Text(e, "name");
        if (string.IsNullOrEmpty(name) || name == ParameterAttribute.AllParameterSets) name = null;
        else Names.Require(Names.ParameterSet, name, "sets.name");
        int? position = null;
        if (ProxyMetadata.Has(e, "position", out var p))
        {
            if (p.ValueKind != JsonValueKind.Number || !p.TryGetInt32(out var i)) throw ProxyMetadata.Bad("sets.position", $"expected an integer, found {p.ValueKind}");
            // int.MinValue is how PowerShell spells "named".
            if (i != int.MinValue) position = i >= 0 ? i : throw ProxyMetadata.Bad("sets.position", $"{i} is negative");
        }
        return new(name, position, ProxyMetadata.Flag(e, "mandatory"), ProxyMetadata.Flag(e, "valueFromPipeline"),
            ProxyMetadata.Flag(e, "valueFromPipelineByPropertyName"), ProxyMetadata.Flag(e, "valueFromRemainingArguments"));
    }
}

/// <param name="DefaultValue">Only shown in help, never part of a script.</param>
public sealed record ProxyParameterHelp(string Name, string? Description, string? DefaultValue, bool SupportsWildcards);

/// <summary>Comment-based help reported by the container. Free text: it is only ever written as escaped XML text.</summary>
public sealed class ProxyHelp
{
    public string? Synopsis { get; private init; }
    public string? Description { get; private init; }
    public string? Notes { get; private init; }
    public List<ProxyParameterHelp> Parameters { get; } = new();
    public List<(string Title, string Code, string Remarks)> Examples { get; } = new();
    public List<string> InputTypes { get; private init; } = new();
    public List<string> OutputTypes { get; private init; } = new();
    public List<string> Links { get; private init; } = new();

    internal static ProxyHelp Read(JsonElement e)
    {
        ProxyMetadata.Expect(e, JsonValueKind.Object, "help");
        var h = new ProxyHelp
        {
            Synopsis = Clean(ProxyMetadata.Text(e, "synopsis")),
            Description = Clean(ProxyMetadata.Text(e, "description")),
            Notes = Clean(ProxyMetadata.Text(e, "notes")),
            InputTypes = ProxyMetadata.Strings(e, "inputTypes", v => Clean(v) ?? ""),
            OutputTypes = ProxyMetadata.Strings(e, "outputTypes", v => Clean(v) ?? ""),
            Links = ProxyMetadata.Strings(e, "links", v => Clean(v) ?? ""),
        };
        foreach (var p in ProxyMetadata.Items(e, "parameters", 1000))
        {
            ProxyMetadata.Expect(p, JsonValueKind.Object, "help.parameters");
            h.Parameters.Add(new(Names.Require(Names.Parameter, ProxyMetadata.Text(p, "name"), "help.parameters.name"),
                Clean(ProxyMetadata.Text(p, "description")), Clean(ProxyMetadata.Text(p, "defaultValue")), ProxyMetadata.Flag(p, "supportsWildcards")));
        }
        foreach (var x in ProxyMetadata.Items(e, "examples", 1000))
        {
            ProxyMetadata.Expect(x, JsonValueKind.Object, "help.examples");
            h.Examples.Add((Clean(ProxyMetadata.Text(x, "title")) ?? "", Clean(ProxyMetadata.Text(x, "code")) ?? "", Clean(ProxyMetadata.Text(x, "remarks")) ?? ""));
        }
        return h;
    }

    public const int MaxTextChars = 64 * 1024;

    /// <summary>
    /// Makes help text safe to print: no control or invisible characters (terminal escapes, bidi overrides), and capped.
    /// </summary>
    internal static string? Clean(string? s, int max = MaxTextChars)
    {
        if (s is null) return null;
        var sb = new System.Text.StringBuilder(Math.Min(s.Length, max));
        foreach (var r in s.EnumerateRunes()) // an unpaired surrogate reads as U+FFFD
        {
            if (sb.Length >= max) { sb.Append("..."); break; }
            var allowed = r.Value is '\n' or '\r' or '\t' || System.Text.Rune.GetUnicodeCategory(r) is not
                (UnicodeCategory.Control or UnicodeCategory.Format or UnicodeCategory.PrivateUse or UnicodeCategory.OtherNotAssigned
                 or UnicodeCategory.LineSeparator or UnicodeCategory.ParagraphSeparator);
            if (allowed) sb.Append(r.ToString());
        }
        return sb.ToString();
    }

    /// <summary>Get-Help -Online opens a link, so only web links count as one.</summary>
    internal static bool IsWebLink(string text) =>
        Uri.TryCreate(text.Trim(), UriKind.Absolute, out var u) && (u.Scheme == Uri.UriSchemeHttps || u.Scheme == Uri.UriSchemeHttp);
}

/// <summary>A parameter type the host may use. Anything not in the table becomes object; the container does the conversion.</summary>
public sealed record HostType(string Literal, Type Type)
{
    public static readonly HostType Object = new("object", typeof(object));

    private static readonly Dictionary<string, HostType> s_known = Build();

    private static Dictionary<string, HostType> Build()
    {
        var d = new Dictionary<string, HostType>(StringComparer.OrdinalIgnoreCase);
        void Add(string literal, Type t) => d[t.FullName!] = new(literal, t);
        Add("object", typeof(object)); Add("string", typeof(string)); Add("char", typeof(char)); Add("bool", typeof(bool));
        Add("byte", typeof(byte)); Add("sbyte", typeof(sbyte)); Add("int16", typeof(short)); Add("uint16", typeof(ushort));
        Add("int", typeof(int)); Add("uint32", typeof(uint)); Add("long", typeof(long)); Add("uint64", typeof(ulong));
        Add("float", typeof(float)); Add("double", typeof(double)); Add("decimal", typeof(decimal)); Add("bigint", typeof(System.Numerics.BigInteger));
        Add("datetime", typeof(DateTime)); Add("System.DateTimeOffset", typeof(DateTimeOffset)); Add("timespan", typeof(TimeSpan)); Add("guid", typeof(Guid));
        Add("uri", typeof(Uri)); Add("version", typeof(Version)); Add("semver", typeof(SemanticVersion)); Add("regex", typeof(Regex));
        Add("cultureinfo", typeof(CultureInfo)); Add("ipaddress", typeof(System.Net.IPAddress)); Add("xml", typeof(System.Xml.XmlDocument));
        Add("hashtable", typeof(System.Collections.Hashtable)); Add("scriptblock", typeof(ScriptBlock)); Add("switch", typeof(SwitchParameter));
        Add("pscredential", typeof(PSCredential)); Add("securestring", typeof(System.Security.SecureString));
        Add("System.Collections.IDictionary", typeof(System.Collections.IDictionary));
        d["System.Management.Automation.PSObject"] = Object; // a psobject parameter behaves as object and wraps on use
        return d;
    }

    public static HostType Map(string? typeName)
    {
        if (string.IsNullOrEmpty(typeName) || typeName.Length > 4096) return Object;
        var name = typeName;
        if (name.EndsWith("[]", StringComparison.Ordinal))
        {
            var element = Map(name[..^2]);
            return element.Type.IsArray ? Object : new(element.Literal + "[]", element.Type.MakeArrayType());
        }
        const string nullable = "System.Nullable`1[";
        if (name.StartsWith(nullable, StringComparison.Ordinal) && name[^1] == ']')
        {
            var inner = name[nullable.Length..^1].Trim('[', ']');
            var comma = inner.IndexOf(',');
            return s_known.TryGetValue(comma < 0 ? inner : inner[..comma], out var t) && t.Type.IsValueType
                ? new($"System.Nullable[{t.Literal}]", typeof(Nullable<>).MakeGenericType(t.Type)) : Object;
        }
        return s_known.TryGetValue(name, out var known) ? known : Object;
    }

    /// <summary>What Get-Help shows as the default of a parameter that has none: nothing for most types.</summary>
    internal string? ImplicitDefault =>
        Type == typeof(bool) || Type == typeof(SwitchParameter) ? "False" : Type == typeof(decimal) || (Type.IsPrimitive && Type != typeof(char)) ? "0" : null;

    internal string Label(string? typeName)
    {
        if (Nullable.GetUnderlyingType(Type) is { } inner) return $"Nullable[{inner.Name}]";
        if ((Type.IsArray ? Type.GetElementType() : Type) != typeof(object)) return Type.Name;
        var array = typeName?.EndsWith("[]", StringComparison.Ordinal) == true;
        var name = array ? typeName![..^2] : typeName;
        if (name is null || !Names.TypeName.IsMatch(name)) return Type.Name;
        name = name.Split('`', '[', ',')[0]; // a generic type by its own name, without its arguments
        return name[(name.LastIndexOfAny(new[] { '.', '+' }) + 1)..] + (array ? "[]" : "");
    }

    /// <summary>Every literal the generator can emit, without the array suffix. Used to check generated text.</summary>
    internal static bool IsKnownLiteral(string literal)
    {
        if (literal.EndsWith("[]", StringComparison.Ordinal)) literal = literal[..^2];
        const string nullable = "System.Nullable[";
        if (literal.StartsWith(nullable, StringComparison.Ordinal)) literal = literal[nullable.Length..^1];
        return s_known.Values.Any(t => t.Literal == literal);
    }
}
