using System.Collections.ObjectModel;
using System.Globalization;
using System.Management.Automation;
using System.Management.Automation.Host;
using System.Security;
using System.Text.Json.Nodes;
using Microsoft.PowerShell.Mxc.Wire;

namespace Microsoft.PowerShell.Mxc.Runtime;

/// <summary>
/// What a contained module may ask of the user's host. Each call is named here and its arguments are read as plain
/// text and numbers; there is no way to reach any other member.
/// </summary>
internal static class HostCalls
{
    /// <summary>The source and tag of the records in which the host says what it applied. No contained record may carry them.</summary>
    internal const string OwnSource = "Microsoft.PowerShell.Mxc", BackflowTag = "MxcStateBackflow";

    // As PowerShell's -eq and -contains compare, which skip characters that are not shown: what they take for ours is refused.
    private static bool Same(string a, string b) => string.Compare(a, b, CultureInfo.InvariantCulture, CompareOptions.IgnoreCase) == 0;

    /// <summary>Whether a text is that source or that tag, as it is or once it has been cleaned for the terminal.</summary>
    internal static bool IsHosts(string text) => MxcTerminalText.Output(text) is var clean
        && (Same(text, OwnSource) || Same(text, BackflowTag) || Same(clean, OwnSource) || Same(clean, BackflowTag));

    /// <summary>A record with what a contained one may keep of its source and tags.</summary>
    internal static InformationRecord Contained(object? data, string? source, IEnumerable<string?> tags)
    {
        source = MxcTerminalText.Output(source);
        var record = new InformationRecord(data, Same(source, OwnSource) ? "" : source);
        // FORWARDED would make the host believe that it has shown the record already.
        foreach (var tag in tags) if (tag is not (null or "FORWARDED") && !Same(tag, BackflowTag)) record.Tags.Add(tag);
        return record;
    }

    internal static InformationRecord Information(Message m)
    {
        object? data = m.Header["host"] is JsonObject h
            ? new HostInformationMessage { Message = MxcTerminalText.Output((string?)h["m"]), NoNewLine = (bool?)h["nn"], ForegroundColor = Color(h["fg"]), BackgroundColor = Color(h["bg"]) }
            : MxcTerminalText.Data(m.Payload.FirstOrDefault());
        return Contained(data, m.Text("source"), m.Items("tags").Select(static t => (string?)t));
    }

    internal static ProgressRecord Progress(Message m)
    {
        string Words(string name) => MxcTerminalText.Output(m.Text(name)) is { Length: > 0 } s ? s : " ";
        var id = Math.Max(m.Number("id", 0), 0);
        var record = new ProgressRecord(id, Words("activity"), Words("status"))
        {
            CurrentOperation = MxcTerminalText.Output(m.Text("operation")), SecondsRemaining = m.Number("seconds"), PercentComplete = Math.Clamp(m.Number("percent"), -1, 100),
            RecordType = m.Flag("completed") ? ProgressRecordType.Completed : ProgressRecordType.Processing,
        };
        var parent = m.Number("parent");
        if (parent >= 0 && parent != id) record.ParentActivityId = parent;
        return record;
    }

    private static ConsoleColor? Color(JsonNode? n) => n is not null && Enum.TryParse<ConsoleColor>((string?)n, out var c) && Enum.IsDefined(c) ? c : null;

    /// <summary>
    /// The call as an action for the caller's pipeline thread. It uses the host, and so the label, of the invocation
    /// that raised it, whoever runs it.
    /// </summary>
    internal static Action Bind(MxcSession session, MxcInvocation invocation, Message m) => () =>
    {
        var number = m.Number("n");
        var ui = invocation.Host?.UI;
        if (number < 0)
        {
            if (ui is not null) Show(ui, m);
            return;
        }
        var reply = new JsonObject { ["k"] = "reply", ["n"] = number };
        var payload = Array.Empty<object?>();
        try
        {
            if (ui is null) throw new PSNotSupportedException($"The contained command asked the user for something ({m.Text("m")}), and this PowerShell has no user interface to ask with. Pass the value as a parameter.");
            payload = Ask(ui, m, reply);
        }
        catch (Exception e)
        {
            reply["error"] = e.Message;
            session.Send(reply);
            // Ctrl-C at a prompt stops the caller too. Any other failure is the module's to handle.
            if (e is PipelineStoppedException) throw;
            return;
        }
        session.Send(reply, payload);
    };

    private static void Show(PSHostUserInterface ui, Message m)
    {
        var a = m.Items("a").ToArray();
        var text = Text(a, 0) ?? "";
        var (fg, bg) = (Color(a.ElementAtOrDefault(1)), Color(a.ElementAtOrDefault(2)));
        switch (m.Text("m"))
        {
            case "Write" when fg is { } f && bg is { } b: ui.Write(f, b, text); break;
            case "Write": ui.Write(text); break;
            case "WriteLine" when fg is { } f && bg is { } b: ui.WriteLine(f, b, text); break;
            case "WriteLine": ui.WriteLine(text); break;
            case "WriteErrorLine": ui.WriteErrorLine(text); break;
        }
    }

    private static object?[] Ask(PSHostUserInterface ui, Message m, JsonObject reply)
    {
        var a = m.Items("a").ToArray();
        switch (m.Text("m"))
        {
            case "ReadLine": return new object?[] { ui.ReadLine() };
            case "ReadLineAsSecureString": return new object?[] { ui.ReadLineAsSecureString() };
            case "Prompt":
                var fields = new Collection<FieldDescription>();
                foreach (var f in (a[2] as JsonArray ?? new()).OfType<JsonObject>())
                {
                    var field = new FieldDescription((string?)f["name"] ?? "Value") { Label = (string?)f["label"] ?? "", HelpMessage = (string?)f["help"] ?? "", IsMandatory = (bool?)f["mandatory"] ?? false };
                    field.SetParameterType(LabelledHost.FieldType((string?)f["type"]));
                    fields.Add(field);
                }
                var answers = ui.Prompt(Text(a, 0) ?? "", Text(a, 1) ?? "", fields);
                return fields.Select(f => answers is not null && answers.TryGetValue(f.Name, out var v) ? (object?)v : null).ToArray();
            case "PromptForChoice":
                reply["r"] = ui.PromptForChoice(Text(a, 0) ?? "", Text(a, 1) ?? "", Choices(a[2]), Number(a, 3, -1));
                return Array.Empty<object?>();
            case "PromptForChoices":
                var defaults = (a[3] as JsonArray)?.Select(static n => (int)n!).ToArray();
                var chosen = ((IHostUISupportsMultipleChoiceSelection)ui).PromptForChoice(Text(a, 0), Text(a, 1), Choices(a[2]), defaults);
                reply["r"] = new JsonArray(chosen.Select(static i => (JsonNode?)i).ToArray());
                return Array.Empty<object?>();
            case "PromptForCredential":
                return new object?[]
                {
                    ui.PromptForCredential(Text(a, 0) ?? "", Text(a, 1) ?? "", Text(a, 2) ?? "", Text(a, 3) ?? "", (PSCredentialTypes)Number(a, 4, 1), (PSCredentialUIOptions)Number(a, 5, 1)),
                };
            case "ReadKey":
                var key = ui.RawUI.ReadKey((ReadKeyOptions)Number(a, 0, (int)(ReadKeyOptions.IncludeKeyDown)));
                (reply["key"], reply["char"], reply["state"], reply["down"]) = (key.VirtualKeyCode, (int)key.Character, (int)key.ControlKeyState, key.KeyDown);
                return Array.Empty<object?>();
            default: throw new PSNotSupportedException($"The host does not offer '{m.Text("m")}' to a contained module. It answers Read-Host, Get-Credential, choices and single keys.");
        }
    }

    private static Collection<ChoiceDescription> Choices(JsonNode? n) => new((n as JsonArray ?? new()).OfType<JsonObject>()
        .Select(static c => new ChoiceDescription((string?)c["label"] ?? "", (string?)c["help"] ?? "")).ToList());

    private static string? Text(JsonNode?[] a, int i) => i < a.Length && a[i] is JsonValue v && v.TryGetValue(out string? s) ? s : null;
    private static int Number(JsonNode?[] a, int i, int missing) => i < a.Length && a[i] is JsonValue v && v.TryGetValue(out int n) ? n : missing;
}
