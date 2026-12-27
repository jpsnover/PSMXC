using System.Management.Automation;
using System.Management.Automation.Language;
using System.Management.Automation.Runspaces;
using System.Runtime.CompilerServices;

namespace Microsoft.PowerShell.Mxc;

/// <summary>Finds the pipeline a running command was called from, in the text of the script that called it.</summary>
internal static class StatementLocator
{
    private static readonly ConditionalWeakTable<string, Dictionary<(int Line, int Column), CommandAst>> s_scripts = new();

    /// <summary>The command's own element, or null unless the text and the live pipeline agree on everything checked.</summary>
    /// <param name="frame">The caller's place on the call stack: 1 when the command is a function, 0 when it is a cmdlet.</param>
    internal static CommandAst? Find(PSCmdlet running, int frame = 1)
    {
        var me = running.MyInvocation;
        if (me.ScriptLineNumber < 1) return null;    // built through the API: there is no text
        var text = Runspace.DefaultRunspace?.Debugger?.GetCallStack().ElementAtOrDefault(frame)?.Position?.StartScriptPosition?.GetFullScript();
        if (string.IsNullOrEmpty(text)) return null;
        if (!s_scripts.GetValue(text, Index).TryGetValue((me.ScriptLineNumber, me.OffsetInLine), out var command)) return null;
        if (command.Parent is not PipelineAst { Background: false } pipeline) return null;

        // A leading expression is fed to the pipeline and is not counted by the engine.
        var expressions = pipeline.PipelineElements[0] is CommandExpressionAst ? 1 : 0;
        return pipeline.PipelineElements.Count - expressions == me.PipelineLength
            && pipeline.PipelineElements.IndexOf(command) - expressions == me.PipelinePosition - 1 ? command : null;
    }

    private static Dictionary<(int, int), CommandAst> Index(string text)
    {
        var commands = new Dictionary<(int, int), CommandAst>();
        var root = Parser.ParseInput(text, out _, out var errors);
        if (errors.Length > 0) return commands;
        foreach (CommandAst c in root.FindAll(static a => a is CommandAst, true))
            commands.TryAdd((c.Extent.StartLineNumber, c.Extent.StartColumnNumber), c);
        return commands;
    }
}
