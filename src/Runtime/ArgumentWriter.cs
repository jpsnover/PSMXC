using System.Collections;
using System.Management.Automation;
using System.Security.Cryptography;
using System.Text.Json.Nodes;

namespace Microsoft.PowerShell.Mxc.Runtime;

/// <summary>
/// Turns parameters into payload values. Script blocks travel apart from the values: what stays behind is a
/// placeholder whose type name is random per message, so an object that came from a container cannot pass for one.
/// </summary>
internal sealed class ArgumentWriter
{
    private readonly PSLanguageMode _endpoint;
    private readonly MxcPolicy _policy;
    private readonly string _tag = "MxcBlock." + System.Convert.ToHexString(RandomNumberGenerator.GetBytes(16));
    private readonly JsonArray _blocks = new();

    internal ArgumentWriter(PSLanguageMode endpoint, MxcPolicy policy) { _endpoint = endpoint; _policy = policy; }

    internal List<object?> Payload { get; } = new();

    internal JsonArray Add(IReadOnlyList<MxcParameter> parameters)
    {
        var list = new JsonArray();
        foreach (var p in parameters) list.Add(new JsonObject { ["n"] = p.Name, ["v"] = Put(Convert(p.Value, p.Name)) });
        return list;
    }

    internal void Complete(JsonObject header)
    {
        if (_blocks.Count == 0) return;
        header["tag"] = _tag;
        header["blocks"] = _blocks;
    }

    /// <summary>The place of a variable's value, or null for one that is not there. A script block goes as text.</summary>
    internal JsonNode? Variable(PSVariable? variable) => variable is null ? null : Put(Plain(variable.Value));
    private static object? Plain(object? value) => (value is PSObject p ? p.BaseObject : value) is ScriptBlock or MxcScriptBlock ? value!.ToString() : value;

    private int Put(object? value) { Payload.Add(value); return Payload.Count - 1; }

    private object? Convert(object? value, string? parameter)
    {
        switch (value is PSObject p ? p.BaseObject : value)
        {
            case ScriptBlock:
                throw new MxcException("MxcRawScriptBlock",
                    $"The script block for parameter '{parameter}' was not sent to the container: as it is, it would lose its variables. " +
                    "Call the command that Import-MxcModule made, or pass an MxcScriptBlock with the text and the variables.", null, _policy);
            case MxcScriptBlock block:
                if (_endpoint == PSLanguageMode.NoLanguage)
                    throw new MxcException("MxcScriptNotAllowed",
                        $"The command was not run: parameter '{parameter}' is a script block, and this session accepts commands only (powershell.endpointLanguageMode is {_endpoint}). " +
                        "Use -EndpointLanguageMode ConstrainedLanguage to allow script.",
                        "powershell.endpointLanguageMode", _policy);
                var variables = new JsonArray();
                foreach (var (name, v) in block.Variables) variables.Add(new JsonObject { ["n"] = name, ["v"] = Put(Plain(v)) });
                _blocks.Add(new JsonObject { ["t"] = block.Text, ["v"] = variables });
                var placeholder = new PSObject();
                placeholder.TypeNames.Insert(0, _tag);
                placeholder.Properties.Add(new PSNoteProperty("Block", _blocks.Count - 1));
                return placeholder;
            // Copied only when something in it changes: the caller's own collection must stay as it is.
            case object?[] array when HoldsScript(array): return array.Select(item => Convert(item, parameter)).ToArray();
            case IList list when list is not Array && HoldsScript(list): return list.Cast<object?>().Select(item => Convert(item, parameter)).ToArray();
            case IDictionary table when HoldsScript(table.Values):
                var copy = new Hashtable(StringComparer.OrdinalIgnoreCase);
                foreach (DictionaryEntry e in table) copy[e.Key] = Convert(e.Value, parameter);
                return copy;
            default: return value;
        }
    }

    private static bool HoldsScript(IEnumerable items, int depth = 0)
    {
        foreach (var item in items)
        {
            switch (item is PSObject p ? p.BaseObject : item)
            {
                case ScriptBlock or MxcScriptBlock: return true;
                case string or byte[]: break;
                case IDictionary table when depth < 8 && HoldsScript(table.Values, depth + 1): return true;
                case IList list when depth < 8 && HoldsScript(list, depth + 1): return true;
            }
        }
        return false;
    }
}
