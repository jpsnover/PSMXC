using System.Collections;
using System.Collections.Specialized;
using System.Management.Automation;
using System.Management.Automation.Language;

namespace Microsoft.PowerShell.Mxc;

/// <summary>
/// Decides whether a built-in filter can run in the container instead of the host with the same result. Everything is
/// an allow-list: a command, parameter, syntax node, type or variable that is not named here keeps the filter in the
/// host, which is always correct.
/// </summary>
internal sealed class PureFilters
{
    /// <summary>Each filter with the parameters that may be sent. Those left out run code, take input or reach outside.</summary>
    private static readonly Dictionary<string, HashSet<string>> s_filters = new()
    {
        // Is and IsNot look a type up by name, and the container may know other types.
        ["WhereObjectCommand"] = Names("Property", "Value", "FilterScript", "EQ", "CEQ", "NE", "CNE", "GT", "CGT", "LT", "CLT", "GE",
            "CGE", "LE", "CLE", "Like", "CLike", "NotLike", "CNotLike", "Match", "CMatch", "NotMatch", "CNotMatch", "Contains",
            "CContains", "NotContains", "CNotContains", "In", "CIn", "NotIn", "CNotIn", "Not"),
        // MemberName can call a method, Begin and End would also run in the host, and Parallel starts runspaces.
        ["ForEachObjectCommand"] = Names("Process"),
        ["SelectObjectCommand"] = Names("Property", "ExcludeProperty", "ExpandProperty", "Unique", "CaseInsensitive", "First", "Last",
            "Skip", "SkipLast", "Index", "SkipIndex", "Wait"),
        ["SortObjectCommand"] = Names("Property", "Descending", "Unique", "CaseSensitive", "Stable", "Top", "Bottom", "Culture"),
        ["GroupObjectCommand"] = Names("Property", "NoElement", "CaseSensitive", "Culture", "AsHashTable", "AsString"),
        ["MeasureObjectCommand"] = Names("Property", "Sum", "Average", "Maximum", "Minimum", "StandardDeviation", "AllStats", "Line",
            "Word", "Character", "IgnoreWhiteSpace"),
        ["GetUniqueCommand"] = Names("AsString", "OnType", "CaseInsensitive"),
    };

    /// <summary>Types whose conversions and static properties have no effect outside the value.</summary>
    private static readonly Dictionary<string, Type> s_types = new(StringComparer.OrdinalIgnoreCase)
    {
        ["bool"] = typeof(bool), ["byte"] = typeof(byte), ["char"] = typeof(char), ["datetime"] = typeof(DateTime), ["decimal"] = typeof(decimal),
        ["double"] = typeof(double), ["float"] = typeof(float), ["guid"] = typeof(Guid), ["int"] = typeof(int), ["int16"] = typeof(short),
        ["int32"] = typeof(int), ["int64"] = typeof(long), ["long"] = typeof(long), ["short"] = typeof(short), ["single"] = typeof(float),
        ["string"] = typeof(string), ["timespan"] = typeof(TimeSpan), ["uint"] = typeof(uint), ["ulong"] = typeof(ulong),
        ["version"] = typeof(Version), ["pscustomobject"] = typeof(PSObject), ["ordered"] = typeof(OrderedDictionary),
        ["hashtable"] = typeof(Hashtable), ["array"] = typeof(Array), ["math"] = typeof(Math),
    };

    private static readonly HashSet<string> s_ownValues = Names("_", "PSItem", "true", "false", "null");

    /// <summary>Members the engine adds to every object. They expose its methods and type table.</summary>
    private static readonly HashSet<string> s_engineMembers = Names("PSObject", "PSBase", "PSAdapted", "PSExtended", "PSTypeNames");

    private static readonly HashSet<Type> s_nodes = new()
    {
        typeof(ScriptBlockAst), typeof(NamedBlockAst), typeof(StatementBlockAst), typeof(PipelineAst), typeof(CommandExpressionAst),
        typeof(CommandAst), typeof(CommandParameterAst), typeof(IfStatementAst), typeof(ForEachStatementAst), typeof(ReturnStatementAst),
        typeof(AssignmentStatementAst), typeof(BinaryExpressionAst), typeof(UnaryExpressionAst), typeof(TernaryExpressionAst),
        typeof(ConstantExpressionAst), typeof(StringConstantExpressionAst), typeof(ExpandableStringExpressionAst),
        typeof(VariableExpressionAst), typeof(MemberExpressionAst), typeof(IndexExpressionAst), typeof(ArrayLiteralAst),
        typeof(ArrayExpressionAst), typeof(ParenExpressionAst), typeof(SubExpressionAst), typeof(HashtableAst), typeof(ConvertExpressionAst),
        typeof(TypeConstraintAst), typeof(TypeExpressionAst), typeof(ScriptBlockExpressionAst),
    };

    private readonly CommandResolver _resolver;
    private readonly IMxcSession _session;
    private readonly PipelineAst _pipeline;

    internal PureFilters(CommandResolver resolver, IMxcSession session, PipelineAst pipeline)
    {
        (_resolver, _session, _pipeline) = (resolver, session, pipeline);
    }

    private static HashSet<string> Names(params string[] names) => new(names, StringComparer.OrdinalIgnoreCase);

    internal static bool IsFilter(CommandInfo? command) => command is CmdletInfo { ImplementingType: { Namespace: "Microsoft.PowerShell.Commands" } type }
        && type.Assembly.GetName().Name is ("System.Management.Automation" or "Microsoft.PowerShell.Commands.Utility")
        && s_filters.ContainsKey(type.Name);

    /// <summary>The stage to send, or null with the reason the filter must stay in the host.</summary>
    internal MxcStage? TryBuild(CommandAst ast, CmdletInfo command, out string reason)
    {
        reason = CheckCall(ast, command, out var bound) ?? "";
        if (reason.Length > 0) return null;
        var parameters = new List<MxcParameter>();
        foreach (var (name, argument) in bound!)
        {
            if (!TryValue(argument, out var value, out var problem))
            {
                reason = $"-{name}: {problem}";
                return null;
            }
            parameters.Add(new MxcParameter(name, value));
        }
        return new MxcStage(command.Name, parameters, command.ModuleName);
    }

    /// <summary>Checks the command line of a filter. Script blocks in it are checked by <see cref="CheckBlock"/>.</summary>
    private string? CheckCall(CommandAst ast, CmdletInfo command, out Dictionary<string, ParameterBindingResult>? bound)
    {
        bound = null;
        if (ast.Redirections.Count > 0) return "it is redirected";
        // The binder below leaves splatted arguments out without saying so.
        if (ast.CommandElements.Any(static e => e is VariableExpressionAst { Splatted: true })) return "its arguments are splatted";
        if (_resolver.HasDefaults(command.Name)) return "$PSDefaultParameterValues changes it";
        var binding = StaticParameterBinder.BindCommand(ast, resolve: true);
        if (binding.BindingExceptions.Values.FirstOrDefault() is { } failed) return $"its parameters cannot be read from the script: {failed.BindingException.Message}";
        var allowed = s_filters[command.ImplementingType.Name];
        foreach (var name in binding.BoundParameters.Keys)
        {
            if (!allowed.Contains(name)) return $"-{name} must run in the host";
        }
        if (command.ImplementingType.Name == "ForEachObjectCommand"
            && (binding.BoundParameters.Count != 1 || binding.BoundParameters["Process"].Value is not ScriptBlockExpressionAst))
        {
            return "only ForEach-Object with one script block can be moved";
        }
        bound = binding.BoundParameters;
        return null;
    }

    private bool TryValue(ParameterBindingResult argument, out object? value, out string problem)
    {
        if (argument.Value is { } expression) return TryValue(expression, out value, out problem);
        value = argument.ConstantValue;
        problem = "it has no value";
        return value is not null;
    }

    /// <summary>A value whose evaluation has no effect. The host has evaluated it once already, so nothing else may run.</summary>
    private bool TryValue(Ast expression, out object? value, out string problem)
    {
        value = null;
        problem = "";
        switch (expression)
        {
            case ScriptBlockExpressionAst block:
                if (_session.Options.EndpointLanguageMode == PSLanguageMode.NoLanguage)
                {
                    problem = "a script block needs an EndpointLanguageMode above NoLanguage";
                    return false;
                }
                problem = CheckBlock(block.ScriptBlock, out var captured) ?? "";
                if (problem.Length > 0) return false;
                value = new MxcScriptBlock(ScriptBlockCapture.TextOf(block.ScriptBlock), captured);
                return true;
            case ConstantExpressionAst constant:
                value = constant.Value;
                return true;
            case VariableExpressionAst variable:
                var name = variable.VariablePath.UserPath;
                if (name.Equals("null", StringComparison.OrdinalIgnoreCase)) return true;
                if (name.Equals("true", StringComparison.OrdinalIgnoreCase) || name.Equals("false", StringComparison.OrdinalIgnoreCase))
                {
                    value = name.Length == 4;
                    return true;
                }
                return TryCapture(variable, expression, out value, out problem);
            case ArrayLiteralAst list:
                var items = new object?[list.Elements.Count];
                for (var i = 0; i < items.Length; i++) if (!TryValue(list.Elements[i], out items[i], out problem)) return false;
                value = items;
                return true;
            case HashtableAst table:
                var result = new Hashtable(StringComparer.OrdinalIgnoreCase);
                foreach (var (key, item) in table.KeyValuePairs)
                {
                    if (key is not StringConstantExpressionAst k || result.ContainsKey(k.Value)
                        || item is not PipelineAst { PipelineElements: [CommandExpressionAst { Redirections.Count: 0 } e] })
                    {
                        problem = $"a hashtable must have different constant keys and simple values, unlike the entry '{Short(key)}'";
                        return false;
                    }
                    if (!TryValue(e.Expression, out var v, out problem)) return false;
                    result[k.Value] = v;
                }
                value = result;
                return true;
            default:
                problem = $"'{expression.Extent.Text}' is an expression, and evaluating it twice could change the result";
                return false;
        }
    }

    /// <summary>
    /// The purity check: every node of the block must be on the list and pass its own rule.
    /// Returns null when the block is pure, or why it is not.
    /// </summary>
    internal string? CheckBlock(ScriptBlockAst block, out Dictionary<string, object?> captured)
    {
        captured = new(StringComparer.OrdinalIgnoreCase);
        var reads = new Dictionary<string, VariableExpressionAst>(StringComparer.OrdinalIgnoreCase);
        var writes = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        foreach (var node in block.FindAll(static _ => true, searchNestedScriptBlocks: true))
        {
            if (!s_nodes.Contains(node.GetType())) return $"'{Short(node)}' is not allowed in a moved script block";
            if (CheckNode(node, reads, writes) is not { } problem) continue;
            // A command is named already, and its arguments are not shown: they can hold anything.
            return node is ScriptBlockAst or NamedBlockAst or CommandAst || problem.Contains(Short(node), StringComparison.Ordinal) ? problem : $"{problem}: '{Short(node)}'";
        }

        foreach (var name in writes)
        {
            // These blocks run in the caller's scope, so an assignment is local only if nothing else can see it.
            if (!name.Equals("Matches", StringComparison.OrdinalIgnoreCase) && _resolver.Caller.PSVariable.Get(name) is not null)
                return $"it assigns ${name}, which the caller already has";
            if (Mentions(Root(), name, block, assignedOnly: false)) return $"it assigns ${name}, which the script uses elsewhere";
        }
        foreach (var (name, variable) in reads)
        {
            if (writes.Contains(name)) continue;
            if (!TryCapture(variable, block, out var value, out var problem)) return problem;
            captured[name] = value;
        }
        return null;
    }

    private string? CheckNode(Ast node, Dictionary<string, VariableExpressionAst> reads, HashSet<string> writes)
    {
        switch (node)
        {
            case ScriptBlockAst { ParamBlock: not null } or ScriptBlockAst { ScriptRequirements: not null }
                or ScriptBlockAst { UsingStatements.Count: > 0 } or ScriptBlockAst { Attributes.Count: > 0 }:
                return "a moved script block cannot have parameters, attributes or requirements";
            case ScriptBlockAst { BeginBlock: null, ProcessBlock: null, CleanBlock: null, DynamicParamBlock: null }: return null;
            case ScriptBlockAst: return "a moved script block cannot have named blocks";
            case NamedBlockAst { Unnamed: true, Traps: null or { Count: 0 } }: return null;
            case NamedBlockAst: return "a moved script block cannot have named blocks or traps";
            case StatementBlockAst { Traps.Count: > 0 }: return "a moved script block cannot have traps";
            case PipelineAst { Background: true }: return "it starts a job";
            case CommandExpressionAst { Redirections.Count: > 0 }: return "it redirects a stream";
            case ForEachStatementAst loop:
                if (loop.Flags != ForEachFlags.None || loop.Label is not null || loop.ThrottleLimit is not null) return "it uses a parallel or labelled loop";
                return Assign(loop.Variable, writes);
            case AssignmentStatementAst assignment: return Assign(assignment.Left, writes);
            case UnaryExpressionAst { TokenKind: TokenKind.PlusPlus or TokenKind.MinusMinus or TokenKind.PostfixPlusPlus or TokenKind.PostfixMinusMinus } u:
                return Assign(u.Child, writes);
            case BinaryExpressionAst b: return CheckBinary(b, writes);
            case VariableExpressionAst v: return CheckVariable(v, reads);
            case MemberExpressionAst m: return CheckMember(m);
            case TypeExpressionAst t: return CheckType(t.TypeName);
            case TypeConstraintAst t: return CheckType(t.TypeName);
            case ScriptBlockExpressionAst s:
                // An argument of a command, or a value in a calculated property that is one.
                return IsArgument(s) ? null : "a script block can only be an argument of an allowed command";
            case CommandAst c: return CheckCommand(c);
            default: return null;
        }
    }

    private static string? Assign(ExpressionAst target, HashSet<string> writes)
    {
        if (target is not VariableExpressionAst { Splatted: false } v || !v.VariablePath.IsUnqualified
            || ScriptBlockCapture.Automatic.Contains(v.VariablePath.UserPath))
        {
            return $"it assigns {target.Extent.Text}, which is not a local variable";
        }
        writes.Add(v.VariablePath.UserPath);
        return null;
    }

    private static string? CheckBinary(BinaryExpressionAst b, HashSet<string> writes)
    {
        switch (b.Operator)
        {
            case TokenKind.Imatch or TokenKind.Cmatch or TokenKind.Inotmatch or TokenKind.Cnotmatch:
                writes.Add("Matches");
                return null;
            // With a string on the right these look up any type by name, and -as converts to it.
            case TokenKind.As or TokenKind.Is or TokenKind.IsNot when b.Right is not TypeExpressionAst:
                return "the type after -is or -as must be a literal";
            default: return null;
        }
    }

    private static string? CheckVariable(VariableExpressionAst v, Dictionary<string, VariableExpressionAst> reads)
    {
        var path = v.VariablePath;
        if (v.Splatted) return "it splats arguments";
        if (!path.IsUnqualified) return $"it reads {v.Extent.Text}, which is not an ordinary variable";
        if (s_ownValues.Contains(path.UserPath)) return null;
        if (ScriptBlockCapture.Automatic.Contains(path.UserPath)) return $"it reads the automatic variable {v.Extent.Text}";
        reads.TryAdd(path.UserPath, v);
        return null;
    }

    private static string? CheckMember(MemberExpressionAst m)
    {
        if (m.Member is not StringConstantExpressionAst name) return "it chooses a member at run time";
        if (s_engineMembers.Contains(name.Value)) return $"it uses .{name.Value}";
        if (m.Static) return m.Expression is TypeExpressionAst ? null : "it uses a static member of a value";
        // [int].Assembly and the like walk from a type into reflection.
        return m.Expression is TypeExpressionAst ? "it reads a type object" : null;
    }

    private string? CheckType(ITypeName type)
    {
        var refused = $"it uses the type [{type.FullName}]";
        if (type is not TypeName || !s_types.TryGetValue(type.FullName, out var expected)) return refused;
        // The caller's own class or enum may carry one of these names.
        if (Root().Find(a => a is TypeDefinitionAst d && d.Name.Equals(type.Name, StringComparison.OrdinalIgnoreCase), true) is not null) return refused;
        if (Root() is ScriptBlockAst { UsingStatements: { Count: > 0 } usings } && usings.Any(static u => u.UsingStatementKind != UsingStatementKind.Namespace)) return refused;
        // [ordered] is syntax and has no type of its own.
        return type.FullName.Equals("ordered", StringComparison.OrdinalIgnoreCase) || type.GetReflectionType() == expected
            || (expected == typeof(PSObject) && type.GetReflectionType() is not null) ? null : refused;
    }

    private string? CheckCommand(CommandAst c)
    {
        if (c.InvocationOperator != TokenKind.Unknown || c.CommandElements[0] is not StringConstantExpressionAst { StringConstantType: StringConstantType.BareWord } word)
            return $"it calls '{Short(c.CommandElements[0])}' indirectly";
        if (c.DefiningKeyword is not null) return "it uses a dynamic keyword";
        var command = _resolver.Resolve(word.Value);
        if (IsFilter(command) && word.Value.Equals(command!.Name, StringComparison.OrdinalIgnoreCase))
        {
            return CheckCall(c, (CmdletInfo)command, out _) is { } problem ? $"{command.Name}: {problem}" : null;
        }
        if (ProxyInfo.Find(command) is not { } proxy || !ReferenceEquals(proxy.Binding?.Session, _session)) return $"it calls {word.Value}";
        if (proxy.Attribute.NoFusion) return $"{word.Value} is marked NoFusion";
        // In the container only the real name exists.
        if (!word.Value.Equals(proxy.Attribute.Command, StringComparison.OrdinalIgnoreCase)) return $"it calls {word.Value} by a name the container does not have";
        if (c.Redirections.Count > 0) return $"it redirects {word.Value}";
        if (_resolver.HasDefaults(word.Value)) return $"$PSDefaultParameterValues changes {word.Value}";
        if (StageArguments.PathParameters(command!).Count > 0) return $"{word.Value} takes a path, which only the host can resolve";
        foreach (var p in c.CommandElements.OfType<CommandParameterAst>())
        {
            if (FusionPlan.IsHostOnly(command!, p)) return $"{p.Extent.Text} acts on the caller's variables";
        }
        return null;
    }

    private static bool IsArgument(ScriptBlockExpressionAst block)
    {
        for (var a = block.Parent; a is not null; a = a.Parent)
        {
            switch (a)
            {
                case CommandAst: return true;
                case HashtableAst or ArrayLiteralAst or CommandExpressionAst: continue;
                // The value of a hashtable entry is a pipeline of one expression.
                case PipelineAst { PipelineElements.Count: 1, Parent: HashtableAst }: continue;
                default: return false;
            }
        }
        return false;
    }

    private bool TryCapture(VariableExpressionAst variable, Ast from, out object? value, out string problem)
    {
        value = null;
        var name = variable.VariablePath.UserPath;
        problem = "";
        if (variable.Splatted || !variable.VariablePath.IsUnqualified || ScriptBlockCapture.Automatic.Contains(name)) problem = $"it reads {variable.Extent.Text}";
        else if (_resolver.Caller.PSVariable.Get(name) is not { } found) problem = $"it reads ${name}, which is not set";
        else if (!TravelsByValue(found.Value, 0)) problem = $"${name} holds a {Unwrap(found.Value)!.GetType().Name}, which would change on the way to the container";
        else if (IsChangedOutside(from, name)) problem = $"${name} is assigned in the same pipeline";
        else value = found.Value;
        return problem.Length == 0;
    }

    private static object? Unwrap(object? value) => value is PSObject { BaseObject: not PSCustomObject } p ? p.BaseObject : value;

    /// <summary>True when the copy the container gets behaves like the original.</summary>
    private static bool TravelsByValue(object? value, int depth)
    {
        value = Unwrap(value);
        if (value is null or string or decimal or DateTime or TimeSpan or Guid or Version or Uri) return true;
        if (value.GetType().IsPrimitive) return true;
        if (depth > 2) return false;
        return value switch
        {
            Hashtable or OrderedDictionary => ((IDictionary)value).Keys.Cast<object>().All(static k => k is string || k.GetType().IsPrimitive)
                && ((IDictionary)value).Values.Cast<object?>().All(v => TravelsByValue(v, depth + 1)),
            Array { Rank: 1 } or ArrayList => ((IList)value).Cast<object?>().All(v => TravelsByValue(v, depth + 1)),
            PSObject p => p.Members.All(static m => m.MemberType is PSMemberTypes.NoteProperty or PSMemberTypes.Method or PSMemberTypes.MemberSet or PSMemberTypes.PropertySet)
                && p.Properties.All(m => TravelsByValue(m.Value, depth + 1)),
            _ => false,
        };
    }

    /// <summary>True when another command of the pipeline may change the variable, which a captured value would not follow.</summary>
    private bool IsChangedOutside(Ast from, string name) => Mentions(_pipeline, name, from, assignedOnly: true)
        || _pipeline.PipelineElements.Where(e => e.Extent.StartOffset > from.Extent.StartOffset || e.Extent.EndOffset < from.Extent.EndOffset)
            .Select(VariableUse.Of).Any(u => u.ChangesAny || u.Changed.Contains(name) || u.Touched.Any(t => VariableUse.NameOf(t).Equals(name, StringComparison.OrdinalIgnoreCase)));

    private Ast Root()
    {
        Ast a = _pipeline;
        while (a.Parent is not null) a = a.Parent;
        return a;
    }

    /// <summary>True when a variable appears in <paramref name="where"/> outside <paramref name="except"/>.</summary>
    private static bool Mentions(Ast where, string name, Ast except, bool assignedOnly) => where.Find(a =>
        a is VariableExpressionAst v && v.VariablePath.UserPath.Split(':')[^1].Equals(name, StringComparison.OrdinalIgnoreCase)
        && (v.Extent.StartOffset < except.Extent.StartOffset || v.Extent.EndOffset > except.Extent.EndOffset)
        && (!assignedOnly || IsAssigned(v)), true) is not null;

    private static bool IsAssigned(VariableExpressionAst v)
    {
        for (Ast child = v, a = v.Parent; a is not null; child = a, a = a.Parent)
        {
            switch (a)
            {
                case AssignmentStatementAst s: return s.Left == child;
                case ForEachStatementAst f: return f.Variable == child;
                case UnaryExpressionAst { TokenKind: TokenKind.PlusPlus or TokenKind.MinusMinus or TokenKind.PostfixPlusPlus or TokenKind.PostfixMinusMinus }: return true;
                case ConvertExpressionAst or ArrayLiteralAst or AttributedExpressionAst or MemberExpressionAst or IndexExpressionAst or ParenExpressionAst: continue;
                default: return false;
            }
        }
        return false;
    }

    internal static string Short(Ast node) => node.Extent.Text is { Length: > 40 } t ? t[..40] + "..." : node.Extent.Text;
}
