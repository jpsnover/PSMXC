using System.Management.Automation;

namespace Microsoft.PowerShell.Mxc;

/// <summary>Resolves command names as the caller's scope does, so a local function that hides a cmdlet is seen.</summary>
internal sealed class CommandResolver
{
    // This runs in the caller's own scope, so that private functions are seen too. It must not declare anything there: a
    // parameter would overwrite the caller's variable of that name, or fail when the caller is a function that has one.
    private static readonly ScriptBlock s_resolve = ScriptBlock.Create(
        "$ExecutionContext.InvokeCommand.GetCommand($args[0], [System.Management.Automation.CommandTypes]::All)");

    private readonly PSCmdlet _cmdlet;
    private readonly Dictionary<string, CommandInfo?> _cache = new(StringComparer.OrdinalIgnoreCase);

    internal CommandResolver(PSCmdlet cmdlet) => _cmdlet = cmdlet;

    internal SessionState Caller => _cmdlet.SessionState;

    internal CommandInfo? Resolve(string name)
    {
        if (_cache.TryGetValue(name, out var known)) return known;
        var found = _cmdlet.InvokeCommand.InvokeScript(Caller, s_resolve, name);
        return _cache[name] = found.Count == 1 ? found[0]?.BaseObject as CommandInfo : null;
    }

    /// <summary>True when $PSDefaultParameterValues adds a parameter to this command, which its text does not show.</summary>
    internal bool HasDefaults(string command)
    {
        if (Caller.PSVariable.GetValue("PSDefaultParameterValues") is not System.Collections.IDictionary defaults) return false;
        foreach (var key in defaults.Keys)
        {
            if (key is not string s || s.IndexOf(':') is var colon && colon < 0) continue;
            if (WildcardPattern.Get(s[..colon].Trim(), WildcardOptions.IgnoreCase).IsMatch(command)) return true;
        }
        return false;
    }
}
