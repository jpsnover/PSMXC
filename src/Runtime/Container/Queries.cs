using System.Collections;
using System.Management.Automation;
using System.Management.Automation.Language;
using System.Text.Json.Nodes;
using System.Xml.Linq;
using Microsoft.PowerShell.Mxc.Wire;

namespace Microsoft.PowerShell.Mxc.Container;

// Questions about a module, answered as JSON (docs/design.md, metadata document).
internal sealed partial class Server
{
    private void Answer(Operation o)
    {
        var m = o.Request;
        if (m.Text("q") == "load") return;      // importing the modules was all
        var module = FindModule(m.Text("module")!).Module!;
        JsonNode answer = m.Text("q") switch
        {
            "metadata" => Metadata(module),
            "dynamic" => DynamicParameters(Exported(module, m.Text("command")!), Bound(m)),
            "complete" => Completions(Exported(module, m.Text("command")!), m.Text("parameter")!, m.Text("word") ?? "", Bound(m)),
            _ => throw new FormatException($"the unknown question '{m.Text("q")}'"),
        };
        if (o.Stopping) throw new PipelineStoppedException();
        Send(new JsonObject { ["k"] = "answer", ["i"] = o.Id }, answer.ToJsonString());
    }

    private static CommandInfo Exported(PSModuleInfo module, string command) =>
        module.ExportedCommands.TryGetValue(command, out var found) ? (found as AliasInfo)?.ResolvedCommand ?? found
            : throw new CommandNotFoundException($"The parameters of '{command}' were not found: the module '{module.Name}' exports no such command. Import the module again if it has changed.") { CommandName = command };

    private static List<(string Name, object? Value)> Bound(Message m) =>
        m.Items("p").Cast<JsonObject>().Where(static p => p["n"] is not null).Select(p => ((string)p["n"]!, m.Payload[(int)p["v"]!])).ToList();

    private JsonObject Metadata(PSModuleInfo module)
    {
        var commands = new JsonArray();
        foreach (var command in module.ExportedCommands.Values.Where(static c => c is CmdletInfo or FunctionInfo).OrderBy(static c => c.Name, StringComparer.OrdinalIgnoreCase))
            commands.Add(Describe(command));
        var aliases = new JsonArray();
        foreach (var alias in module.ExportedAliases.Values.OrderBy(static a => a.Name, StringComparer.OrdinalIgnoreCase))
            aliases.Add(new JsonObject { ["name"] = alias.Name, ["target"] = alias.ResolvedCommand?.Name ?? alias.Definition });
        return new JsonObject
        {
            ["schema"] = 1,
            ["module"] = new JsonObject { ["name"] = module.Name, ["version"] = module.Version.ToString(), ["guid"] = module.Guid.ToString() },
            ["commands"] = commands,
            ["aliases"] = aliases,
            ["scriptProperties"] = ScriptProperties(module),
        };
    }

    private static JsonArray ScriptProperties(PSModuleInfo module)
    {
        var found = new JsonArray();
        if (module.ExportedTypeFiles is not { Count: > 0 } files) return found;
        foreach (var file in files)
        {
            foreach (var type in ReadTypes(file))
                found.Add(new JsonObject { ["typeName"] = type.Item1, ["name"] = type.Item2 });
        }
        return found;
    }

    private static IEnumerable<(string, string)> ReadTypes(string file)
    {
        using var reader = System.Xml.XmlReader.Create(file, new System.Xml.XmlReaderSettings { DtdProcessing = System.Xml.DtdProcessing.Prohibit, XmlResolver = null });
        var document = XDocument.Load(reader);
        return document.Descendants("Type").SelectMany(static t => t.Elements("Members").Elements("ScriptProperty")
            .Select(p => ((string?)t.Element("Name") ?? "", (string?)p.Element("Name") ?? ""))).ToArray();
    }

    private JsonObject Describe(CommandInfo command)
    {
        var cmdlet = command as CmdletInfo;
        var function = command as FunctionInfo;
        var binding = (CmdletCommonMetadataAttribute?)cmdlet?.ImplementingType?.GetCustomAttributes(typeof(CmdletAttribute), true).FirstOrDefault()
            ?? function?.ScriptBlock.Attributes.OfType<CmdletBindingAttribute>().FirstOrDefault();
        var parameters = new JsonArray();
        var described = true;
        try { AddParameters(parameters, command.Parameters, includeStatic: true); }
        catch (Exception e) when (e is RuntimeException and not PipelineStoppedException)
        {
            // dynamicparam code that fails with nothing bound; the static parameters are still known.
            parameters = new JsonArray();
            described = false;
        }
        if (!described) AddParameters(parameters, new CommandMetadata(command).Parameters, includeStatic: true);
        var result = new JsonObject
        {
            ["name"] = command.Name,
            ["kind"] = command.CommandType.ToString(),
            ["defaultParameterSet"] = binding?.DefaultParameterSetName,
            ["supportsShouldProcess"] = binding?.SupportsShouldProcess ?? false,
            ["confirmImpact"] = (binding?.ConfirmImpact ?? ConfirmImpact.Medium).ToString(),
            ["positionalBinding"] = binding is not CmdletBindingAttribute b || b.PositionalBinding,
            ["outputTypes"] = new JsonArray(command.OutputType.Select(static t => t.Name).Where(static n => !string.IsNullOrEmpty(n)).Distinct().Select(static n => (JsonNode?)n).ToArray()),
            ["hasDynamicParameters"] = cmdlet?.ImplementingType is { } type ? typeof(IDynamicParameters).IsAssignableFrom(type)
                : function?.ScriptBlock.Ast is FunctionDefinitionAst { Body.DynamicParamBlock: not null } or ScriptBlockAst { DynamicParamBlock: not null },
            ["isAdvanced"] = cmdlet is not null || function!.CmdletBinding,
            ["parameters"] = parameters,
        };
        if (IsMarkedNoFusion(cmdlet, function)) result["noFusion"] = true;
        if (function is not null && Help(function) is { } help) result["help"] = help;
        return result;
    }

    /// <summary>By name: the attribute's assembly is on the host's side, and a module may define its own.</summary>
    private static bool IsMarkedNoFusion(CmdletInfo? cmdlet, FunctionInfo? function)
    {
        var attributes = cmdlet?.ImplementingType?.GetCustomAttributes(true) ?? (IEnumerable<object>?)function?.ScriptBlock.Attributes ?? Array.Empty<object>();
        return attributes.Any(static a => a.GetType().Name is "MxcNoFusionAttribute" or "MxcNoFusion"
            || (a.GetType().Name is "MxcProxyAttribute" && a.GetType().GetProperty("NoFusion")?.GetValue(a) is true));
    }

    private static void AddParameters(JsonArray list, IDictionary<string, ParameterMetadata> parameters, bool includeStatic)
    {
        foreach (var p in parameters.Values)
        {
            if (!includeStatic && !p.IsDynamic) continue;
            if (Cmdlet.CommonParameters.Contains(p.Name)) continue;
            list.Add(Describe(p));
        }
    }

    private static JsonObject Describe(ParameterMetadata p)
    {
        var type = p.ParameterType ?? typeof(object);
        var element = type.IsArray ? type.GetElementType()! : Nullable.GetUnderlyingType(type) ?? type;
        var sets = new JsonArray();
        foreach (var (name, set) in p.ParameterSets)
        {
            sets.Add(new JsonObject
            {
                ["name"] = name == ParameterAttribute.AllParameterSets ? null : name,
                ["position"] = set.Position == int.MinValue ? null : set.Position,
                ["mandatory"] = set.IsMandatory,
                ["valueFromPipeline"] = set.ValueFromPipeline,
                ["valueFromPipelineByPropertyName"] = set.ValueFromPipelineByPropertyName,
                ["valueFromRemainingArguments"] = set.ValueFromRemainingArguments,
            });
        }
        var result = new JsonObject
        {
            ["name"] = p.Name,
            ["typeName"] = type.FullName ?? type.Name,
            ["aliases"] = Strings(p.Aliases),
            ["isPath"] = typeof(FileSystemInfo).IsAssignableFrom(element) || p.Attributes.Any(static a => a.GetType().Name is "MxcPathAttribute" or "MxcPath"),
            ["isDynamic"] = p.IsDynamic,
            ["validateSet"] = Strings(p.Attributes.OfType<ValidateSetAttribute>().SelectMany(static a => a.ValidValues)),
            ["enumNames"] = element.IsEnum ? Strings(Enum.GetNames(element)) : new JsonArray(),
            ["allowNull"] = p.Attributes.Any(static a => a is AllowNullAttribute),
            ["allowEmptyString"] = p.Attributes.Any(static a => a is AllowEmptyStringAttribute),
            ["allowEmptyCollection"] = p.Attributes.Any(static a => a is AllowEmptyCollectionAttribute),
            ["sets"] = sets,
        };
        if (p.Attributes.Any(IsCompleter)) result["hasCompleter"] = true;
        return result;
    }

    private static JsonArray Strings(IEnumerable<string> values) => new(values.Select(static v => (JsonNode?)v).ToArray());

    private static JsonObject? Help(FunctionInfo function)
    {
        if (function.HelpFile is { Length: > 0 } file && file.EndsWith(".xml", StringComparison.OrdinalIgnoreCase)) return null;
        var text = function.ScriptBlock.Ast switch
        {
            FunctionDefinitionAst f => f.GetHelpContent(),
            ScriptBlockAst s => s.GetHelpContent(),
            _ => null,
        };
        if (text is null) return null;
        return new JsonObject
        {
            ["synopsis"] = text.Synopsis?.Trim(), ["description"] = text.Description?.Trim(), ["notes"] = text.Notes?.Trim(),
            ["parameters"] = HelpParameters(function, text),
            // The first line is the command; the rest is what the author says about it, as Get-Help reads it.
            ["examples"] = new JsonArray(text.Examples.Select(static (e, i) =>
            {
                var lines = (e ?? "").Trim().Split('\n', 2);
                return (JsonNode?)new JsonObject { ["title"] = $"Example {i + 1}", ["code"] = lines[0].Trim(), ["remarks"] = lines.Length > 1 ? lines[1].Trim() : "" };
            }).ToArray()),
            ["inputTypes"] = Strings(text.Inputs.Select(static s => s.Trim())),
            ["outputTypes"] = Strings(text.Outputs.Select(static s => s.Trim())),
            ["links"] = Strings(text.Links.Select(static s => s.Trim())),
        };
    }

    /// <summary>Those the author describes, and those with a default or wildcards, which Get-Help shows too.</summary>
    private static JsonArray HelpParameters(FunctionInfo function, CommentHelpInfo text)
    {
        var all = new Dictionary<string, JsonObject>(StringComparer.OrdinalIgnoreCase);
        foreach (var (name, description) in text.Parameters) all[name] = new JsonObject { ["name"] = name, ["description"] = description?.Trim() };
        var declared = function.ScriptBlock.Ast switch
        {
            FunctionDefinitionAst f => f.Parameters ?? f.Body.ParamBlock?.Parameters,
            ScriptBlockAst s => s.ParamBlock?.Parameters,
            _ => null,
        };
        foreach (var p in declared ?? Enumerable.Empty<ParameterAst>())
        {
            var name = p.Name.VariablePath.UserPath;
            function.Parameters.TryGetValue(name, out var metadata);
            // What the author says it is comes before what it is, as in Get-Help.
            var said = metadata?.Attributes.OfType<PSDefaultValueAttribute>().FirstOrDefault();
            var value = said?.Help is { Length: > 0 } ? said.Help : said?.Value is { } own ? Plain(own) : DefaultText(p.DefaultValue);
            var wildcards = metadata?.Attributes.Any(static a => a is SupportsWildcardsAttribute) ?? false;
            if (value is null && !wildcards) continue;
            if (!all.TryGetValue(name, out var item)) all[name] = item = new JsonObject { ["name"] = name };
            if (value is not null) item["defaultValue"] = value;
            if (wildcards) item["supportsWildcards"] = true;
        }
        return new JsonArray(all.Values.ToArray<JsonNode?>());
    }

    /// <summary>A literal as Get-Help shows it, and the source text of anything else. Nothing is evaluated.</summary>
    private static string? DefaultText(ExpressionAst? value) => value switch
    {
        null => null,
        ConstantExpressionAst literal => Plain(literal.Value),
        VariableExpressionAst { Splatted: false } v when v.VariablePath.UserPath.ToLowerInvariant() is "true" or "false" or "null" =>
            v.VariablePath.UserPath.ToLowerInvariant() switch { "true" => "True", "false" => "False", _ => null },
        _ => value.Extent.Text,
    };

    private static string? Plain(object? value) => Convert.ToString(value, System.Globalization.CultureInfo.InvariantCulture) is { Length: > 0 } text ? text : null;

    private JsonArray DynamicParameters(CommandInfo command, List<(string Name, object? Value)> bound)
    {
        // Get-Command binds these the way a call would, runs dynamicparam, and stops there. "-Name:" makes the next item
        // its value whatever that is, so a value can never be taken for a parameter.
        var arguments = bound.SelectMany(static b => new[] { $"-{b.Name}:", b.Value }).ToArray();
        var result = new JsonArray();
        try
        {
            var found = RunCommand("Get-Command", ("Name", $"{command.ModuleName}\\{command.Name}"), ("ArgumentList", arguments), ("ErrorAction", ActionPreference.Stop));
            if (found.FirstOrDefault()?.BaseObject is CommandInfo copy) AddParameters(result, copy.Parameters, includeStatic: false);
        }
        catch (Exception e) when (e is RuntimeException and not PipelineStoppedException)
        {
            // Values that do not bind have no dynamic parameters; the call itself will report the error.
            result = new JsonArray();
        }
        return result;
    }

    private static bool IsCompleter(Attribute a) => a is ArgumentCompleterAttribute or ArgumentCompletionsAttribute;

    private JsonArray Completions(CommandInfo command, string parameter, string word, List<(string Name, object? Value)> bound)
    {
        var result = new JsonArray();
        if (!command.Parameters.TryGetValue(parameter, out var metadata) || metadata.Attributes.FirstOrDefault(IsCompleter) is not { } attribute) return result;
        var fake = new Hashtable(StringComparer.OrdinalIgnoreCase);
        foreach (var (name, value) in bound) fake[name] = value;
        var ast = (CommandAst)Parser.ParseInput("Get-Command", out _, out _).Find(static a => a is CommandAst, true);

        IEnumerable items;
        if (attribute is ArgumentCompletionsAttribute words) items = words.CompleteArgument(command.Name, parameter, word, ast, fake);
        else
        {
            var completer = (ArgumentCompleterAttribute)attribute;
            if (completer.ScriptBlock is { } block) items = block.Invoke(command.Name, parameter, word, ast, fake);
            else
            {
                var made = attribute is IArgumentCompleterFactory factory ? factory.Create() : Activator.CreateInstance(completer.Type) as IArgumentCompleter;
                items = made?.CompleteArgument(command.Name, parameter, word, ast, fake) ?? Array.Empty<CompletionResult>();
            }
        }
        foreach (var item in items)
        {
            if (item is null) continue;
            var value = item is PSObject p ? p.BaseObject : item;
            result.Add(value is CompletionResult c
                ? new JsonObject { ["text"] = c.CompletionText, ["listItem"] = c.ListItemText, ["toolTip"] = c.ToolTip }
                : new JsonObject { ["text"] = value.ToString(), ["listItem"] = value.ToString(), ["toolTip"] = value.ToString() });
            if (result.Count >= 1000) break;
        }
        return result;
    }
}
