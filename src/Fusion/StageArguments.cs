using System.Collections;
using System.Management.Automation;
using System.Runtime.CompilerServices;

namespace Microsoft.PowerShell.Mxc;

/// <summary>Turns what the host bound on a proxy into the parameters its contained command receives.</summary>
internal static class StageArguments
{
    /// <summary>Common parameters that act on the caller's variables or pipes, so only the host can honour them.</summary>
    internal static readonly HashSet<string> HostOnly = new(StringComparer.OrdinalIgnoreCase)
    {
        "ErrorVariable", "WarningVariable", "InformationVariable", "OutVariable", "OutBuffer", "PipelineVariable",
    };

    private static readonly HashSet<string> s_common =
        new(Cmdlet.CommonParameters.Concat(Cmdlet.OptionalCommonParameters), StringComparer.OrdinalIgnoreCase);

    private static readonly HashSet<string> s_actions = new(StringComparer.OrdinalIgnoreCase)
    {
        "ErrorAction", "WarningAction", "InformationAction", "ProgressAction",
    };

    private static readonly HashSet<string> s_pathNames = new(StringComparer.OrdinalIgnoreCase) { "Path", "LiteralPath", "FilePath" };

    private static readonly ConditionalWeakTable<CommandInfo, Dictionary<string, ParameterMetadata>> s_paths = new();

    /// <param name="simple">The contained command is a function without CmdletBinding; see <see cref="MxcProxyAttribute.IsSimple"/>.</param>
    internal static List<MxcParameter> Build(CommandInfo command, IDictionary bound, SessionState caller, PSLanguageMode endpoint, bool simple)
    {
        var paths = PathParameters(command);
        var result = new List<MxcParameter>(bound.Count);
        foreach (DictionaryEntry entry in bound)
        {
            var name = (string)entry.Key;
            if (HostOnly.Contains(name) || (simple && (s_common.Contains(name) || name is "MxcInputObject" or "MxcArguments"))) continue;
            var value = entry.Value;
            if (paths.ContainsKey(name) || s_pathNames.Contains(name)) value = ResolvePaths(value, caller);
            result.Add(new MxcParameter(name, ScriptBlockCapture.Convert(value, caller, endpoint, $"-{name} of {command.Name}")));
        }
        if (simple && bound["MxcArguments"] is IEnumerable loose)
        {
            foreach (var value in loose) result.Add(new MxcParameter(null, ScriptBlockCapture.Convert(value, caller, endpoint, $"an argument without a name of {command.Name}")));
        }
        return result;
    }

    /// <summary>The stage as the last or only one of a pipeline.</summary>
    /// <remarks>
    /// The host silences or prompts for what the last stage emits, so that $Error, -ErrorVariable and the prompt behave
    /// as they do in process; the container must send the record for that. Only Stop and Ignore change what the command
    /// itself does. Records of an earlier stage are never judged again in the host, so its own setting is sent as it is.
    /// </remarks>
    internal static MxcStage ForLastStage(MxcStage stage) => stage with
    {
        Parameters = stage.Parameters.Select(static p => p.Name is not null && s_actions.Contains(p.Name) ? p with { Value = ContainedAction(p.Name, p.Value) } : p).ToArray(),
    };

    /// <summary>
    /// The stage as an earlier one of a fused run. Its silenced errors must still reach the host, for $Error and $?.
    /// </summary>
    internal static MxcStage ForEarlierStage(MxcStage stage) => stage with
    {
        Parameters = stage.Parameters.Select(static p => "ErrorAction".Equals(p.Name, StringComparison.OrdinalIgnoreCase)
            && ToAction(p.Value) == ActionPreference.SilentlyContinue ? p with { Value = ActionPreference.Continue } : p).ToArray(),
    };

    internal static ActionPreference InformationAction(PSCmdlet proxy) =>
        ToAction(proxy.MyInvocation.BoundParameters.TryGetValue("InformationAction", out var bound)
            ? bound : proxy.SessionState.PSVariable.GetValue("InformationPreference")) ?? ActionPreference.SilentlyContinue;

    internal static ActionPreference ErrorAction(PSCmdlet proxy) =>
        ToAction(proxy.MyInvocation.BoundParameters.TryGetValue("ErrorAction", out var bound)
            ? bound : proxy.SessionState.PSVariable.GetValue("ErrorActionPreference")) ?? ActionPreference.Continue;

    internal static ActionPreference? ToAction(object? value) =>
        value is not null && LanguagePrimitives.TryConvertTo(value, out ActionPreference action) ? action : null;

    private static object? ContainedAction(string name, object? value)
    {
        if (!LanguagePrimitives.TryConvertTo(value, out ActionPreference action)) return value;
        // Progress has no variable to fill, and sending silenced progress would only cost time.
        if (name.Equals("ProgressAction", StringComparison.OrdinalIgnoreCase)) return action;
        return action is ActionPreference.Stop or ActionPreference.Ignore ? action : ActionPreference.Continue;
    }

    internal static Dictionary<string, ParameterMetadata> PathParameters(CommandInfo command) =>
        s_paths.GetValue(command, static c =>
        {
            var found = new Dictionary<string, ParameterMetadata>(StringComparer.OrdinalIgnoreCase);
            foreach (var (name, p) in c.Parameters ?? new())
            {
                var type = p.ParameterType.IsArray ? p.ParameterType.GetElementType()! : p.ParameterType;
                if (s_pathNames.Contains(name) || typeof(FileSystemInfo).IsAssignableFrom(type) || p.Attributes.Any(a => a is MxcPathAttribute))
                    found[name] = p;
            }
            return found;
        });

    /// <summary>Full paths for strings and file objects, alone or in a list. Anything else is returned untouched.</summary>
    internal static object? ResolvePaths(object? value, SessionState caller)
    {
        switch (value is PSObject p ? p.BaseObject : value)
        {
            case string s: return ResolvePath(s, caller);
            case FileSystemInfo f: return f.FullName;
            case IList list and not byte[]:
                var items = new object?[list.Count];
                for (var i = 0; i < items.Length; i++) items[i] = ResolvePaths(list[i], caller);
                return Array.TrueForAll(items, static i => i is string) ? Array.ConvertAll(items, static i => (string)i!) : items;
            default: return value;
        }
    }

    internal static string ResolvePath(string path, SessionState caller)
    {
        if (path.Length == 0) return path;
        try
        {
            var full = caller.Path.GetUnresolvedProviderPathFromPSPath(path, out var provider, out _);
            // Only file-system locations are mirrored in the container.
            return provider.Name == "FileSystem" ? full : path;
        }
        catch (Exception e) when (e is System.Management.Automation.DriveNotFoundException or ProviderNotFoundException or ProviderInvocationException
            or PSNotSupportedException or PSArgumentException or ItemNotFoundException)
        {
            return path;    // e.g. https://host/x: not a path the host knows.
        }
    }

    /// <summary>
    /// The path rule for a pipeline object that was bound to a path parameter, by value or by property name.
    /// The caller's object is never changed.
    /// </summary>
    internal static object? ResolveInput(object? input, PSCmdlet proxy, ICollection<string> boundBefore)
    {
        if (input is null) return null;
        foreach (var (name, parameter) in PathParameters(proxy.MyInvocation.MyCommand))
        {
            if (boundBefore.Contains(name) || !proxy.MyInvocation.BoundParameters.ContainsKey(name)) continue;
            var psobj = PSObject.AsPSObject(input);
            if (psobj.BaseObject is string s) return ResolvePath(s, proxy.SessionState);
            if (psobj.BaseObject is not PSCustomObject) continue;    // file objects already carry full paths
            foreach (var member in parameter.Aliases.Prepend(name))
            {
                if (psobj.Properties[member] is not PSNoteProperty { Value: { } value } note) continue;
                var copy = psobj.Copy();
                copy.Properties[note.Name].Value = ResolvePaths(value, proxy.SessionState);
                input = copy;
                break;
            }
        }
        return input;
    }

}
