using System.Text.RegularExpressions;
using System.Xml.Linq;

namespace Microsoft.PowerShell.Mxc.ProxyGeneration;

/// <summary>
/// Builds the proxy's help: MAML and about topics from the module folder, and comment-based help from the metadata.
/// All of it is the module author's text, so it is filtered the same way whatever its source.
/// </summary>
public sealed class HelpFiles
{
    private const int MaxAboutBytes = 1024 * 1024;
    private const long MaxTotalChars = 64L * 1024 * 1024;
    private static readonly XNamespace s_maml = "http://schemas.microsoft.com/maml/2004/10";
    private static readonly XNamespace s_command = "http://schemas.microsoft.com/maml/dev/command/2004/10";
    private static readonly XNamespace s_dev = "http://schemas.microsoft.com/maml/dev/2004/10";
    private static readonly XNamespace s_root = "http://msh";
    private static readonly Regex s_culture = new(@"\A[A-Za-z]{2,3}(-[A-Za-z0-9]{2,8}){0,2}\z", RegexOptions.CultureInvariant);
    private static readonly Regex s_about = new(@"\Aabout_[A-Za-z0-9_.\-]{1,100}\.help\.txt\z", RegexOptions.CultureInvariant | RegexOptions.IgnoreCase);
    private static readonly Regex s_attribute = new(@"\A[A-Za-z]{1,40}\z", RegexOptions.CultureInvariant);

    /// <summary>File path relative to the proxy folder, to content.</summary>
    public Dictionary<string, string> Files { get; } = new(StringComparer.Ordinal);
    public HashSet<string> Commands { get; } = new(StringComparer.OrdinalIgnoreCase);
    public List<string> Dropped { get; } = new();

    public static HelpFiles Build(string moduleBase, ProxyMetadata metadata)
    {
        var help = new HelpFiles();
        var known = metadata.Commands.Select(c => c.Name).ToHashSet(StringComparer.OrdinalIgnoreCase);
        var roots = new Dictionary<string, XElement>(StringComparer.OrdinalIgnoreCase);
        long total = 0;
        void Add(string culture, string name, XElement command)
        {
            if (!roots.TryGetValue(culture, out var root)) roots[culture] = root = NewRoot();
            root.Add(command);
            help.Commands.Add(name);
        }

        var folders = Directory.EnumerateDirectories(moduleBase).Select(d => (Dir: d, Culture: Path.GetFileName(d)))
            .Where(d => s_culture.IsMatch(d.Culture)).Append((Dir: moduleBase, Culture: "")).OrderBy(d => d.Culture, StringComparer.Ordinal);
        foreach (var (dir, culture) in folders)
        {
            var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            foreach (var file in Directory.EnumerateFiles(dir).Order(StringComparer.Ordinal))
            {
                var name = Path.GetFileName(file);
                if (s_about.IsMatch(name))
                {
                    if (new FileInfo(file).Length > MaxAboutBytes) { help.Dropped.Add($"{name}: larger than {MaxAboutBytes} bytes"); continue; }
                    help.Files[Path.Combine(culture, name)] = ProxyHelp.Clean(File.ReadAllText(file), MaxAboutBytes)!;
                }
                else if (name.EndsWith("-help.xml", StringComparison.OrdinalIgnoreCase))
                {
                    if ((total += new FileInfo(file).Length) > MaxTotalChars) { help.Dropped.Add($"{name}: the module has more than {MaxTotalChars} bytes of help"); continue; }
                    XElement root;
                    // Help is optional, so a bad file costs its topics, not the import.
                    try { root = SafeXml.Load(file); }
                    catch (MxcException e) { help.Dropped.Add(e.Message); continue; }
                    foreach (var command in root.DescendantsAndSelf().Where(e => e.Name.LocalName == "command" && IsMaml(e.Name)).ToList())
                    {
                        var commandName = command.Elements().FirstOrDefault(e => e.Name.LocalName == "details")?.Elements().FirstOrDefault(e => e.Name.LocalName == "name")?.Value.Trim();
                        if (commandName is not null && known.Contains(commandName) && seen.Add(commandName)) Add(culture, commandName, Filter(command)!);
                    }
                }
            }
        }
        // Text without a language goes to the folder itself, where Get-Help looks last.
        foreach (var c in metadata.Commands)
            if (c.Help is not null && !help.Commands.Contains(c.Name)) Add("", c.Name, FromMetadata(c));
        foreach (var (culture, root) in roots) help.Files[Path.Combine(culture, ProxyGenerator.HelpFile)] = SafeXml.Write(root);
        return help;
    }

    private static XElement NewRoot() => new(s_root + "helpItems", new XAttribute("schema", "maml"), new XAttribute(XNamespace.Xmlns + "maml", s_maml),
        new XAttribute(XNamespace.Xmlns + "command", s_command), new XAttribute(XNamespace.Xmlns + "dev", s_dev));

    private static bool IsMaml(XName n) => n.NamespaceName.StartsWith("http://schemas.microsoft.com/maml/", StringComparison.Ordinal);

    /// <summary>Copies MAML elements with cleaned text, plain attributes, and web links only.</summary>
    private static XElement? Filter(XElement e)
    {
        if (!IsMaml(e.Name)) return null;
        var copy = new XElement(e.Name, e.Attributes().Where(a => !a.IsNamespaceDeclaration && a.Name.Namespace == XNamespace.None && s_attribute.IsMatch(a.Name.LocalName))
            .Select(a => new XAttribute(a.Name, ProxyHelp.Clean(a.Value)!)));
        if (e.HasElements) copy.Add(e.Elements().Select(Filter).Where(c => c is not null));
        else copy.Value = e.Name.LocalName != "uri" || ProxyHelp.IsWebLink(e.Value) ? ProxyHelp.Clean(e.Value)! : "";
        return copy;
    }

    private static XElement FromMetadata(ProxyCommand c)
    {
        var h = c.Help!;
        static IEnumerable<XElement> Paras(string? text) =>
            (text ?? "").ReplaceLineEndings("\n").Split("\n\n").Where(p => p.Trim().Length > 0).Select(p => new XElement(s_maml + "para", p.Trim('\n')));
        var described = h.Parameters.GroupBy(p => p.Name, StringComparer.OrdinalIgnoreCase).ToDictionary(g => g.Key, g => g.First(), StringComparer.OrdinalIgnoreCase);

        // As PowerShell shows it: a switch has no value in the syntax, and an optional one, False, in the list. An enum has
        // its values in the syntax, and nothing in the list.
        XElement Parameter(ProxyParameter p, ProxyParameterSet? s, bool inSyntax)
        {
            var input = (s?.ValueFromPipeline, s?.ValueFromPipelineByPropertyName) switch
            {
                (true, true) => "true (ByValue, ByPropertyName)", (true, _) => "true (ByValue)", (_, true) => "true (ByPropertyName)", _ => "false",
            };
            var help = described.GetValueOrDefault(p.Name);
            var isSwitch = p.Type.Type == typeof(System.Management.Automation.SwitchParameter);
            return new XElement(s_command + "parameter", new XAttribute("required", s?.Mandatory == true ? "true" : "false"), new XAttribute("variableLength", "true"),
                new XAttribute("globbing", help?.SupportsWildcards == true ? "true" : "false"), new XAttribute("pipelineInput", input), new XAttribute("position", s?.Position is int i ? (i + 1).ToString(System.Globalization.CultureInfo.InvariantCulture) : "named"),
                new XAttribute("aliases", string.Join(", ", p.Aliases)),
                new XElement(s_maml + "name", p.Name), help?.Description is { } text ? new XElement(s_maml + "description", Paras(text)) : null,
                p.EnumNames.Count > 0 ? inSyntax ? new XElement(s_command + "parameterValueGroup", p.EnumNames.Select(n =>
                    new XElement(s_command + "parameterValue", new XAttribute("required", "false"), new XAttribute("variableLength", "false"), n))) : null
                : isSwitch && inSyntax ? null : new XElement(s_command + "parameterValue", new XAttribute("required", isSwitch ? "false" : "true"), new XAttribute("variableLength", "false"), p.TypeLabel),
                new XElement(s_dev + "type", new XElement(s_maml + "name", p.TypeLabel)),
                (help?.DefaultValue ?? p.Type.ImplicitDefault) is { } value ? new XElement(s_dev + "defaultValue", value) : null);
        }

        // The metadata leaves these two out, because CmdletBinding supplies them.
        IEnumerable<XElement> Common(bool inSyntax) => (c.SupportsShouldProcess ? new[] { "WhatIf", "Confirm" } : Array.Empty<string>()).Select(name =>
            new XElement(s_command + "parameter", new XAttribute("required", "false"), new XAttribute("variableLength", "true"), new XAttribute("globbing", "false"),
                new XAttribute("pipelineInput", "false"), new XAttribute("position", "named"), new XAttribute("aliases", ""), new XElement(s_maml + "name", name),
                inSyntax ? null : new XElement(s_command + "parameterValue", new XAttribute("required", "false"), new XAttribute("variableLength", "false"), "SwitchParameter"),
                new XElement(s_dev + "type", new XElement(s_maml + "name", "SwitchParameter"))));

        // Comment-based help lists the default set first, and parameters as declared, not by position as Get-Command -Syntax does.
        var setNames = c.Parameters.SelectMany(p => p.Sets).Select(s => s.Name).OfType<string>().Distinct(StringComparer.OrdinalIgnoreCase)
            .OrderBy(n => n.Equals(c.DefaultParameterSet, StringComparison.OrdinalIgnoreCase) ? 0 : 1).Select(n => (string?)n).DefaultIfEmpty(null);
        var syntax = setNames.Select(set => new XElement(s_command + "syntaxItem", new XElement(s_maml + "name", c.Name),
            c.Parameters.Select(p => (Param: p, Set: p.Sets.FirstOrDefault(s => s.Name is null || s.Name.Equals(set, StringComparison.OrdinalIgnoreCase))))
                .Where(x => x.Set is not null || x.Param.Sets.Count == 0).Select(x => Parameter(x.Param, x.Set, true)), Common(true)));
        XElement Types(XName outer, XName inner, List<string> names) =>
            new(outer, names.Where(n => n.Trim().Length > 0).Select(n => new XElement(inner, new XElement(s_dev + "type", new XElement(s_maml + "name", n.Trim())))));

        return new XElement(s_command + "command",
            new XElement(s_command + "details", new XElement(s_command + "name", c.Name), new XElement(s_maml + "description", Paras(h.Synopsis))),
            string.IsNullOrWhiteSpace(h.Description) ? null : new XElement(s_maml + "description", Paras(h.Description)),
            new XElement(s_command + "syntax", syntax),
            new XElement(s_command + "parameters", c.Parameters.Select(p => Parameter(p, p.Sets.FirstOrDefault(), false)), Common(false)),
            Types(s_command + "inputTypes", s_command + "inputType", h.InputTypes),
            Types(s_command + "returnValues", s_command + "returnValue", h.OutputTypes.Count > 0 ? h.OutputTypes : c.OutputTypes),
            string.IsNullOrWhiteSpace(h.Notes) ? null : new XElement(s_maml + "alertSet", new XElement(s_maml + "alert", Paras(h.Notes))),
            // PowerShell ends the remarks with four empty lines.
            new XElement(s_command + "examples", h.Examples.Select((x, i) => new XElement(s_command + "example",
                // Comment-based help has no titles, so PowerShell numbers the examples, and shows a prompt before the code.
                new XElement(s_maml + "title", $"-------------------------- EXAMPLE {i + 1} --------------------------"),
                new XElement(s_maml + "introduction", new XElement(s_maml + "para", "PS > ")),
                new XElement(s_dev + "code", x.Code.Trim('\r', '\n')), new XElement(s_dev + "remarks", Paras(x.Remarks), Enumerable.Range(0, 4).Select(_ => new XElement(s_maml + "para")))))),
            new XElement(s_maml + "relatedLinks", h.Links.Select(l => l.Trim()).Where(l => l.Length > 0).Select(l => new XElement(s_maml + "navigationLink",
                new XElement(s_maml + "linkText", ProxyHelp.IsWebLink(l) ? "" : l), new XElement(s_maml + "uri", ProxyHelp.IsWebLink(l) ? l : "")))));
    }
}
