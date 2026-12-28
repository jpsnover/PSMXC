using System.Collections.ObjectModel;
using System.Globalization;
using System.Management.Automation;
using System.Management.Automation.Host;
using System.Security;
using System.Text.Json.Nodes;

namespace Microsoft.PowerShell.Mxc.Container;

/// <summary>The host contained modules see. What it shows or asks goes to the user's host.</summary>
internal sealed class ContainerHost : PSHost
{
    private readonly ContainerUI _ui;
    internal void Resize(int width, int height) => _ui.Resize(new Size(Math.Clamp(width, 1, 9999), Math.Clamp(height, 1, 9999)));
    internal ContainerHost(Server server) => _ui = new ContainerUI(server);

    public override string Name => "MxcHost";
    public override Version Version => typeof(PSObject).Assembly.GetName().Version!;
    public override Guid InstanceId { get; } = Guid.NewGuid();
    public override CultureInfo CurrentCulture => CultureInfo.CurrentCulture;
    public override CultureInfo CurrentUICulture => CultureInfo.CurrentUICulture;
    public override PSHostUserInterface UI => _ui;
    public override void SetShouldExit(int exitCode) { }
    public override void EnterNestedPrompt() => throw new PSNotSupportedException("A contained module cannot open a nested prompt (EnterNestedPrompt). Ask with Read-Host or $Host.UI.PromptForChoice instead.");
    public override void ExitNestedPrompt() => throw new PSNotSupportedException("A contained module cannot close a nested prompt (ExitNestedPrompt), because it cannot have opened one. Use return or exit to end the command.");
    public override void NotifyBeginApplication() { }
    public override void NotifyEndApplication() { }
}

internal sealed class ContainerUI : PSHostUserInterface, IHostUISupportsMultipleChoiceSelection
{
    private readonly Server _server;
    internal ContainerUI(Server server) { _server = server; RawUI = new ContainerRawUI(server); }

    public override PSHostRawUserInterface RawUI { get; }
    internal void Resize(Size size) => RawUI.BufferSize = RawUI.WindowSize = size;

    public override void Write(string value) { if (!_server.IsEcho()) _server.Tell("Write", value); }
    public override void Write(ConsoleColor foregroundColor, ConsoleColor backgroundColor, string value)
    {
        if (!_server.IsEcho()) _server.Tell("Write", value, foregroundColor.ToString(), backgroundColor.ToString());
    }
    public override void WriteLine() => WriteLine("");
    public override void WriteLine(string value) { if (!_server.IsEcho()) _server.Tell("WriteLine", value); }
    public override void WriteLine(ConsoleColor foregroundColor, ConsoleColor backgroundColor, string value)
    {
        if (!_server.IsEcho()) _server.Tell("WriteLine", value, foregroundColor.ToString(), backgroundColor.ToString());
    }
    public override void WriteErrorLine(string value) => _server.Tell("WriteErrorLine", value);

    // The records themselves are already on their way.
    public override void WriteDebugLine(string message) { }
    public override void WriteVerboseLine(string message) { }
    public override void WriteWarningLine(string message) { }
    public override void WriteProgress(long sourceId, ProgressRecord record) { }
    public override void WriteInformation(InformationRecord record) { }

    public override string ReadLine() => Value<string>(_server.Ask("ReadLine")) ?? "";
    public override SecureString ReadLineAsSecureString() => Value<SecureString>(_server.Ask("ReadLineAsSecureString")) ?? new SecureString();

    public override Dictionary<string, PSObject> Prompt(string caption, string message, Collection<FieldDescription> descriptions)
    {
        var fields = descriptions.Select(static d => (JsonNode?)new JsonObject
        {
            ["name"] = d.Name, ["label"] = d.Label, ["help"] = d.HelpMessage, ["type"] = d.ParameterTypeFullName, ["mandatory"] = d.IsMandatory,
        }).ToArray();
        var reply = _server.Ask("Prompt", caption, message, new JsonArray(fields));
        var answers = new Dictionary<string, PSObject>(StringComparer.OrdinalIgnoreCase);
        for (var i = 0; i < descriptions.Count && i < reply.Payload.Length; i++)
            if (reply.Payload[i] is { } value) answers[descriptions[i].Name] = PSObject.AsPSObject(value);
        return answers;
    }

    public override int PromptForChoice(string caption, string message, Collection<ChoiceDescription> choices, int defaultChoice) =>
        _server.Ask("PromptForChoice", caption, message, Choices(choices), defaultChoice).Number("r", defaultChoice);

    public Collection<int> PromptForChoice(string? caption, string? message, Collection<ChoiceDescription> choices, IEnumerable<int>? defaultChoices)
    {
        var defaults = defaultChoices is null ? null : new JsonArray(defaultChoices.Select(static i => (JsonNode?)i).ToArray());
        var reply = _server.Ask("PromptForChoices", caption, message, Choices(choices), defaults);
        return new Collection<int>(reply.Items("r").Select(static n => (int)n!).ToList());
    }

    public override PSCredential PromptForCredential(string caption, string message, string userName, string targetName) =>
        PromptForCredential(caption, message, userName, targetName, PSCredentialTypes.Default, PSCredentialUIOptions.Default);

    public override PSCredential PromptForCredential(string caption, string message, string userName, string targetName,
        PSCredentialTypes allowedCredentialTypes, PSCredentialUIOptions options) =>
        Value<PSCredential>(_server.Ask("PromptForCredential", caption, message, userName, targetName, (int)allowedCredentialTypes, (int)options))!;

    private static JsonArray Choices(Collection<ChoiceDescription> choices) =>
        new(choices.Select(static c => (JsonNode?)new JsonObject { ["label"] = c.Label, ["help"] = c.HelpMessage }).ToArray());

    private static T? Value<T>(Wire.Message reply) where T : class =>
        (reply.Payload.FirstOrDefault() is PSObject p ? p.BaseObject : reply.Payload.FirstOrDefault()) as T;
}

/// <summary>The console is the user's, so a module gets its size and a private set of colours, and no access to the screen.</summary>
internal sealed class ContainerRawUI : PSHostRawUserInterface
{
    private readonly Server _server;
    internal ContainerRawUI(Server server) => _server = server;

    public override ConsoleColor ForegroundColor { get; set; } = ConsoleColor.Gray;
    public override ConsoleColor BackgroundColor { get; set; } = ConsoleColor.Black;
    public override Coordinates CursorPosition { get; set; }
    public override Coordinates WindowPosition { get; set; }
    public override int CursorSize { get; set; } = 25;
    public override Size BufferSize { get; set; } = new(120, 50);
    public override Size WindowSize { get; set; } = new(120, 50);
    public override Size MaxWindowSize => WindowSize;
    public override Size MaxPhysicalWindowSize => WindowSize;
    public override bool KeyAvailable => false;
    public override string WindowTitle { get; set; } = "";

    public override KeyInfo ReadKey(ReadKeyOptions options)
    {
        var reply = _server.Ask("ReadKey", (int)options);
        return new KeyInfo(reply.Number("key", 0), (char)reply.Number("char", 0), (ControlKeyStates)reply.Number("state", 0), reply.Flag("down"));
    }
    public override void FlushInputBuffer() { }
    public override void SetBufferContents(Coordinates origin, BufferCell[,] contents) { }
    public override void SetBufferContents(Rectangle rectangle, BufferCell fill) { }
    public override void ScrollBufferContents(Rectangle source, Coordinates destination, Rectangle clip, BufferCell fill) { }
    public override BufferCell[,] GetBufferContents(Rectangle rectangle) => throw new PSNotSupportedException("A contained module cannot read the screen (GetBufferContents). Keep in a variable what you need again.");
}
