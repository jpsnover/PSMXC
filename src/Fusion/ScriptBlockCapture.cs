using System.Collections;
using System.Collections.Specialized;
using System.Management.Automation;
using System.Management.Automation.Language;
using System.Text;

namespace Microsoft.PowerShell.Mxc;

/// <summary>Converts script blocks to <see cref="MxcScriptBlock"/>: text plus, by value, only the variables they read.</summary>
internal static class ScriptBlockCapture
{
    /// <summary>
    /// Variables the engine sets. They mean something else in the container, or nothing, and are never captured.
    /// </summary>
    internal static readonly HashSet<string> Automatic = new(StringComparer.OrdinalIgnoreCase)
    {
        "_", "PSItem", "true", "false", "null", "args", "input", "this", "?", "^", "$", "Error", "ExecutionContext", "Host",
        "HOME", "Matches", "MyInvocation", "NestedPromptLevel", "PID", "PROFILE", "PSBoundParameters", "PSCmdlet",
        "PSCommandPath", "PSCulture", "PSDebugContext", "PSEdition", "PSHOME", "PSScriptRoot", "PSSenderInfo", "PSUICulture",
        "PSVersionTable", "PWD", "ShellId", "StackTrace", "switch", "foreach", "LASTEXITCODE", "ConsoleFileName", "Event",
        "EventArgs", "EventSubscriber", "Sender", "OFS", "EnabledExperimentalFeatures", "PSStyle", "PSDefaultParameterValues",
        "PSNativeCommandArgumentPassing", "PSNativeCommandUseErrorActionPreference", "PSSessionOption",
        "PSSessionApplicationName", "PSSessionConfigurationName", "PSMxcFusionPreference", "FormatEnumerationLimit",
        "MaximumHistoryCount", "OutputEncoding", "PSEmailServer", "PSModuleAutoLoadingPreference",
        "ConfirmPreference", "DebugPreference", "ErrorActionPreference", "InformationPreference", "ProgressPreference",
        "VerbosePreference", "WarningPreference", "WhatIfPreference", "LogCommandHealthEvent", "LogCommandLifecycleEvent",
        "LogEngineHealthEvent", "LogEngineLifecycleEvent", "LogProviderHealthEvent", "LogProviderLifecycleEvent",
    };

    /// <summary>Replaces every script block in an argument, including those in lists and dictionaries.</summary>
    /// <param name="parameter">The argument, as an error message names it.</param>
    /// <exception cref="MxcException">A script block is present and the endpoint accepts none.</exception>
    internal static object? Convert(object? value, SessionState caller, PSLanguageMode endpoint, string parameter)
    {
        var inner = value is PSObject p ? p.BaseObject : value;
        switch (inner)
        {
            case SwitchParameter s: return s.IsPresent;
            case ScriptBlock sb: return Capture(sb, caller, endpoint, parameter, new());
            case IDictionary d when Holds(d.Values):
                var copy = new OrderedDictionary(StringComparer.OrdinalIgnoreCase);
                foreach (DictionaryEntry e in d) copy.Add(e.Key, Convert(e.Value, caller, endpoint, parameter));
                return copy;
            case IList list when Holds(list):
                var items = new object?[list.Count];
                for (var i = 0; i < items.Length; i++) items[i] = Convert(list[i], caller, endpoint, parameter);
                return items;
            default: return value;
        }
    }

    /// <summary>True when a script block is anywhere in the value.</summary>
    internal static bool Contains(object? value) => Holds(value, 0);

    private static bool Holds(IEnumerable items) => Holds(items, 0);

    private static bool Holds(object? value, int depth)
    {
        value = value is PSObject p ? p.BaseObject : value;
        if (value is ScriptBlock) return true;
        // A list that contains itself would never end. The serializer stops long before this depth.
        if (depth > 16 || value is null or string or byte[]) return false;
        if (value is IDictionary d) value = d.Values;
        else if (value is not (IList or ICollection)) return false;
        foreach (var item in (IEnumerable)value) if (Holds(item, depth + 1)) return true;
        return false;
    }

    internal static MxcException NotAllowed(string parameter) => new("MxcScriptBlockNotAllowed",
        $"Sending {parameter} to the container failed: it is or contains a script block, and this session's EndpointLanguageMode is NoLanguage, which accepts only commands and values. " +
        "Import the module again with Import-MxcModule -EndpointLanguageMode ConstrainedLanguage, or pass a value that is not script.");

    private static MxcScriptBlock Capture(ScriptBlock block, SessionState caller, PSLanguageMode endpoint, string parameter, HashSet<ScriptBlock> outer, string? via = null)
    {
        if (endpoint == PSLanguageMode.NoLanguage) throw NotAllowed(parameter);
        if (!outer.Add(block)) throw new MxcException("MxcScriptBlockRecursive",
            $"Sending {parameter} to the container failed: its script block reads ${via}, which holds a script block that is already being sent, so it would never end. " +
            $"Take ${via} out of the block, or define the recursive part as a function inside it.");
        var ast = block.Ast is FunctionDefinitionAst f ? f.Body : (ScriptBlockAst)block.Ast;
        var state = block.Module?.SessionState ?? caller;
        var values = new Dictionary<string, object?>(StringComparer.OrdinalIgnoreCase);
        foreach (var name in Reads(ast))
        {
            if (state.PSVariable.Get(name) is not { } variable) continue;
            values[name] = variable.Value is ScriptBlock nested ? Capture(nested, caller, endpoint, parameter, outer, name)
                : Convert(variable.Value, caller, endpoint, parameter);
        }
        outer.Remove(block);
        return new MxcScriptBlock(TextOf(ast), values);
    }

    /// <summary>Names of the caller's variables a block mentions, without its own parameters and automatic variables.</summary>
    internal static HashSet<string> Reads(Ast block)
    {
        var names = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        foreach (var v in block.FindAll(static a => a is VariableExpressionAst, true).Cast<VariableExpressionAst>())
        {
            var path = v.VariablePath;
            var isUsing = v.Parent is UsingExpressionAst;
            if (!path.IsUnqualified && !isUsing) continue;
            var name = path.UserPath;
            if (Automatic.Contains(name) || (!isUsing && IsParameter(v, name, block))) continue;
            names.Add(name);
        }
        return names;
    }

    private static bool IsParameter(Ast at, string name, Ast root)
    {
        for (var a = at; a is not null; a = a.Parent)
        {
            if (a is ScriptBlockAst { ParamBlock: { } block } && block.Parameters.Any(p => p.Name.VariablePath.UserPath.Equals(name, StringComparison.OrdinalIgnoreCase)))
                return true;
            if (a == root) return false;
        }
        return false;
    }

    /// <summary>The block's text without its braces, and with $using:x written as $x.</summary>
    internal static string TextOf(ScriptBlockAst ast)
    {
        var text = WithoutUsing(ast);
        return text.Length > 1 && text[0] == '{' && text[^1] == '}' ? text[1..^1] : text;
    }

    internal static string WithoutUsing(Ast ast)
    {
        var start = ast.Extent.StartOffset;
        var text = new StringBuilder(ast.Extent.Text);
        foreach (var u in ast.FindAll(static a => a is UsingExpressionAst, true).OrderByDescending(static a => a.Extent.StartOffset))
        {
            var at = u.Extent.StartOffset - start;
            var length = u.Extent.Text.IndexOf("using:", StringComparison.OrdinalIgnoreCase);
            if (length > 0) text.Remove(at + length, "using:".Length);
        }
        return text.ToString();
    }
}
