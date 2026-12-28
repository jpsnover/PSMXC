using System.Collections;
using System.Collections.Concurrent;
using System.ComponentModel;
using System.Management.Automation;
using System.Management.Automation.Language;
using System.Reflection;
using System.Runtime.ExceptionServices;

namespace Microsoft.PowerShell.Mxc;

/// <summary>
/// The contained run that stands in for a program PowerShell was about to start. Public only for the script block that
/// MxcCommandLookup puts in the program's place.
/// </summary>
[EditorBrowsable(EditorBrowsableState.Never)]
public static class MxcRedirectedProgram
{
    private static readonly ConcurrentDictionary<string, ErrorRecord> s_refused = new(StringComparer.Ordinal);

    /// <summary>A script block that refuses to run the program at this path, saying why.</summary>
    internal static ScriptBlock Refuse(string path, MxcRefusalException why)
    {
        s_refused[path] = why.ErrorRecord;
        return ScriptBlock.Create("throw [Microsoft.PowerShell.Mxc.MxcRedirectedProgram]::Refused('" +
            CodeGeneration.EscapeSingleQuotedStringContent(path) + "')");
    }

    /// <summary>For the script block of Refuse.</summary>
    public static ErrorRecord? Refused(string path) => s_refused.TryGetValue(path, out var record) ? record : null;

    /// <summary>
    /// What the script block throws for what it caught: a refusal of this module's as its own record, with its ErrorId,
    /// and anything else as it came.
    /// </summary>
    public static ErrorRecord Refusal(ErrorRecord caught)
    {
        for (var e = caught.Exception; e is not null; e = e.InnerException)
            if (e is MxcRefusalException refusal) return refusal.ErrorRecord;
        return caught;
    }

    public static SteppablePipeline Create(EngineIntrinsics engine, InvocationInfo invocation, string path, bool shell)
    {
        var program = MxcCommandLookup.Program(path);
        var arguments = NativeArguments.Of(engine, invocation);
        CmdletInfo command;
        Hashtable parameters;
        if (shell && arguments.Take("MxcPolicy", out var policy))
        {
            (command, parameters) = Shell(engine, invocation, program, arguments, policy);
        }
        else
        {
            policy = MxcCommandLookup.NativePolicy();
            // A statement can hold one pwsh with -MxcPolicy and one without: the second is not ours to change.
            if (policy is null)
                throw new MxcRefusalException("MxcPwshStatementMixed",
                    $"'{program.Name}' was not run: its statement also starts a pwsh with -MxcPolicy. Put the two in separate statements.");
            (command, parameters) = Native(program, arguments, policy);
        }
        var run = ScriptBlock.Create("param($__mxcCommand, $__mxcParameters) & $__mxcCommand @__mxcParameters");
        return run.GetSteppablePipeline(invocation.CommandOrigin, new object[] { command, parameters });
    }

    private static (CmdletInfo, Hashtable) Native(ApplicationInfo program, NativeArguments arguments, object policy)
    {
        var (list, raw) = arguments.Bind(program);
        var parameters = new Hashtable { ["MxcPolicy"] = policy, ["MxcFilePath"] = program.Path, ["MxcArgumentList"] = list };
        if (raw is not null) parameters["MxcRawArguments"] = raw;
        return (new CmdletInfo("Invoke-MxcNative", typeof(InvokeMxcNativeCommand)), parameters);
    }

    private static (CmdletInfo, Hashtable) Shell(EngineIntrinsics engine, InvocationInfo invocation, ApplicationInfo program,
        NativeArguments arguments, object? policy)
    {
        if (policy is null)
            throw new MxcRefusalException("MxcPolicyRequired",
                $"'{program.Name}' was not run: its -MxcPolicy has no value. Write pwsh -MxcPolicy with a policy or its name.");
        var common = new Hashtable { ["MxcPolicy"] = policy };
        if (arguments.TakeSwitch("AllowUnenforced")) common["AllowUnenforced"] = true;
        // The host's own checks use it, as they must before the container starts.
        foreach (var name in new[] { "WorkingDirectory", "wd" })
            if (arguments.Take(name, out var directory)) common["WorkingDirectory"] = directory;

        if (arguments.TakeScriptBlock(out var script, out var rest))
        {
            common["ScriptBlock"] = script;
            if (rest.Length > 0) common["ArgumentList"] = rest;
            return (new CmdletInfo("Invoke-MxcCommand", typeof(InvokeMxcCommandCommand)), common);
        }

        var (list, _) = arguments.Bind(program);
        common["FilePath"] = "pwsh";
        if (!invocation.ExpectingInput && IsInteractive(list))
        {
            // The contained shell takes this console.
            common["ArgumentList"] = list;
            common["Wait"] = true;
            common["AsNativeProgram"] = true;
            return (new CmdletInfo("Start-MxcProcess", typeof(StartMxcProcessCommand)), common);
        }
        common.Remove("FilePath");
        common["MxcFilePath"] = "pwsh";
        common["MxcArgumentList"] = list;
        return (new CmdletInfo("Invoke-MxcNative", typeof(InvokeMxcNativeCommand)), common);
    }

    /// <summary>Whether pwsh given these arguments reads commands from its user, as pwsh itself decides it.</summary>
    internal static bool IsInteractive(string[] arguments)
    {
        for (var i = 0; i < arguments.Length; i++)
        {
            var argument = arguments[i];
            if (argument.Length == 0 || argument[0] is not ('-' or '/' or '\u2013' or '\u2014' or '\u2015')) return false; // A script file.
            var name = argument.TrimStart('-', '/', '\u2013', '\u2014', '\u2015').ToLowerInvariant();
            bool Is(string full, int shortest) => name.Length >= shortest && full.StartsWith(name, StringComparison.Ordinal);
            if (Is("noexit", 3)) return true;
            if (Is("command", 1) || Is("commandwithargs", 8) || name == "cwa" || Is("file", 1) || Is("encodedcommand", 1) || name == "ec" ||
                Is("version", 1) || Is("help", 1) || name == "?")
                return arguments.Take(i).Any(a => a.TrimStart('-').Length >= 3 && "noexit".StartsWith(a.TrimStart('-'), StringComparison.OrdinalIgnoreCase));
            if (Is("executionpolicy", 2) || name == "ep" || Is("inputformat", 3) || Is("outputformat", 1) || name == "of" ||
                Is("windowstyle", 1) || Is("configurationname", 6) || Is("configurationfile", 17) || Is("custompipename", 3) ||
                Is("settingsfile", 8) || Is("psconsolefile", 3))
                i++;
        }
        return true;
    }
}

/// <summary>
/// The arguments of a program that was replaced by a script block. $args has lost "--" and splits -name:value, so they
/// are read from the engine and turned into the program's arguments by the engine's own binder for programs. Where this
/// PowerShell does not allow that, the program is refused.
/// </summary>
internal sealed class NativeArguments
{
    private const BindingFlags Any = BindingFlags.Instance | BindingFlags.Static | BindingFlags.Public | BindingFlags.NonPublic;

    private readonly object _context;
    private readonly IList _arguments;

    private NativeArguments(object context, IList arguments)
    {
        _context = context;
        _arguments = arguments;
    }

    private static Exception Unsupported(string what) => new MxcRefusalException("MxcNativeArgumentsUnreadable",
        $"The program was not run: PowerShell {MxcRefusalException.PowerShellVersion} does not let its arguments be read ({what}). " +
        "Run it with Invoke-MxcNative -MxcPolicy, -MxcFilePath and -MxcArgumentList, which take them directly.");

    private static object Member(object target, string name) =>
        target.GetType().GetProperty(name, Any)?.GetValue(target) ?? throw Unsupported(name);

    public static NativeArguments Of(EngineIntrinsics engine, InvocationInfo invocation)
    {
        var context = typeof(EngineIntrinsics).GetField("_context", Any)?.GetValue(engine) ?? throw Unsupported("_context");
        var processor = Member(context, "CurrentCommandProcessor");
        FieldInfo? field = null;
        for (var type = processor.GetType(); field is null && type is not null; type = type.BaseType)
            field = type.GetField("arguments", Any | BindingFlags.DeclaredOnly);
        if (field?.GetValue(processor) is not IEnumerable original) throw Unsupported("arguments");

        var list = (IList)Activator.CreateInstance(field.FieldType)!;
        foreach (var argument in original) list.Add(argument);
        var result = new NativeArguments(context, list);
        result.RestoreEndOfParameters(invocation);
        return result;
    }

    // The script block's binder has taken the first "--" for itself. It is put back where the command has it.
    private void RestoreEndOfParameters(InvocationInfo invocation)
    {
        var command = _arguments.Cast<object>().Select(a => Ast(a)?.Parent).OfType<CommandAst>().FirstOrDefault();
        var offset = 0;
        if (command is null)
        {
            var statement = invocation.Statement;
            if (string.IsNullOrEmpty(statement)) return;
            command = Parser.ParseInput(statement, out _, out _).Find(a => a is CommandAst, false) as CommandAst;
            if (command is null) return;
        }
        var marker = command.CommandElements.Skip(1).FirstOrDefault(e => e.Extent.Text == "--");
        if (marker is null) return;
        offset = marker.Extent.StartOffset;

        var index = 0;
        for (var i = 0; i < _arguments.Count; i++)
            if (Ast(_arguments[i]!) is { } ast && ast.Extent.StartOffset < offset) index = i + 1;
        var create = _arguments.GetType().GetGenericArguments()[0].GetMethods(Any)
            .FirstOrDefault(m => m.Name == "CreateArgument" && m.GetParameters().Length == 3) ?? throw Unsupported("CreateArgument");
        _arguments.Insert(index, create.Invoke(null, new object?[] { "--", null, false }));
    }

    private static bool Has(object argument, string property) => (bool)Member(argument, property);

    private static Ast? Ast(object argument)
    {
        foreach (var property in new[] { "ArgumentAst", "ParameterAst" })
            if (argument.GetType().GetProperty(property, Any)?.GetValue(argument) is Ast ast) return ast;
        return null;
    }

    private static object? Value(object argument) =>
        argument.GetType().GetProperty("ArgumentValue", Any)?.GetValue(argument) is { } value
            ? value is PSObject { BaseObject: not PSCustomObject } wrapped ? wrapped.BaseObject : value
            : null;

    private int Find(string name)
    {
        for (var i = 0; i < _arguments.Count; i++)
            if (Has(_arguments[i]!, "ParameterNameSpecified") &&
                ((string)Member(_arguments[i]!, "ParameterName")).Equals(name, StringComparison.OrdinalIgnoreCase))
                return i;
        return -1;
    }

    /// <summary>Removes -name and its value, which keeps its type.</summary>
    public bool Take(string name, out object? value)
    {
        value = null;
        var at = Find(name);
        if (at < 0) return false;
        if (Has(_arguments[at]!, "ArgumentSpecified")) value = Value(_arguments[at]!);
        else if (at + 1 < _arguments.Count && !Has(_arguments[at + 1]!, "ParameterNameSpecified"))
        {
            value = Value(_arguments[at + 1]!);
            _arguments.RemoveAt(at + 1);
        }
        _arguments.RemoveAt(at);
        return true;
    }

    public bool TakeSwitch(string name)
    {
        var at = Find(name);
        if (at < 0) return false;
        _arguments.RemoveAt(at);
        return true;
    }

    /// <summary>pwsh -Command { ... } -args ...: a script block stays an object and is not turned into text.</summary>
    public bool TakeScriptBlock(out ScriptBlock? script, out object?[] rest)
    {
        script = null;
        rest = Array.Empty<object?>();
        for (var i = 0; i < _arguments.Count; i++)
        {
            var argument = _arguments[i]!;
            if (!Has(argument, "ArgumentSpecified") || Value(argument) is not ScriptBlock block) continue;
            script = block;
            var after = new List<object?>();
            for (var j = i + 1; j < _arguments.Count; j++)
            {
                if (Has(_arguments[j]!, "ParameterNameSpecified") &&
                    ((string)Member(_arguments[j]!, "ParameterName")).Equals("args", StringComparison.OrdinalIgnoreCase))
                    continue;
                if (Value(_arguments[j]!) is { } value) after.Add(value);
            }
            rest = after.SelectMany(v => v is object?[] array ? array : new[] { v }).ToArray();
            return true;
        }
        return false;
    }

    /// <summary>
    /// The arguments the program would have been given: a list, and on Windows, where PowerShell passes this program one
    /// string it has built, also that string.
    /// </summary>
    public (string[] List, string? Raw) Bind(ApplicationInfo program)
    {
        var sma = typeof(PSObject).Assembly;
        var processorType = sma.GetType("System.Management.Automation.NativeCommandProcessor") ?? throw Unsupported("NativeCommandProcessor");
        object processor;
        object binder;
        try
        {
            processor = Activator.CreateInstance(processorType, Any, null, new[] { program, _context }, null)!;
            binder = Member(processor, "NativeParameterBinderController");
            var bind = binder.GetType().GetMethods(Any).FirstOrDefault(m => m.Name == "BindParameters" && m.GetParameters().Length == 1)
                ?? throw Unsupported("BindParameters");
            bind.Invoke(binder, new object[] { _arguments });
        }
        catch (TargetInvocationException e) when (e.InnerException is not null)
        {
            ExceptionDispatchInfo.Throw(e.InnerException); // As it was thrown, with its stack.
            throw;
        }

        var style = Member(binder, "ArgumentPassingStyle").ToString();
        var list = ((IEnumerable)Member(binder, "ArgumentList")).Cast<object?>().Select(a => a?.ToString() ?? "").ToArray();
        var raw = (string?)Member(binder, "Arguments");
        // Legacy passing gives the program one string it has built: Windows as it is, elsewhere split when it starts.
        if (style != "Legacy") return (list, null);
        return (ContainedCommandLine.Split(raw ?? ""), OperatingSystem.IsWindows() ? raw : null);
    }
}
