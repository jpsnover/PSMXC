using System.Collections;
using System.Management.Automation;
using System.Management.Automation.Language;

namespace Microsoft.PowerShell.Mxc;

/// <summary>
/// Decides whether a contained command must finish with each input before the next one comes. It must when a variable
/// follows the objects through the pipeline: -PipelineVariable holds the object its command wrote last, and script blocks
/// set variables of their own. Results that came later would be read together with another object's value.
/// </summary>
internal static class InputOrder
{
    private const string Parameter = "PipelineVariable";
    private const string Alias = "pv";

    /// <summary>True when an earlier command has -PipelineVariable, when <see cref="SharedVariables"/> finds one, or when that cannot be told.</summary>
    /// <param name="call">The command in the text that called it; null when it was not found.</param>
    internal static bool Matters(PSCmdlet command, Lazy<CommandAst?> call)
    {
        if (!command.MyInvocation.ExpectingInput) return false;
        if (call.Value is not { Parent: PipelineAst pipeline } me) return true;
        var variables = command.SessionState.PSVariable;
        var defaults = variables.GetValue("PSDefaultParameterValues") is var value && value is PSObject o ? o.BaseObject as IDictionary : value as IDictionary;
        try
        {
            return HasDefault(defaults)
                || pipeline.PipelineElements.TakeWhile(e => e != me).OfType<CommandAst>().Any(c => c.CommandElements.Any(e => Names(e, variables)))
                || SharedVariables.Connect(me, pipeline, variables, defaults);
        }
        catch (InvalidOperationException) { return true; }    // another thread changed a dictionary while it was read
    }

    private static bool Names(CommandElementAst element, PSVariableIntrinsics variables) => element switch
    {
        CommandParameterAst p => MayMean(p.ParameterName),
        VariableExpressionAst { Splatted: true } v => variables.Get(v.VariablePath.UserPath) is not { } variable || Contains(variable.Value),
        _ => false,
    };

    private static bool Contains(object? splatted) => (splatted is PSObject o ? o.BaseObject : splatted) switch
    {
        null => false,
        IDictionary named => named.Keys.OfType<object>().Any(static k => MayMean(k.ToString())),
        // $args keeps the names it was given as "-Name" elements.
        IEnumerable list and not string => list.OfType<object>().Any(static v => v.ToString() is ['-', .. var name] && MayMean(name.TrimEnd(':'))),
        _ => true,
    };

    private static bool HasDefault(IDictionary? defaults) => defaults is not null
        && defaults.Keys.OfType<object>().Any(static k => k.ToString() is { } key && MayMean(key[(key.LastIndexOf(':') + 1)..].Trim()));

    /// <summary>Any prefix counts. A wrong guess costs time and nothing else.</summary>
    private static bool MayMean(string? name) => !string.IsNullOrEmpty(name)
        && (Parameter.StartsWith(name, StringComparison.OrdinalIgnoreCase) || Alias.Equals(name, StringComparison.OrdinalIgnoreCase));
}
