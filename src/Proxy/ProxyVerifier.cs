using System.Management.Automation.Language;

namespace Microsoft.PowerShell.Mxc.ProxyGeneration;

/// <summary>
/// Second line of defence: parses generated script and accepts only the template's shape. Validation should make a
/// failure impossible, so a failure here means a bug in the generator, and nothing is written.
/// </summary>
internal static class ProxyVerifier
{
    private static readonly HashSet<string> s_attributes = new(StringComparer.Ordinal)
    {
        "CmdletBinding", "MxcProxy", "OutputType", "Alias", "Parameter", "MxcPath",
        "AllowNull", "AllowEmptyString", "AllowEmptyCollection", "ValidateSet", "ArgumentCompletions", "ArgumentCompleter",
    };

    public static void Verify(string script, ProxyMetadata metadata)
    {
        var ast = Parser.ParseInput(script, out _, out var errors);
        if (errors.Length > 0) throw Refuse($"it does not parse: {errors[0].Message}");
        if (ast.ParamBlock is not null || ast.BeginBlock is not null || ast.ProcessBlock is not null || ast.CleanBlock is not null
            || ast.DynamicParamBlock is not null || ast.UsingStatements.Count != 1 || ast.UsingStatements[0].Extent.Text != ProxyGenerator.Using || ast.EndBlock.Traps is not null) throw Refuse("unexpected blocks");
        var statements = ast.EndBlock.Statements;
        var export = ProxyGenerator.NeedsExport(metadata);
        if (statements.Count != metadata.Commands.Count + (export ? 1 : 0)) throw Refuse("unexpected statements");
        if (export && statements[^1].Extent.Text != ProxyGenerator.Export) throw Refuse("unexpected last statement");
        for (var i = 0; i < metadata.Commands.Count; i++)
        {
            if (statements[i] is not FunctionDefinitionAst f || f.IsFilter || f.IsWorkflow || f.Parameters is not null || f.Name != metadata.Commands[i].Name)
                throw Refuse($"unexpected statement {i}");
            Function(f, metadata.Commands[i]);
        }
    }

    private static void Function(FunctionDefinitionAst f, ProxyCommand c)
    {
        var body = f.Body;
        if (body.UsingStatements.Count > 0) throw Refuse("unexpected using");
        Block(body.BeginBlock, ProxyGenerator.Begin);
        Block(body.ProcessBlock, ProxyGenerator.Process);
        Block(body.EndBlock, ProxyGenerator.End);
        Block(body.CleanBlock, ProxyGenerator.Clean);
        if (body.DynamicParamBlock is not null) Block(body.DynamicParamBlock, ProxyGenerator.DynamicParam);
        if (body.ParamBlock is null) throw Refuse("a parameter block is missing");
        foreach (var a in body.ParamBlock.Attributes) Attribute(a);
        var expected = c.DeclaredParameters.Select(p => p.Name).ToList();
        if (!c.IsAdvanced) { expected.Add(ProxyCommand.InputParameter); expected.Add(ProxyCommand.ArgumentsParameter); }
        if (!expected.SequenceEqual(body.ParamBlock.Parameters.Select(p => p.Name.VariablePath.UserPath))) throw Refuse("unexpected parameters");
        foreach (var p in body.ParamBlock.Parameters)
        {
            if (p.DefaultValue is not null) throw Refuse("a parameter has a default value");
            foreach (var a in p.Attributes)
            {
                if (a is AttributeAst attribute) Attribute(attribute);
                else if (!HostType.IsKnownLiteral(a.TypeName.FullName)) throw Refuse($"unexpected type {a.TypeName.FullName}");
            }
        }
    }

    private static void Block(NamedBlockAst? block, string text)
    {
        if (block is null || block.Extent.Text != text) throw Refuse("a block differs from the template");
    }

    private static void Attribute(AttributeAst a)
    {
        if (!s_attributes.Contains(a.TypeName.FullName)) throw Refuse($"unexpected attribute {a.TypeName.FullName}");
        foreach (var e in a.PositionalArguments.Concat(a.NamedArguments.Select(n => n.Argument)))
        {
            var ok = e switch
            {
                StringConstantExpressionAst s => s.StringConstantType == StringConstantType.SingleQuoted,
                ConstantExpressionAst => true,
                VariableExpressionAst v => v.VariablePath.UserPath is "true" or "false",
                TypeExpressionAst t => a.TypeName.FullName == "ArgumentCompleter" && t.TypeName.FullName == "MxcProxyCompleter",
                _ => false,
            };
            if (!ok) throw Refuse($"unexpected attribute argument {e.GetType().Name}");
        }
    }

    private static MxcException Refuse(string why) => new("MxcProxyRefused", $"The generated proxy was refused: {why}.");
}
