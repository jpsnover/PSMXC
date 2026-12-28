using System.Collections.Concurrent;
using System.Diagnostics;
using System.Runtime.CompilerServices;
using System.Management.Automation;
using System.Management.Automation.Language;
using System.Management.Automation.Runspaces;

namespace Microsoft.PowerShell.Mxc;

/// <summary>Installs the command lookup handler with the module, and takes it out again with it.</summary>
public sealed class MxcCommandLookupInitializer : IModuleAssemblyInitializer, IModuleAssemblyCleanup
{
    public void OnImport()
    {
        LoadOverridden();
        MxcCommandLookup.Install();
    }

    // Of two cmdlets with a name the one imported later wins. Start-Process's module is loaded on first use, so it must
    // be there before ours is. It is named by its path under $PSHOME, so no other module of that name can be taken.
    private static void LoadOverridden() => ScriptBlock.Create(
            "Microsoft.PowerShell.Core\\Import-Module -Name ([IO.Path]::Combine($PSHOME, 'Modules', 'Microsoft.PowerShell.Management', " +
            "'Microsoft.PowerShell.Management.psd1')) -Global -Verbose:$false")
        .Invoke();
    public void OnRemove(PSModuleInfo psModuleInfo) => MxcCommandLookup.Uninstall();
}

/// <summary>
/// $PSNativeCommandMxcPolicy and pwsh -MxcPolicy (docs/design.md D51): a program PowerShell is about to run is replaced
/// by a script block that runs it contained. The engine ignores what a lookup handler throws and then runs the program,
/// so every failure here must replace the program with a refusal instead.
/// </summary>
internal sealed class MxcCommandLookup
{
    private static readonly ConditionalWeakTable<Runspace, MxcCommandLookup> s_installed = new();
    private static readonly ConcurrentDictionary<string, ApplicationInfo> s_programs = new(StringComparer.Ordinal);
    private static readonly ConcurrentDictionary<string, ScriptBlock> s_blocks = new(StringComparer.Ordinal);

    [ThreadStatic] private static int s_suppressed;

    private readonly CommandInvocationIntrinsics _commands;
    private readonly EventHandler<CommandLookupEventArgs>? _previous;
    private readonly EventHandler<CommandLookupEventArgs> _handler;
    private bool _removed;
    private bool _warned;

    private MxcCommandLookup(CommandInvocationIntrinsics commands)
    {
        _commands = commands;
        _previous = commands.PostCommandLookupAction;
        _handler = OnLookup;
        commands.PostCommandLookupAction = _handler;
    }

    public static void Install()
    {
        if (Runspace.DefaultRunspace is not { } runspace || s_installed.TryGetValue(runspace, out _)) return;
        var found = ScriptBlock.Create("$ExecutionContext.InvokeCommand").InvokeReturnAsIs();
        if (((found as PSObject)?.BaseObject ?? found) is CommandInvocationIntrinsics commands)
            s_installed.Add(runspace, new MxcCommandLookup(commands));
    }

    public static void Uninstall()
    {
        if (Runspace.DefaultRunspace is not { } runspace || !s_installed.TryGetValue(runspace, out var installed)) return;
        s_installed.Remove(runspace);
        installed._removed = true;
        // A handler set over ours stays; ours then only passes on to the one that was there before.
        if (installed._commands.PostCommandLookupAction == installed._handler)
            installed._commands.PostCommandLookupAction = installed._previous;
    }

    /// <summary>For this module's own lookups of a program, which must find the program.</summary>
    public static IDisposable Suppress()
    {
        s_suppressed++;
        return new Restore();
    }

    private sealed class Restore : IDisposable
    {
        public void Dispose() => s_suppressed--;
    }

    private void OnLookup(object? sender, CommandLookupEventArgs e)
    {
        // Its failure must not keep ours from running.
        try { _previous?.Invoke(sender, e); }
        catch (Exception x) when (x is not PipelineStoppedException) { WarnOfPrevious(e.CommandName, x); }
        if (_removed || s_suppressed > 0 || e.Command is not ApplicationInfo program) return;

        ScriptBlock? replacement;
        try
        {
            if (IsPwsh(program.Name) && StatementAsksForPolicy()) replacement = Run(program, shell: true);
            else replacement = NativePolicy() is null ? null : Run(program, shell: false);
            if (replacement is not null && AsksOnly()) return;
        }
        catch (Exception x)
        {
            replacement = MxcRedirectedProgram.Refuse(program.Path, new MxcRefusalException("MxcContainmentUndecided",
                $"'{program.Name}' was not run: how to contain it could not be decided: {x.Message} " +
                "Check the value of $PSNativeCommandMxcPolicy, and the -MxcPolicy of the statement.", x));
        }
        if (replacement is null) return;
        e.CommandScriptBlock = replacement;
        e.StopSearch = true;
    }

    // Once: this runs at every lookup. It is written to the host, which takes no command lookup and no preference of the
    // caller, either of which could end this handler before it has contained the program.
    private void WarnOfPrevious(string command, Exception failure)
    {
        if (_warned) return;
        _warned = true;
        try
        {
            ScriptBlock.Create("$Host.UI.WriteWarningLine($args[0])").InvokeReturnAsIs(MxcTerminalText.Output(
                $"The command lookup handler that was set before Microsoft.PowerShell.Mxc was imported failed at '{command}': " +
                $"{failure.Message} Containment goes on without it. Fix or remove that $ExecutionContext.InvokeCommand." +
                "PostCommandLookupAction. This is said once."));
        }
        catch (Exception x) when (x is not PipelineStoppedException)
        {
            // A warning that cannot be shown must not keep the program from being contained.
        }
    }

    // $ExecutionContext.InvokeCommand.GetCommand, which modules and prompts use, asks where a program is and does not run
    // it. Only that is left alone: a caller that the stack does not show as exactly that is taken to run the program.
    private static bool AsksOnly()
    {
        var frames = new StackTrace(false).GetFrames();
        static bool Is(StackFrame frame, string type, string method) =>
            frame.GetMethod() is { DeclaringType: { } declaring } called && declaring.Name == type && called.Name == method;
        var i = 0;
        while (i < frames.Length && !Is(frames[i], "CommandDiscovery", "LookupCommandInfo")) i++;
        while (i < frames.Length && Is(frames[i], "CommandDiscovery", "LookupCommandInfo")) i++;
        return i < frames.Length && Is(frames[i], "CommandInvocationIntrinsics", "GetCommand");
    }

    /// <summary>The value of $PSNativeCommandMxcPolicy where the program is called, or null when it is not set.</summary>
    internal static object? NativePolicy()
    {
        var value = ScriptBlock.Create("Microsoft.PowerShell.Core\\Set-StrictMode -Off; $PSNativeCommandMxcPolicy").InvokeReturnAsIs();
        if (value is PSObject { BaseObject: not PSCustomObject } wrapped) value = wrapped.BaseObject;
        return value is null || value == System.Management.Automation.Internal.AutomationNull.Value || value is string { Length: 0 } ? null : value;
    }

    private static bool IsPwsh(string name) => Path.GetFileNameWithoutExtension(name).Equals("pwsh",
        OperatingSystem.IsWindows() ? StringComparison.OrdinalIgnoreCase : StringComparison.Ordinal);

    // The lookup carries no arguments, so the statement being run is read. A pwsh that is missed here (-MxcPolicy
    // from a splat) runs as usual, and refuses -MxcPolicy, which it does not know, without running anything.
    private static bool StatementAsksForPolicy()
    {
        var found = ScriptBlock.Create("(Microsoft.PowerShell.Utility\\Get-PSCallStack)[1].Position.Text").InvokeReturnAsIs();
        var text = ((found as PSObject)?.BaseObject ?? found) as string;
        if (string.IsNullOrEmpty(text)) return false;
        var ast = Parser.ParseInput(text, out _, out _);
        // Not what is inside a script block of the statement: that is run by a statement of its own.
        foreach (CommandAst command in ast.FindAll(a => a is CommandAst, searchNestedScriptBlocks: false))
        {
            if (command.CommandElements[0] is StringConstantExpressionAst name && !IsPwsh(name.Value)) continue;
            foreach (var element in command.CommandElements.Skip(1))
                if (element is CommandParameterAst parameter && parameter.ParameterName.Equals("MxcPolicy", StringComparison.OrdinalIgnoreCase))
                    return true;
        }
        return false;
    }

    private static ScriptBlock Run(ApplicationInfo program, bool shell)
    {
        s_programs[program.Path] = program;
        return s_blocks.GetOrAdd((shell ? "shell:" : "native:") + program.Path, _ => ScriptBlock.Create(
            "begin { try { $__mxcRun = [Microsoft.PowerShell.Mxc.MxcRedirectedProgram]::Create($ExecutionContext, $MyInvocation, '" +
            CodeGeneration.EscapeSingleQuotedStringContent(program.Path) + "', " + (shell ? "$true" : "$false") + ") } " +
            "catch { throw [Microsoft.PowerShell.Mxc.MxcRedirectedProgram]::Refusal($_) }; " +
            "$__mxcRun.Begin($MyInvocation.ExpectingInput, $ExecutionContext) }\n" +
            "process { if ($MyInvocation.ExpectingInput) { $__mxcRun.Process($_) } }\n" +
            "end { $__mxcRun.End() }"));
    }

    internal static ApplicationInfo Program(string path) => s_programs.TryGetValue(path, out var program)
        ? program : throw new MxcRefusalException("MxcProgramNotLookedUp",
            $"'{path}' was not run: this module's command lookup did not record it. " +
            "Run a program contained with Invoke-MxcNative instead of calling MxcRedirectedProgram.");
}
