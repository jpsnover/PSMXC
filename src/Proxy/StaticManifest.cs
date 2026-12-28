using System.Collections;
using System.Management.Automation.Language;

namespace Microsoft.PowerShell.Mxc.ProxyGeneration;

/// <summary>
/// Reads a .psd1 without running it. Literals, arrays, hashtables, $PSScriptRoot, $PSEdition, $true, $false, $null and
/// if/else on them are understood; anything else reads as <see cref="Unknown"/>, and a caller that needs it refuses.
/// </summary>
internal static class StaticManifest
{
    public static readonly object Unknown = new();

    public static Hashtable Read(string path)
    {
        var text = File.ReadAllText(path);
        if (!StartsWithHashtable(text)) throw Bad(path, "it does not start with a hashtable");
        var ast = Parser.ParseInput(text, path, out _, out var errors);
        if (errors.Length > 0) throw Bad(path, $"line {errors[0].Extent.StartLineNumber}: {Names.Clause(errors[0].Message)}");
        if (ast.EndBlock is not { Statements.Count: 1 } end || ast.UsingStatements.Count > 0 || ast.ParamBlock is not null
            || end.Statements[0] is not PipelineAst { PipelineElements.Count: 1 } p || p.PipelineElements[0] is not CommandExpressionAst { Expression: HashtableAst table })
            throw Bad(path, "it is not a single hashtable");
        return Table(table, Path.GetDirectoryName(path)!);
    }

    /// <summary>Checked before parsing: "using module" would make the parser look modules up.</summary>
    private static bool StartsWithHashtable(string s)
    {
        for (var i = 0; i < s.Length; i++)
        {
            if (char.IsWhiteSpace(s[i]) || s[i] == '\uFEFF') continue;
            if (s[i] == '#') { while (i < s.Length && s[i] is not ('\n' or '\r')) i++; continue; }
            if (string.CompareOrdinal(s, i, "<#", 0, 2) == 0) { i = s.IndexOf("#>", i + 2, StringComparison.Ordinal); if (i < 0) return false; i++; continue; }
            return string.CompareOrdinal(s, i, "@{", 0, 2) == 0;
        }
        return false;
    }

    private static MxcException Bad(string path, string why) => new("MxcManifestInvalid", $"The manifest {path} can't be read as data: {why}. A manifest is one hashtable, @{{ ... }}, with only comments before it and nothing after it.");

    private static Hashtable Table(HashtableAst t, string root)
    {
        var result = new Hashtable(StringComparer.OrdinalIgnoreCase);
        foreach (var (key, value) in t.KeyValuePairs)
            if (key is ConstantExpressionAst k && k.Value is not null) result[k.Value.ToString()!] = Statement(value, root);
        return result;
    }

    private static object? Statement(StatementAst s, string root)
    {
        switch (s)
        {
            case PipelineAst { PipelineElements.Count: 1, Background: false } p when p.PipelineElements[0] is CommandExpressionAst { Redirections.Count: 0 } c:
                return Expression(c.Expression, root);
            case IfStatementAst i:
                foreach (var (condition, body) in i.Clauses)
                {
                    var test = Statement(condition as StatementAst, root);
                    if (ReferenceEquals(test, Unknown)) return Unknown;
                    if (System.Management.Automation.LanguagePrimitives.IsTrue(test)) return Block(body, root);
                }
                return i.ElseClause is null ? null : Block(i.ElseClause, root);
            default: return Unknown;
        }
    }

    private static object? Block(StatementBlockAst b, string root) => b.Statements.Count == 1 ? Statement(b.Statements[0], root) : Unknown;

    private static object? Expression(ExpressionAst e, string root)
    {
        switch (e)
        {
            case ConstantExpressionAst c: return c.Value;
            case HashtableAst h: return Table(h, root);
            case ParenExpressionAst { Pipeline: PipelineAst p }: return Statement(p, root);
            case ArrayLiteralAst a: return List(a.Elements.Select(x => Expression(x, root)));
            case ArrayExpressionAst a:
                var items = a.SubExpression.Statements.Select(s => Statement(s, root)).ToList();
                return List(items.SelectMany(x => x is object?[] inner ? inner : new[] { x }));
            case VariableExpressionAst v:
                return v.VariablePath.UserPath.ToLowerInvariant() switch
                {
                    "true" => true, "false" => false, "null" => null, "psscriptroot" => root, "psedition" => "Core",
                    _ => Unknown,
                };
            case ExpandableStringExpressionAst x:
                // Only variables above may appear; the parts are joined, never expanded as script.
                var text = x.Value;
                foreach (var nested in x.NestedExpressions)
                {
                    if (nested is not VariableExpressionAst || Expression(nested, root) is not string s) return Unknown;
                    text = text.Replace(nested.Extent.Text, s, StringComparison.Ordinal);
                }
                return text;
            case UnaryExpressionAst { TokenKind: TokenKind.Not or TokenKind.Exclaim } u:
                var operand = Expression(u.Child, root);
                return ReferenceEquals(operand, Unknown) ? Unknown : !System.Management.Automation.LanguagePrimitives.IsTrue(operand);
            case BinaryExpressionAst { Operator: TokenKind.Ieq or TokenKind.Ine or TokenKind.Ceq or TokenKind.Cne } b:
                object? left = Expression(b.Left, root), right = Expression(b.Right, root);
                if (left is not string l || right is not string r) return Unknown;
                var equal = l.Equals(r, b.Operator is TokenKind.Ceq or TokenKind.Cne ? StringComparison.Ordinal : StringComparison.OrdinalIgnoreCase);
                return b.Operator is TokenKind.Ieq or TokenKind.Ceq ? equal : !equal;
            default: return Unknown;
        }
    }

    private static object?[] List(IEnumerable<object?> items) => items.ToArray();
}
