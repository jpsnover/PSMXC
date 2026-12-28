using System.Management.Automation;
using System.Text.Json.Nodes;

namespace Microsoft.PowerShell.Mxc.Container;

// Script columns of the modules' format files, evaluated here because the host never runs them.
internal sealed partial class Server
{
    private sealed record ComputedMember(string Name, ScriptBlock? Script);

    private const string DeserializedPrefix = "Deserialized.";
    private readonly Dictionary<string, List<ComputedMember>> _computed = new(StringComparer.OrdinalIgnoreCase);
    private ScriptBlock? _quietly;

    /// <summary>
    /// Compiles what the host declared, in the LanguageMode of the module. The scripts see what a format script sees:
    /// global and exported commands, not the module's private ones.
    /// </summary>
    private void CompileComputedMembers()
    {
        _computed.Clear();
        if (!_modules.Exists(static d => d.Members.Count > 0)) return;
        var scope = new PSModuleInfo(linkToGlobal: true);
        // A failing script gives a blank column, not an error of the command.
        _quietly = Compile("& $args[0] 2>$null");
        foreach (var item in _modules.SelectMany(static d => d.Members).OfType<JsonObject>())
        {
            var type = (string)item["t"]!;
            if (!_computed.TryGetValue(type, out var members)) _computed[type] = members = new();
            members.Add(new((string)item["n"]!, Compile((string)item["s"]!)));
        }

        ScriptBlock? Compile(string text)
        {
            try { return scope.NewBoundScriptBlock(ScriptBlock.Create(text)); }
            catch (RuntimeException e) when (e is not PipelineStoppedException) { return null; }    // the column stays blank, as for one that fails
        }
    }

    /// <summary>The values to add to an object; null when no module declared any for its types.</summary>
    private List<(string Name, object? Value)>? Compute(PSObject value, Stack<Action> undo)
    {
        if (_computed.Count == 0) return null;
        List<(string Name, object? Value)>? results = null;
        // Copied, because a script could change the list.
        foreach (var type in value.TypeNames.ToArray())
        {
            // An object that has been to the host and back keeps the values it left with, which its copy may not be able to give.
            var returned = type.StartsWith(DeserializedPrefix, StringComparison.OrdinalIgnoreCase);
            if (!_computed.TryGetValue(returned ? type[DeserializedPrefix.Length..] : type, out var members)) continue;
            foreach (var member in members)
            {
                if ((returned && value.Properties[member.Name] is not null) || results?.Exists(r => r.Name == member.Name) == true) continue;
                (results ??= new()).Add((member.Name, Evaluate(member.Script, value, undo)));
            }
        }
        return results;
    }

    private object? Evaluate(ScriptBlock? script, PSObject value, Stack<Action> undo)
    {
        if (script is null || _quietly is null) return null;
        try
        {
            var output = _quietly.InvokeWithContext(null, new List<PSVariable> { new("_", value) }, script);
            return output.Count switch
            {
                0 => null,
                1 => Part(output[0]),
                _ => output.Select(Part).ToArray(),
            };
        }
        catch (Exception e) when (e is not PipelineStoppedException) { return null; }       // a blank column, not an error of the command

        object? Part(PSObject? part) => part is null ? null : Snapshot.Of(part, undo);
    }
}
