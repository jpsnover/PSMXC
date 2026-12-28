using System.Security.Cryptography;
using System.Text;
using System.Xml;
using System.Xml.Linq;

namespace Microsoft.PowerShell.Mxc.ProxyGeneration;

/// <summary>Reads module XML as data: no DTD, no external resources, bounded size and depth.</summary>
internal static class SafeXml
{
    private const int MaxDepth = 100;

    public static XElement Load(string path)
    {
        using var stream = File.OpenRead(path);
        var settings = new XmlReaderSettings
        {
            DtdProcessing = DtdProcessing.Prohibit, XmlResolver = null, MaxCharactersInDocument = 64L * 1024 * 1024,
            IgnoreComments = true, IgnoreProcessingInstructions = true, CloseInput = false,
        };
        try
        {
            using (var probe = XmlReader.Create(stream, settings))
                while (probe.Read())
                    if (probe.Depth > MaxDepth) throw new XmlException($"nested deeper than {MaxDepth} levels");
            stream.Position = 0;
            using var reader = XmlReader.Create(stream, settings);
            return XDocument.Load(reader, LoadOptions.PreserveWhitespace).Root!;
        }
        catch (XmlException e)
        {
            throw new MxcException("MxcUnsafeXml", $"{path} was refused: {Names.Clause(e.Message)}. The XML files of a contained module may have no DTD and at most {MaxDepth} levels. Correct the file, or remove it from the module.", inner: e);
        }
    }

    public static string Write(XElement root)
    {
        var sb = new StringBuilder("<?xml version=\"1.0\" encoding=\"utf-8\"?>\n");
        using (var w = XmlWriter.Create(sb, new XmlWriterSettings { OmitXmlDeclaration = true })) root.Save(w);
        return sb.ToString();
    }

    /// <summary>
    /// Copies the elements in <paramref name="allowed"/> and nothing else: no attributes (a format file can name an
    /// assembly to load in one), no namespaces. A skipped element is reported.
    /// </summary>
    public static XElement? Filter(XElement e, HashSet<string> allowed, List<string> dropped, string file)
    {
        // The set is case-insensitive, like PowerShell's own reader; the copy takes the canonical spelling.
        if (!allowed.TryGetValue(e.Name.LocalName, out var name)) { dropped.Add($"{file}: <{e.Name.LocalName}> is not supported in a contained module"); return null; }
        var copy = new XElement(name);
        if (e.HasElements) copy.Add(e.Elements().Select(c => Filter(c, allowed, dropped, file)).Where(c => c is not null));
        else copy.Value = name == "ScriptBlock" ? e.Value : ProxyHelp.Clean(e.Value)!;
        return copy;
    }
}

/// <summary>Which .NET and PowerShell types a contained module may describe in the host.</summary>
internal static class TypeScope
{
    private const string Prefix = "Deserialized.";
    private static readonly string[] s_framework = { "System.", "Microsoft.PowerShell.", "Microsoft.Management." };

    public static string Real(string name)
    {
        while (name.StartsWith(Prefix, StringComparison.OrdinalIgnoreCase)) name = name[Prefix.Length..];
        return name;
    }

    /// <summary>True for a type no module may describe, whatever the host (design D17).</summary>
    public static bool IsFramework(string name) => s_framework.Any(p => Real(name).StartsWith(p, StringComparison.OrdinalIgnoreCase));

    /// <summary>True when the name is a .NET type already loaded in this process, so the host owns it.</summary>
    public static bool ExistsInHost(string name)
    {
        name = Real(name);
        foreach (var a in AppDomain.CurrentDomain.GetAssemblies())
        {
            try { if (a.GetType(name, throwOnError: false, ignoreCase: true) is not null) return true; }
            catch (Exception e) when (e is ArgumentException or IOException or BadImageFormatException)
            {
                // Not a type name, or this assembly needs a file that is missing or broken. Then it doesn't have the type.
            }
        }
        return false;
    }

    /// <summary>A view matches the object while it is live in the container and after it crosses.</summary>
    public static IEnumerable<string> ForViews(string name) => new[] { Real(name), Prefix + Real(name) };

    /// <summary>Members go on the deserialized type only, the one form that comes from a container.</summary>
    public static string ForMembers(string name) => Prefix + Real(name);
}

public sealed class DeclarativeData
{
    /// <summary>Null when there is nothing to load.</summary>
    public string? FormatXml { get; internal set; }
    public string? TypesXml { get; internal set; }
    /// <summary>Script expressions of the format files, for the container to evaluate.</summary>
    public List<MxcComputedMember> Computed { get; } = new();
    public List<string> Dropped { get; } = new();
    /// <summary>Types that kept an entry, and types that lost theirs because the module does not own them.</summary>
    public SortedSet<string> TypeNames { get; } = new(StringComparer.OrdinalIgnoreCase);
    public SortedSet<string> Foreign { get; } = new(StringComparer.OrdinalIgnoreCase);
    internal IReadOnlySet<string> Excluded { get; private init; } = new HashSet<string>();

    /// <summary>Whether the module may describe this type; remembers the answer.</summary>
    internal bool Owns(string name)
    {
        name = TypeScope.Real(name);
        var owned = name.Length > 0 && !TypeScope.IsFramework(name) && !Excluded.Contains(name);
        if (name.Length > 0) (owned ? TypeNames : Foreign).Add(name);
        return owned;
    }

    /// <param name="excluded">Type names (without the prefix) the host has claimed; their entries are left out.</param>
    public static DeclarativeData Split(IEnumerable<string> formatFiles, IEnumerable<string> typeFiles, IReadOnlySet<string>? excluded = null)
    {
        var data = new DeclarativeData { Excluded = excluded ?? new HashSet<string>() };

        data.FormatXml = new FormatSplitter(data).Split(formatFiles);
        data.TypesXml = TypeSplitter.Split(typeFiles, data);
        return data;
    }
}

/// <summary>
/// Rewrites format views so the host needs no script: each script block becomes a property the container fills in.
/// </summary>
internal sealed class FormatSplitter
{
    // DefaultSettings is absent on purpose: it changes formatting for the whole host.
    private static readonly HashSet<string> s_allowed = new(StringComparer.OrdinalIgnoreCase)
    {
        "Configuration", "ViewDefinitions", "View", "Name", "ViewSelectedBy", "TypeName", "SelectionSetName", "SelectionCondition",
        "SelectionSets", "SelectionSet", "Types", "Controls", "Control", "CustomControl", "CustomEntries", "CustomEntry", "EntrySelectedBy",
        "CustomItem", "ExpressionBinding", "PropertyName", "ScriptBlock", "ItemSelectionCondition", "EnumerateCollection", "CustomControlName",
        "Text", "NewLine", "Frame", "LeftIndent", "RightIndent", "FirstLineHanging", "FirstLineIndent", "GroupBy", "Label", "OutOfBand",
        "TableControl", "AutoSize", "HideTableHeaders", "TableHeaders", "TableColumnHeader", "Alignment", "Width", "TableRowEntries",
        "TableRowEntry", "Wrap", "TableColumnItems", "TableColumnItem", "FormatString", "ListControl", "ListEntries", "ListEntry", "ListItems",
        "ListItem", "WideControl", "WideEntries", "WideEntry", "WideItem", "ColumnNumber",
    };

    private readonly DeclarativeData _data;
    private readonly Dictionary<string, List<string>> _selectionSets = new(StringComparer.OrdinalIgnoreCase);
    private readonly Dictionary<string, XElement> _controls = new(StringComparer.OrdinalIgnoreCase);
    private readonly HashSet<MxcComputedMember> _computed = new();
    private readonly HashSet<(string, string)> _visited = new();

    public FormatSplitter(DeclarativeData data) => _data = data;

    public string? Split(IEnumerable<string> files)
    {
        var root = new XElement("Configuration");
        XElement sets = new("SelectionSets"), controls = new("Controls"), views = new("ViewDefinitions");
        foreach (var file in files)
        {
            var source = SafeXml.Load(file);
            var clean = SafeXml.Filter(source, s_allowed, _data.Dropped, Path.GetFileName(file));
            if (clean?.Name.LocalName != "Configuration") throw new MxcException("MxcUnsafeXml", $"{file} was refused: a format file starts with the element Configuration, not {Names.Show(source.Name.LocalName)}. Correct the file, or take it out of FormatsToProcess in the module's manifest.");
            sets.Add(clean.Elements("SelectionSets").Elements("SelectionSet"));
            controls.Add(clean.Elements("Controls").Elements("Control"));
            views.Add(clean.Elements("ViewDefinitions").Elements("View"));
        }
        foreach (var s in sets.Elements()) _selectionSets[Value(s, "Name")] = s.Elements("Types").Elements("TypeName").Select(t => t.Value.Trim()).ToList();
        foreach (var c in controls.Elements()) _controls[Value(c, "Name")] = c;

        foreach (var view in views.Elements())
        {
            var types = SelectedTypes(view.Element("ViewSelectedBy"));
            var local = view.Element("Controls")?.Elements("Control").GroupBy(c => Value(c, "Name"), StringComparer.OrdinalIgnoreCase)
                .ToDictionary(g => g.Key, g => g.First(), StringComparer.OrdinalIgnoreCase);
            _visited.Clear();
            foreach (var part in view.Elements().Where(e => e.Name.LocalName is not ("Controls" or "ViewSelectedBy"))) Collect(part, types, local);
        }
        foreach (var e in new[] { views, controls }) { AddLabels(e); Rewrite(e); }
        foreach (var e in new[] { sets, views, controls }) RenameTypes(e);
        views.Elements("View").Where(v => !v.Elements("ViewSelectedBy").Elements().Any()).Remove();
        sets.Elements("SelectionSet").Where(s => !s.Elements("Types").Elements().Any()).Remove();

        _data.Computed.AddRange(_computed);
        foreach (var part in new[] { sets, controls, views }) if (part.HasElements) root.Add(part);
        return views.HasElements ? SafeXml.Write(root) : null;
    }

    private static string Value(XElement e, string child) => e.Element(child)?.Value.Trim() ?? "";

    private List<string> SelectedTypes(XElement? selectedBy)
    {
        var types = new List<string>();
        if (selectedBy is null) return types;
        // Direct children, and those of a SelectionCondition.
        foreach (var e in selectedBy.Descendants())
        {
            if (e.Name.LocalName == "TypeName") types.Add(e.Value.Trim());
            else if (e.Name.LocalName == "SelectionSetName" && _selectionSets.TryGetValue(e.Value.Trim(), out var set)) types.AddRange(set);
        }
        return types;
    }

    /// <summary>Records every script under <paramref name="e"/> against the types it runs on. Null types: not known.</summary>
    private void Collect(XElement e, List<string>? types, Dictionary<string, XElement>? local)
    {
        switch (e.Name.LocalName)
        {
            case "ScriptBlock":
                if (types is null || types.Count == 0) { _data.Dropped.Add("a format script inside a nested control, which only the host could evaluate, shows as blank"); return; }
                foreach (var t in types.Where(_data.Owns)) _computed.Add(new(TypeScope.Real(t), ComputedName(e.Value), e.Value));
                return;
            case "CustomControlName":
                var name = e.Value.Trim();
                if ((local?.TryGetValue(name, out var control) == true || _controls.TryGetValue(name, out control)) && _visited.Add((name, types is null ? "" : string.Join('|', types))))
                    foreach (var c in control.Elements("CustomControl")) Collect(c, types, local);
                return;
            case "ExpressionBinding":
                // With a property, a script or enumeration, a nested control sees that value, not the object.
                var nested = e.Element("PropertyName") is not null || e.Element("ScriptBlock") is not null || e.Element("EnumerateCollection") is not null;
                foreach (var c in e.Elements()) Collect(c, nested && c.Name.LocalName is "CustomControl" or "CustomControlName" ? null : types, local);
                return;
            default:
                if (types is not null && e.Element("EntrySelectedBy") is { } by && SelectedTypes(by) is { Count: > 0 } own) types = own;
                foreach (var c in e.Elements()) Collect(c, types, local);
                return;
        }
    }

    /// <summary>A short, stable name. It is the only link between a rewritten view and the value the container adds.</summary>
    internal static string ComputedName(string script) =>
        "Mxc_" + Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(script)).AsSpan(0, 8));

    /// <summary>Without a label PowerShell shows the script's own text as the heading, so keep that.</summary>
    private static void AddLabels(XElement root)
    {
        static XElement Label(string script)
        {
            var text = string.Join(' ', ProxyHelp.Clean(script)!.Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries));
            return new("Label", text.Length > 200 ? text[..200] : text);
        }
        foreach (var item in root.Descendants().Where(e => e.Name.LocalName is "ListItem" or "GroupBy").ToList())
            if (item.Element("ScriptBlock") is { } s && item.Element("Label") is null) item.Add(Label(s.Value));
        foreach (var table in root.Descendants("TableControl").ToList())
        {
            var items = table.Elements("TableRowEntries").Elements("TableRowEntry").FirstOrDefault()?.Elements("TableColumnItems").Elements("TableColumnItem").ToList();
            if (items is null || !items.Any(i => i.Element("ScriptBlock") is not null)) continue;
            var headers = table.Element("TableHeaders");
            if (headers is null)
            {
                headers = new XElement("TableHeaders", items.Select(_ => new XElement("TableColumnHeader")));
                table.Element("TableRowEntries")!.AddBeforeSelf(headers);
            }
            foreach (var (header, item) in headers.Elements("TableColumnHeader").Zip(items))
                if (item.Element("ScriptBlock") is { } s && header.Element("Label") is null) header.AddFirst(Label(s.Value));
        }
    }

    private static void Rewrite(XElement root)
    {
        foreach (var s in root.Descendants("ScriptBlock").ToList()) s.ReplaceWith(new XElement("PropertyName", ComputedName(s.Value)));
    }

    private void RenameTypes(XElement root)
    {
        foreach (var t in root.Descendants("TypeName").ToList())
        {
            var name = t.Value.Trim();
            var names = (_data.Owns(name) ? TypeScope.ForViews(name) : Array.Empty<string>()).Select(n => new XElement("TypeName", n)).ToList();
            var condition = t.Parent!.Name.LocalName == "SelectionCondition" ? t.Parent : null;
            if (names.Count == 0)
            {
                // Without its type name an entry would match everything, so it goes too.
                var entry = t.Ancestors().FirstOrDefault(a => a.Name.LocalName is "TableRowEntry" or "ListEntry" or "WideEntry" or "CustomEntry");
                if (entry?.Element("EntrySelectedBy")?.Descendants("TypeName").Count() == 1) entry.Remove();
                else (condition ?? t).Remove();
            }
            // A condition holds one type name, so it is repeated for the second name.
            else if (condition is not null)
                condition.ReplaceWith(names.Select(n => new XElement("SelectionCondition", n, condition.Elements().Where(e => e != t))));
            else t.ReplaceWith(names);
        }
    }
}

/// <summary>Keeps alias, note and property-set members. Anything that runs or loads code is left to the container.</summary>
internal static class TypeSplitter
{
    private static readonly HashSet<string> s_noteTypes = new(StringComparer.OrdinalIgnoreCase)
        { "string", "System.String", "int", "System.Int32", "long", "System.Int64", "bool", "System.Boolean", "double", "System.Double" };
    // Other standard members steer serialization and conversion in the host.
    private static readonly HashSet<string> s_standard = new(StringComparer.OrdinalIgnoreCase)
        { "DefaultDisplayPropertySet", "DefaultKeyPropertySet", "DefaultDisplayProperty" };

    public static string? Split(IEnumerable<string> files, DeclarativeData data)
    {
        var types = new Dictionary<string, (XElement Members, HashSet<string> Names)>(StringComparer.OrdinalIgnoreCase);
        foreach (var file in files)
        {
            var root = SafeXml.Load(file);
            var label = Path.GetFileName(file);
            if (root.Name.LocalName != "Types") throw new MxcException("MxcUnsafeXml", $"{file} was refused: a types file starts with the element Types, not {Names.Show(root.Name.LocalName)}. Correct the file, or take it out of TypesToProcess in the module's manifest.");
            foreach (var type in Children(root, "Type"))
            {
                var name = Text(type, "Name");
                if (!data.Owns(name)) continue;
                var target = TypeScope.ForMembers(name);
                foreach (var e in type.Elements().Where(e => e.Name.LocalName is "TypeConverter" or "TypeAdapter")) data.Dropped.Add($"{label}: {e.Name.LocalName} of {name}");
                foreach (var member in Children(type, "Members").SelectMany(m => m.Elements()))
                {
                    var copy = Member(member, standard: false);
                    var memberName = Text(member, "Name");
                    if (copy is null) { data.Dropped.Add($"{label}: {member.Name.LocalName} {name}.{memberName}"); continue; }
                    if (!types.TryGetValue(target, out var entry)) types[target] = entry = (new XElement("Members"), new(StringComparer.OrdinalIgnoreCase));
                    if (entry.Names.Add(memberName)) entry.Members.Add(copy);
                }
            }
        }
        return types.Count == 0 ? null : SafeXml.Write(new XElement("Types", types.Select(t => new XElement("Type", new XElement("Name", t.Key), t.Value.Members))));
    }

    private static XElement? Member(XElement m, bool standard)
    {
        var name = Text(m, "Name");
        if (name.Length == 0 || (standard && !s_standard.Contains(name))) return null;
        switch (m.Name.LocalName)
        {
            case "AliasProperty":
                return new("AliasProperty", new XElement("Name", name), new XElement("ReferencedMemberName", Text(m, "ReferencedMemberName")));
            case "NoteProperty":
                var type = Text(m, "TypeName");
                if (type.Length > 0 && !s_noteTypes.Contains(type)) return null;
                return new("NoteProperty", new XElement("Name", name), new XElement("Value", Text(m, "Value")), type.Length > 0 ? new XElement("TypeName", type) : null);
            case "PropertySet":
                return new("PropertySet", new XElement("Name", name), new XElement("ReferencedProperties",
                    Children(m, "ReferencedProperties").SelectMany(r => Children(r, "Name")).Select(n => new XElement("Name", ProxyHelp.Clean(n.Value)!.Trim()))));
            case "MemberSet" when !standard && name.Equals("PSStandardMembers", StringComparison.OrdinalIgnoreCase):
                var members = Children(m, "Members").SelectMany(x => x.Elements()).Select(x => Member(x, standard: true)).Where(x => x is not null).ToList();
                return members.Count == 0 ? null : new("MemberSet", new XElement("Name", "PSStandardMembers"), new XElement("Members", members));
            default:
                return null;
        }
    }

    private static IEnumerable<XElement> Children(XElement e, string name) => e.Elements().Where(c => c.Name.LocalName == name);
    private static string Text(XElement e, string child) => ProxyHelp.Clean(Children(e, child).FirstOrDefault()?.Value)?.Trim() ?? "";
}
