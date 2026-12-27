using System.Collections;
using System.Collections.Specialized;
using System.Management.Automation;
using System.Management.Automation.Language;
using System.Runtime.CompilerServices;

namespace Microsoft.PowerShell.Mxc;

/// <summary>
/// Finds variables that connect the script before a contained command with the script after it, in one statement. The two
/// sides see the same object in process, because each object passes through the whole pipeline before the next one starts.
/// A guess that a variable is changed costs time only; a change that is missed gives a wrong result. So this guesses.
/// </summary>
internal static class SharedVariables
{
    /// <summary>True when one side may change a variable that the other side uses.</summary>
    internal static bool Connect(CommandAst me, PipelineAst pipeline, PSVariableIntrinsics variables, IDictionary? defaults)
    {
        var before = new Side(variables);
        var after = new Side(variables);
        foreach (var e in pipeline.PipelineElements.TakeWhile(e => e != me)) before.Add(e);
        if (before.IsEmpty && defaults is null) return false;
        before.AddParameters(defaults, static key => key[(key.LastIndexOf(':') + 1)..].Trim());

        foreach (var e in pipeline.PipelineElements.SkipWhile(e => e != me).Skip(1)) after.Add(e);
        // In . { A | B } | C the output of B goes on to C.
        for (Ast child = pipeline, a = pipeline.Parent; a is not null; child = a, a = a.Parent)
        {
            if (a is PipelineAst outer) foreach (var e in outer.PipelineElements.SkipWhile(e => e != child).Skip(1)) after.Add(e);
        }
        return before.Affects(after) || after.Affects(before);
    }

    /// <summary>One side of the command, with the script blocks its variables hold now.</summary>
    private sealed class Side
    {
        private const int MaxItems = 64;    // calculated properties and the like; a longer list is data

        private readonly HashSet<string> _used = new(StringComparer.OrdinalIgnoreCase);
        private readonly HashSet<string> _changed = new(StringComparer.OrdinalIgnoreCase);
        private readonly HashSet<Ast> _seen = new();
        private readonly PSVariableIntrinsics _variables;
        private bool _usesAny;
        private bool _changesAny;

        internal Side(PSVariableIntrinsics variables) => _variables = variables;

        internal bool IsEmpty => _used.Count == 0 && _changed.Count == 0 && !_usesAny && !_changesAny;

        internal bool Affects(Side other) => (_changesAny && (other._usesAny || other._used.Count > 0))
            || (_changed.Count > 0 && (other._usesAny || other._used.Overlaps(_changed)));

        internal void Add(Ast script)
        {
            if (!_seen.Add(script)) return;
            var text = VariableUse.Of(script);
            _used.UnionWith(text.Used);
            _changed.UnionWith(text.Changed);
            _usesAny |= text.UsesAny;
            _changesAny |= text.ChangesAny;
            foreach (var path in text.Touched) if (!IsImmutable(_variables.GetValue(path))) _changed.Add(VariableUse.NameOf(path));
            foreach (var path in text.Paths) AddBlocks(_variables.GetValue(path), 0);
            foreach (var path in text.Splatted) AddSplatted(_variables.GetValue(path));
        }

        /// <summary>Parameters that name a variable, by what they were given.</summary>
        internal void AddParameters(IDictionary? values, Func<string, string> parameter)
        {
            if (values is null) return;
            foreach (DictionaryEntry e in values)
            {
                if (!VariableUse.NamesVariable(parameter(e.Key.ToString() ?? ""))) continue;
                if (Unwrap(e.Value) is string name) _changed.Add(VariableUse.NameOf(name.TrimStart('+')));
                else _changesAny = true;
            }
        }

        private void AddSplatted(object? value)
        {
            value = Unwrap(value);
            if (value is IDictionary named) AddParameters(named, static key => key);
            // $args keeps the names it was given as "-Name" elements.
            else if (value is object[] list && list.Any(static v => v?.ToString() is ['-', .. var name] && VariableUse.NamesVariable(name.TrimEnd(':')))) _changesAny = true;
        }

        private void AddBlocks(object? value, int depth)
        {
            switch (Unwrap(value))
            {
                case ScriptBlock block: Add(block.Ast); break;
                case object[] { Length: <= MaxItems } list when depth < 3:
                    foreach (var item in list) AddBlocks(item, depth + 1);
                    break;
                case IDictionary { Count: <= MaxItems } table and (Hashtable or OrderedDictionary) when depth < 3:
                    foreach (var item in table.Values) AddBlocks(item, depth + 1);
                    break;
            }
        }

        private static object? Unwrap(object? value) => value is PSObject o ? o.BaseObject : value;

        private static bool IsImmutable(object? value) => Unwrap(value) is null or string or decimal or DateTime or TimeSpan or Guid or Version or Uri or Type
            || Unwrap(value)!.GetType() is { IsPrimitive: true } or { IsEnum: true };
    }
}

/// <summary>The variables a piece of script uses and may change, as far as its text shows. The same for every call.</summary>
internal sealed class VariableUse
{
    private static readonly ConditionalWeakTable<Ast, VariableUse> s_known = new();

    /// <summary>Each script block has its own of these, or they never change.</summary>
    private static readonly HashSet<string> s_own = Names("_", "PSItem", "this", "input", "args", "foreach", "switch", "true", "false", "null", "?", "^", "$", "PSCmdlet");

    private static readonly HashSet<string> s_changeVariable = Names("Set-Variable", "sv", "set", "New-Variable", "nv", "Clear-Variable", "clv", "Remove-Variable", "rv");
    private static readonly HashSet<string> s_getVariable = Names("Get-Variable", "gv");
    private static readonly HashSet<string> s_runText = Names("Invoke-Expression", "iex");

    /// <summary>Members that reach variables by a name in a string.</summary>
    private static readonly HashSet<string> s_runTextMembers = Names("PSVariable", "InvokeScript", "ExpandString");

    /// <summary>Methods that only look. Others may change their object or an argument.</summary>
    private static readonly HashSet<string> s_lookMethods = Names("Contains", "ContainsKey", "TryGetValue", "IndexOf", "ToString", "Equals", "GetType");

    /// <summary>Parameters that take the name of a variable, with the shortest form that cannot mean another one.</summary>
    private static readonly (string Name, int Shortest)[] s_parameters =
    {
        ("OutVariable", 4), ("ErrorVariable", 6), ("WarningVariable", 8), ("InformationVariable", 12), ("PipelineVariable", 2), ("Variable", 2),
        ("ov", 2), ("ev", 2), ("wv", 2), ("iv", 2), ("pv", 2),
    };

    private static readonly string[] s_switches = { "Force", "PassThru", "WhatIf", "wi", "Confirm", "cf", "Verbose", "vb", "Debug", "db" };

    internal HashSet<string> Used { get; } = Names();
    internal HashSet<string> Changed { get; } = Names();
    /// <summary>Paths of variables whose object is handed to a method, which changes it only if the object can change.</summary>
    internal HashSet<string> Touched { get; } = Names();
    /// <summary>Paths of all variables in the text, to look their values up.</summary>
    internal HashSet<string> Paths { get; } = Names();
    internal HashSet<string> Splatted { get; } = Names();
    /// <summary>A name is not in the text.</summary>
    internal bool UsesAny { get; private set; }
    internal bool ChangesAny { get; private set; }

    internal static VariableUse Of(Ast script) => s_known.GetValue(script, static a => new VariableUse(a));

    /// <summary>The name without a scope or drive. Two variables that differ only in that count as one.</summary>
    internal static string NameOf(string path) => path[(path.LastIndexOf(':') + 1)..];

    internal static bool NamesVariable(string parameter) => s_parameters.Any(p => parameter.Length >= p.Shortest && p.Name.StartsWith(parameter, StringComparison.OrdinalIgnoreCase));

    private static HashSet<string> Names(params string[] names) => new(names, StringComparer.OrdinalIgnoreCase);

    private VariableUse(Ast script)
    {
        foreach (var a in script.FindAll(static _ => true, searchNestedScriptBlocks: true))
        {
            if (a is MemberExpressionAst { Member: StringConstantExpressionAst member } && s_runTextMembers.Contains(member.Value)) UsesAny = ChangesAny = true;
            switch (a)
            {
                case VariableExpressionAst v: Use(v); break;
                case AssignmentStatementAst s: Change(s.Left); break;
                case UnaryExpressionAst { TokenKind: TokenKind.PlusPlus or TokenKind.MinusMinus or TokenKind.PostfixPlusPlus or TokenKind.PostfixMinusMinus } u:
                    Change(u.Child);
                    break;
                case ForEachStatementAst f: Change(f.Variable); break;
                case ParameterAst p: Change(p.Name); break;
                case DataStatementAst { Variable: { } name }: Changed.Add(name); break;
                case ConvertExpressionAst c when c.Type.TypeName.Name.Equals("ref", StringComparison.OrdinalIgnoreCase): Change(c.Child); break;
                case InvokeMemberExpressionAst m when m.Member is not StringConstantExpressionAst method || !s_lookMethods.Contains(method.Value):
                    Touch(m.Expression);
                    foreach (var argument in m.Arguments ?? Enumerable.Empty<ExpressionAst>()) Touch(argument);
                    break;
                case BinaryExpressionAst { Operator: TokenKind.Imatch or TokenKind.Cmatch or TokenKind.Inotmatch or TokenKind.Cnotmatch }: Changed.Add("Matches"); break;
                case SwitchStatementAst s when s.Flags.HasFlag(SwitchFlags.Regex): Changed.Add("Matches"); break;
                case StringConstantExpressionAst text: UsePath(text.Value, isConstant: true); break;
                case ExpandableStringExpressionAst text: UsePath(text.Value, isConstant: false); break;
                case CommandAst c: ReadCommand(c, isNested: c != script); break;
            }
        }
    }

    private void Use(VariableExpressionAst v)
    {
        var path = PathOf(v);
        if (v.Splatted) Splatted.Add(path);
        if (s_own.Contains(path)) return;
        Used.Add(NameOf(path));
        if (!v.VariablePath.IsDriveQualified) Paths.Add(path);
    }

    private static string PathOf(VariableExpressionAst v) => v.Parent is UsingExpressionAst ? NameOf(v.VariablePath.UserPath) : v.VariablePath.UserPath;

    private static IEnumerable<VariableExpressionAst> In(Ast target) => target.FindAll(static a => a is VariableExpressionAst, true).Cast<VariableExpressionAst>()
        .Where(static v => !s_own.Contains(PathOf(v)));

    private void Change(Ast target) => Changed.UnionWith(In(target).Select(static v => NameOf(PathOf(v))));

    private void Touch(Ast target)
    {
        foreach (var v in In(target))
        {
            if (!v.VariablePath.IsDriveQualified) Touched.Add(PathOf(v));    // also variable:x
            // $env:x is a string, which no method changes. What another drive holds is not known.
            else if (!v.VariablePath.DriveName.Equals("env", StringComparison.OrdinalIgnoreCase)) Changed.Add(NameOf(PathOf(v)));
        }
    }

    /// <summary>variable:x and env:x, as an argument of Set-Item, Get-Content and the like.</summary>
    private void UsePath(string text, bool isConstant)
    {
        if (!text.StartsWith("variable:", StringComparison.OrdinalIgnoreCase) && !text.StartsWith("env:", StringComparison.OrdinalIgnoreCase)) return;
        var name = NameOf(text).Trim('\\', '/');
        if (!isConstant || name.Length == 0 || WildcardPattern.ContainsWildcardCharacters(name)) UsesAny = ChangesAny = true;
        else { Used.Add(name); Changed.Add(name); }
    }

    private void ReadCommand(CommandAst command, bool isNested)
    {
        if (isNested) Changed.Add("LASTEXITCODE");
        var name = command.GetCommandName() is { } called ? called[(called.LastIndexOf('\\') + 1)..] : "";
        if (s_runText.Contains(name)) UsesAny = ChangesAny = true;
        var isGet = s_getVariable.Contains(name);
        if (isGet || s_changeVariable.Contains(name))
        {
            var names = Constants(NameArgument(command, isGet));
            if (names is not null) (isGet ? Used : Changed).UnionWith(names.Select(NameOf));
            else if (isGet) UsesAny = true;
            else ChangesAny = true;
        }
        foreach (var p in command.CommandElements.OfType<CommandParameterAst>())
        {
            if (p.ParameterName.EndsWith("match", StringComparison.OrdinalIgnoreCase)) Changed.Add("Matches");    // Where-Object Name -match
            if (!NamesVariable(p.ParameterName)) continue;
            if (Constants(ArgumentOf(command, p)) is { } names) Changed.UnionWith(names.Select(static n => NameOf(n.TrimStart('+'))));
            else ChangesAny = true;
        }
    }

    private static CommandElementAst? ArgumentOf(CommandAst command, CommandParameterAst parameter) =>
        parameter.Argument ?? command.CommandElements.ElementAtOrDefault(command.CommandElements.IndexOf(parameter) + 1);

    /// <summary>What -Name of a variable cmdlet gets, by name or as the first argument without one.</summary>
    private static CommandElementAst? NameArgument(CommandAst command, bool isGet)
    {
        CommandElementAst? first = null;
        for (var i = 1; i < command.CommandElements.Count; i++)
        {
            if (command.CommandElements[i] is not CommandParameterAst p) { first ??= command.CommandElements[i]; continue; }
            if ("Name".StartsWith(p.ParameterName, StringComparison.OrdinalIgnoreCase)) return ArgumentOf(command, p);
            var isSwitch = s_switches.Any(s => s.StartsWith(p.ParameterName, StringComparison.OrdinalIgnoreCase))
                || (isGet && "ValueOnly".StartsWith(p.ParameterName, StringComparison.OrdinalIgnoreCase));
            if (!isSwitch && p.Argument is null) i++;
        }
        return first;
    }

    /// <summary>The strings an argument consists of, or null when the text does not show them all.</summary>
    private static List<string>? Constants(Ast? argument)
    {
        var all = new List<string>();
        return Collect(argument) ? all : null;

        bool Collect(Ast? a)
        {
            switch (a)
            {
                case ConstantExpressionAst { Value: { } value } when value.ToString() is { } text && !WildcardPattern.ContainsWildcardCharacters(text):
                    all.Add(text);
                    return true;
                case ArrayLiteralAst list: return list.Elements.All(Collect);
                case ParenExpressionAst { Pipeline: PipelineAst { PipelineElements: [CommandExpressionAst e] } }: return Collect(e.Expression);
                default: return false;
            }
        }
    }
}
