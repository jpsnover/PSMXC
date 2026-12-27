using System.Collections;
using System.Management.Automation;
using System.Management.Automation.Language;
using System.Reflection;

namespace Microsoft.PowerShell.Mxc.ProxyGeneration;

/// <summary>
/// Runs another command in place of a cmdlet: in the caller's scope, with the caller's streams, redirections included, and
/// with errors that point at the caller's line.
/// </summary>
internal static class Forwarding
{
    // The parameters come in through a scope of their own, which is gone before the command runs: nothing is declared in
    // the caller's scope (design D38).
    private static readonly ScriptBlockAst s_template = (ScriptBlockAst)ScriptBlock.Create("param($p) x @p").Ast;
    private static readonly CommandAst s_call = (CommandAst)((PipelineAst)s_template.EndBlock.Statements[0]).PipelineElements[0];
    private static readonly PropertyInfo? s_statement = typeof(InvocationInfo).GetProperty("Statement");

    /// <param name="command">The full name of a command, or a CommandInfo.</param>
    /// <param name="inputParameter">The parameter that takes pipeline input, or null when the parameters hold it already.</param>
    /// <param name="output">Gets the output instead of the caller.</param>
    public static void Run(PSCmdlet cmdlet, object command, Hashtable parameters, string? inputParameter = null, Action<PSObject>? output = null)
    {
        // In the middle of a pipeline the command waits for input too, so its item must come that way.
        var input = inputParameter is not null && cmdlet.MyInvocation.ExpectingInput;
        var item = input ? parameters[inputParameter!] : null;
        if (input) parameters.Remove(inputParameter!);
        var at = new CallerExtent(cmdlet.MyInvocation);
        CommandElementAst name = command is string s ? new StringConstantExpressionAst(at, s, StringConstantType.BareWord) : new ConstantExpressionAst(at, command);
        var call = new CommandAst(at, new[] { name, (CommandElementAst)s_call.CommandElements[1].Copy() }, command is string ? TokenKind.Unknown : TokenKind.Ampersand, null);
        var body = new StatementBlockAst(at, new StatementAst[] { new PipelineAst(at, output is null ? new[] { call } : new[] { call, Collector(at, output) }) }, null);
        var script = new ScriptBlockAst(at, (ParamBlockAst)s_template.ParamBlock.Copy(), body, isFilter: false).GetScriptBlock();
        using var pipeline = script.GetSteppablePipeline(cmdlet.MyInvocation.CommandOrigin, new object[] { parameters });
        if (inputParameter is null && cmdlet.MyInvocation.ExpectingInput) pipeline.Begin(false, (EngineIntrinsics)cmdlet.SessionState.PSVariable.GetValue("ExecutionContext"));
        else pipeline.Begin(cmdlet);
        if (input) pipeline.Process(item); else pipeline.Process();
        pipeline.End();
    }

    private static readonly CmdletInfo s_collect = new("Invoke-Collector", typeof(CollectorCommand));
    private static CommandAst Collector(IScriptExtent at, Action<PSObject> output) =>
        new(at, new CommandElementAst[] { new ConstantExpressionAst(at, s_collect), new CommandParameterAst(at, "Take", new ConstantExpressionAst(at, output), at) }, TokenKind.Ampersand, null);

    /// <summary>The place of the call that is forwarded. Its text is only shown, never parsed.</summary>
    private sealed class CallerExtent : IScriptExtent
    {
        private readonly Position _start, _end;

        public CallerExtent(InvocationInfo caller)
        {
            var line = caller.Line ?? "";
            var column = Math.Max(caller.OffsetInLine, 1);
            Text = s_statement?.GetValue(caller) as string is { Length: > 0 } t ? t : line[Math.Min(line.Length, column - 1)..].TrimEnd();
            var lines = Text.Split('\n');
            _start = new(caller.ScriptName, caller.ScriptLineNumber, column, 0, line);
            _end = lines.Length == 1 ? new(caller.ScriptName, caller.ScriptLineNumber, column + Text.Length, Text.Length, line)
                : new(caller.ScriptName, caller.ScriptLineNumber + lines.Length - 1, lines[^1].Length + 1, Text.Length, lines[^1]);
        }

        public string Text { get; }
        public string? File => _start.File;
        public IScriptPosition StartScriptPosition => _start;
        public IScriptPosition EndScriptPosition => _end;
        public int StartLineNumber => _start.LineNumber;
        public int StartColumnNumber => _start.ColumnNumber;
        public int EndLineNumber => _end.LineNumber;
        public int EndColumnNumber => _end.ColumnNumber;
        public int StartOffset => 0;
        public int EndOffset => Text.Length;
    }

    private sealed record Position(string? File, int LineNumber, int ColumnNumber, int Offset, string Line) : IScriptPosition
    {
        public string? GetFullScript() => null;
    }
}

/// <summary>Not exported: hands the output of a forwarded command to the cmdlet that forwarded it.</summary>
[Cmdlet(VerbsLifecycle.Invoke, "Collector")]
public sealed class CollectorCommand : PSCmdlet
{
    [Parameter(Mandatory = true)] public Action<PSObject>? Take { get; set; }
    [Parameter(ValueFromPipeline = true)] public PSObject? InputObject { get; set; }
    protected override void ProcessRecord()
    {
        // With 2>&1 and the like the caller gets the records of other streams as output, and so they come by here.
        if (InputObject?.BaseObject is ErrorRecord or InformationalRecord or InformationRecord) WriteObject(InputObject);
        else if (InputObject is not null) Take!(InputObject);
    }
}
