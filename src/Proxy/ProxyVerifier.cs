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
        try { Check(script, metadata); }
        catch (InvalidDataException e)
        {
            throw new MxcException("MxcProxyRefused", $"No proxy was written for {metadata.Name} {metadata.Version}: the script generated for it does not have the expected form: {e.Message}. This is a fault in the proxy generator, version {ProxyGenerator.Version}, not in your policy. Report it with the module's name and version and the output of Get-Error.", inner: e);
        }
    }

    private static void Check(string script, ProxyMetadata metadata)
    {
        var ast = Parser.ParseInput(script, out _, out var errors);
        if (errors.Length > 0) throw Refuse($"line {errors[0].Extent.StartLineNumber} does not parse ({errors[0].ErrorId})");
        if (ast.ParamBlock is not null || ast.BeginBlock is not null || ast.ProcessBlock is not null || ast.CleanBlock is not null
            || ast.DynamicParamBlock is not null || ast.UsingStatements.Count != 1 || ast.UsingStatements[0].Extent.Text != ProxyGenerator.Using || ast.EndBlock.Traps is not null) throw Refuse("it has more than functions, or another using statement");
        var statements = ast.EndBlock.Statements;
        var export = ProxyGenerator.NeedsExport(metadata);
        if (statements.Count != metadata.Commands.Count + (export ? 1 : 0)) throw Refuse($"it has {statements.Count} statements for {metadata.Commands.Count} commands");
        if (export && statements[^1].Extent.Text != ProxyGenerator.Export) throw Refuse("its last statement is not the export");
        for (var i = 0; i < metadata.Commands.Count; i++)
        {
            if (statements[i] is not FunctionDefinitionAst f || f.IsFilter || f.IsWorkflow || f.Parameters is not null || f.Name != metadata.Commands[i].Name)
                throw Refuse($"statement {i + 1} is not the function {metadata.Commands[i].Name}");
            Function(f, metadata.Commands[i]);
        }
    }

    private static void Function(FunctionDefinitionAst f, ProxyCommand c)
    {
        var body = f.Body;
        if (body.UsingStatements.Count > 0) throw Refuse($"{f.Name} has a using statement");
        Block(f.Name, body.BeginBlock, ProxyGenerator.Begin);
        Block(f.Name, body.ProcessBlock, ProxyGenerator.Process);
        Block(f.Name, body.EndBlock, ProxyGenerator.End);
        Block(f.Name, body.CleanBlock, ProxyGenerator.Clean);
        if (body.DynamicParamBlock is not null) Block(f.Name, body.DynamicParamBlock, ProxyGenerator.DynamicParam);
        if (body.ParamBlock is null) throw Refuse($"{f.Name} has no parameter block");
        foreach (var a in body.ParamBlock.Attributes) Attribute(f.Name, a);
        var expected = c.DeclaredParameters.Select(p => p.Name).ToList();
        if (!c.IsAdvanced) { expected.Add(ProxyCommand.InputParameter); expected.Add(ProxyCommand.ArgumentsParameter); }
        if (!expected.SequenceEqual(body.ParamBlock.Parameters.Select(p => p.Name.VariablePath.UserPath))) throw Refuse($"{f.Name} does not have the {expected.Count} parameters it should");
        foreach (var p in body.ParamBlock.Parameters)
        {
            if (p.DefaultValue is not null) throw Refuse($"{p.Name} of {f.Name} has a default value");
            foreach (var a in p.Attributes)
            {
                if (a is AttributeAst attribute) Attribute(f.Name, attribute);
                else if (!HostType.IsKnownLiteral(a.TypeName.FullName)) throw Refuse($"{p.Name} of {f.Name} has the type {Names.Show(a.TypeName.FullName)}");
            }
        }
    }

    private static void Block(string function, NamedBlockAst? block, string text)
    {
        if (block is null || block.Extent.Text != text) throw Refuse($"{function} has a block that differs from the template at line {block?.Extent.StartLineNumber ?? 0}");
    }

    private static void Attribute(string function, AttributeAst a)
    {
        if (!s_attributes.Contains(a.TypeName.FullName)) throw Refuse($"{function} has the attribute {Names.Show(a.TypeName.FullName)}");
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
            if (!ok) throw Refuse($"{function} has the attribute {a.TypeName.FullName} with an argument that is not a constant ({e.GetType().Name})");
        }
    }

    private static InvalidDataException Refuse(string why) => new(why);
}
