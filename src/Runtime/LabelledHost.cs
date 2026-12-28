using System.Collections.ObjectModel;
using System.Globalization;
using System.Management.Automation;
using System.Management.Automation.Host;
using System.Management.Automation.Runspaces;
using System.Runtime.CompilerServices;
using System.Security;

namespace Microsoft.PowerShell.Mxc.Runtime;

/// <summary>
/// The host a container sees. Every prompt says where it comes from, so contained code cannot pass itself off as the
/// user's shell, and calls that would steer the shell or read its screen are refused.
/// </summary>
internal sealed class LabelledHost : PSHost, IHostSupportsInteractiveSession
{
    private readonly PSHost _host;
    private readonly LabelledUI? _ui;

    internal LabelledHost(PSHost host, string label, bool noPrompt = false)
    {
        _host = host;
        _ui = host.UI is null ? null : new LabelledUI(host.UI, label, noPrompt);
    }

    public override string Name => _host.Name;
    public override Version Version => _host.Version;
    public override Guid InstanceId { get; } = Guid.NewGuid();
    public override CultureInfo CurrentCulture => _host.CurrentCulture;
    public override CultureInfo CurrentUICulture => _host.CurrentUICulture;
    public override PSHostUserInterface? UI => _ui;

    public override void SetShouldExit(int exitCode) { } // Ends the container's own shell, never this one.
    public override void EnterNestedPrompt() => throw new NotSupportedException("A contained command cannot open a nested prompt here (EnterNestedPrompt). Have it ask with Read-Host or a choice instead.");
    public override void ExitNestedPrompt() => throw new NotSupportedException("A contained command cannot close a nested prompt of this PowerShell (ExitNestedPrompt). Type exit at that prompt yourself.");

    /// <summary>The contained runspace this host serves; only that one may be left.</summary>
    internal Runspace? Contained { get; set; }
    public bool IsRunspacePushed => _host is IHostSupportsInteractiveSession { IsRunspacePushed: true };
    public Runspace? Runspace => (_host as IHostSupportsInteractiveSession)?.Runspace;
    public void PushRunspace(Runspace runspace) => throw new NotSupportedException("A contained command cannot enter another session here (PushRunspace). Use Invoke-Command in it, or enter the session from your own prompt.");
    /// <summary>
    /// exit and Exit-PSSession in an entered session arrive here. Contained code can send the same call at any time, so
    /// it is ignored unless the user is in this very session: it must not end a session entered to another machine.
    /// </summary>
    public void PopRunspace()
    {
        if (Contained is { } mine && _host is IHostSupportsInteractiveSession { IsRunspacePushed: true } host && host.Runspace?.InstanceId == mine.InstanceId)
            host.PopRunspace();
    }

    public override void NotifyBeginApplication() { }
    public override void NotifyEndApplication() { }

    // Only these: the host converts what the user types, and must not do that with a type the container picked.
    internal static Type FieldType(string? name) => name switch
    {
        "System.Security.SecureString" => typeof(SecureString),
        "System.Management.Automation.PSCredential" => typeof(PSCredential),
        "System.Int32" => typeof(int),
        "System.Boolean" => typeof(bool),
        "System.String[]" => typeof(string[]),
        "System.Object[]" or "System.Array" => typeof(object[]),
        _ => typeof(string),
    };

    /// <summary>Contained output that reached the user by another way than this host.</summary>
    internal void NoteOutput(MxcRecord record)
    {
        if (record.Kind is MxcRecordKind.HostCall or MxcRecordKind.Completed or MxcRecordKind.InputProcessed) return;
        if (record.Data is InformationRecord { MessageData: HostInformationMessage { NoNewLine: true } h }) _ui?.Wrote(h.Message, endsLine: false);
        else _ui?.Wrote(null, endsLine: true);
    }

    /// <summary>
    /// One prompt at a time per terminal, and no contained output while one is open: from another thread it could push
    /// the label away or write over it.
    /// </summary>
    private static readonly ConditionalWeakTable<PSHostUserInterface, object> s_terminals = new();

    private sealed class LabelledUI : PSHostUserInterface, IHostUISupportsMultipleChoiceSelection
    {
        private const int MaxCaption = 200, MaxMessage = 1000, MaxName = 100, MaxItems = 50;
        /// <summary>How much may be written on the line of a key prompt before its label is shown again.</summary>
        private const int MaxEcho = 200;

        private readonly PSHostUserInterface _ui;
        private readonly LabelledRawUI? _raw;
        private readonly string _label;
        private readonly bool _noPrompt;
        private readonly object _terminal;
        private volatile int _sinceLabel = int.MaxValue;

        internal LabelledUI(PSHostUserInterface ui, string label, bool noPrompt)
        {
            _ui = ui; _label = $"[{MxcTerminalText.Prompt(label, MaxCaption)}]"; _noPrompt = noPrompt;
            _terminal = s_terminals.GetOrCreateValue(ui);
            _raw = ui.RawUI is null ? null : new LabelledRawUI(ui.RawUI, this);
        }

        public override PSHostRawUserInterface? RawUI => _raw;
        public override bool SupportsVirtualTerminal => _ui.SupportsVirtualTerminal;

        /// <summary>Asks the user something. The label must be visible whatever was written before.</summary>
        internal T Ask<T>(Func<T> ask)
        {
            if (_noPrompt) throw new PSInvalidOperationException($"{_label} asked for input and was refused, because the session was created with -NoHostPrompt. Pass the value as a parameter, or create the session without -NoHostPrompt.");
            lock (_terminal)
            {
                // Contained output may have left the text hidden or in the colour of the background.
                if (_ui.SupportsVirtualTerminal) _ui.Write(MxcTerminalText.ResetColour);
                var answer = ask();
                _sinceLabel = int.MaxValue;
                return answer;
            }
        }

        internal void Show(string? text, bool endsLine, Action show)
        {
            lock (_terminal) { Wrote(text, endsLine); show(); }
        }

        // Without the lock: a session notes output while it holds its own, and a prompt can stay open for long.
        internal void Wrote(string? text, bool endsLine)
        {
            _sinceLabel = endsLine || _sinceLabel > MaxEcho || text?.Contains('\n') == true ? int.MaxValue : _sinceLabel + (text?.Length ?? 0);
        }

        /// <summary>Reads a key under a visible label. A program that reads many keys does not get one for each.</summary>
        internal KeyInfo ReadKey(PSHostRawUserInterface raw, ReadKeyOptions options)
        {
            var shown = 0;
            var key = Ask(() =>
            {
                if (_sinceLabel > MaxEcho) _ui.WriteLine(Caption("asks for key presses")); else shown = _sinceLabel;
                return raw.ReadKey(options);
            });
            _sinceLabel = shown;
            return key;
        }

        private string Caption(string? caption) => MxcTerminalText.Prompt(caption, MaxCaption) is { Length: > 0 } text ? $"{_label} {text}" : _label;
        private static string Message(string? message) => MxcTerminalText.Prompt(message, MaxMessage);
        private static string Name(string? name, string missing) => MxcTerminalText.Prompt(name, MaxName) is { Length: > 0 } text ? text : missing;

        public override string ReadLine() => Ask(() => { _ui.WriteLine(Caption("asks for input")); return _ui.ReadLine(); });
        public override SecureString ReadLineAsSecureString() => Ask(() => { _ui.WriteLine(Caption("asks for hidden input")); return _ui.ReadLineAsSecureString(); });

        public override Dictionary<string, PSObject> Prompt(string caption, string message, Collection<FieldDescription> descriptions)
        {
            CheckCount(descriptions.Count);
            var fields = new Collection<FieldDescription>();
            var original = new Dictionary<string, string>(StringComparer.Ordinal);
            foreach (var d in descriptions)
            {
                var name = Name(d.Name, "Value");
                for (var n = 2; !original.TryAdd(name, d.Name); n++) name = $"{Name(d.Name, "Value")} ({n})";
                var field = new FieldDescription(name) { Label = MxcTerminalText.Prompt(d.Label, MaxName), HelpMessage = Message(d.HelpMessage), IsMandatory = d.IsMandatory };
                field.SetParameterType(FieldType(d.ParameterTypeFullName));
                fields.Add(field);
            }
            var answers = Ask(() => _ui.Prompt(Caption(caption), Message(message), fields));
            return answers?.Where(a => original.ContainsKey(a.Key)).ToDictionary(a => original[a.Key], static a => a.Value)!;
        }

        public override int PromptForChoice(string caption, string message, Collection<ChoiceDescription> choices, int defaultChoice)
        {
            var clean = Choices(choices);
            return Ask(() => _ui.PromptForChoice(Caption(caption), Message(message), clean, defaultChoice));
        }

        public Collection<int> PromptForChoice(string? caption, string? message, Collection<ChoiceDescription> choices, IEnumerable<int>? defaultChoices)
        {
            if (_ui is not IHostUISupportsMultipleChoiceSelection multiple) throw new NotSupportedException($"{_label} asked for a choice of several items, which this host ('{_ui.GetType().Name}') cannot show. Pass the choice as a parameter, or run the command in a console.");
            var clean = Choices(choices);
            return Ask(() => multiple.PromptForChoice(Caption(caption), Message(message), clean, defaultChoices));
        }

        private static Collection<ChoiceDescription> Choices(Collection<ChoiceDescription> choices)
        {
            CheckCount(choices.Count);
            return new(choices.Select(static c => new ChoiceDescription(Name(c.Label, "(no name)"), Message(c.HelpMessage))).ToList());
        }

        private static void CheckCount(int count)
        {
            if (count > MaxItems) throw new PSArgumentException($"A contained command asked for {count} things at once and was refused: it can ask for at most {MaxItems}. Have it ask in several steps.");
        }

        public override PSCredential PromptForCredential(string caption, string message, string userName, string targetName) =>
            Ask(() => _ui.PromptForCredential(Caption(caption), Message(message), MxcTerminalText.Prompt(userName, MaxCaption), MxcTerminalText.Prompt(targetName, MaxCaption)));
        public override PSCredential PromptForCredential(string caption, string message, string userName, string targetName,
            PSCredentialTypes allowedCredentialTypes, PSCredentialUIOptions options) =>
            Ask(() => _ui.PromptForCredential(Caption(caption), Message(message), MxcTerminalText.Prompt(userName, MaxCaption), MxcTerminalText.Prompt(targetName, MaxCaption), allowedCredentialTypes, options));

        public override void Write(string value) => Write(value, false, _ui.Write);
        public override void Write(ConsoleColor foregroundColor, ConsoleColor backgroundColor, string value) => Write(value, false, s => _ui.Write(foregroundColor, backgroundColor, s));
        public override void WriteLine() => Write("", true, _ => _ui.WriteLine());
        public override void WriteLine(string value) => Write(value, true, _ui.WriteLine);
        public override void WriteLine(ConsoleColor foregroundColor, ConsoleColor backgroundColor, string value) => Write(value, true, s => _ui.WriteLine(foregroundColor, backgroundColor, s));
        public override void WriteErrorLine(string value) => Write(value, true, _ui.WriteErrorLine);
        public override void WriteDebugLine(string message) => Write(message, true, _ui.WriteDebugLine);
        public override void WriteVerboseLine(string message) => Write(message, true, _ui.WriteVerboseLine);
        public override void WriteWarningLine(string message) => Write(message, true, _ui.WriteWarningLine);

        private void Write(string? text, bool endsLine, Action<string> write)
        {
            var clean = MxcTerminalText.Output(text);
            Show(clean, endsLine, () => write(clean));
        }

        public override void WriteProgress(long sourceId, ProgressRecord record)
        {
            // Not empty, or the record refuses it.
            record.Activity = MxcTerminalText.Output(record.Activity) is { Length: > 0 } activity ? activity : " ";
            record.StatusDescription = MxcTerminalText.Output(record.StatusDescription) is { Length: > 0 } status ? status : " ";
            record.CurrentOperation = MxcTerminalText.Output(record.CurrentOperation);
            Show(null, true, () => _ui.WriteProgress(sourceId, record));
        }

        public override void WriteInformation(InformationRecord record)
        {
            var clean = HostCalls.Contained(MxcTerminalText.Data(record.MessageData), record.Source, record.Tags);
            clean.TimeGenerated = record.TimeGenerated;
            Show(null, true, () => _ui.WriteInformation(clean));
        }
    }

    private sealed class LabelledRawUI : PSHostRawUserInterface
    {
        private readonly PSHostRawUserInterface _raw;
        private readonly LabelledUI _ui;

        internal LabelledRawUI(PSHostRawUserInterface raw, LabelledUI ui) { _raw = raw; _ui = ui; }

        private void Draw(Action draw) => _ui.Show(null, endsLine: true, draw);

        // Text in the colour of its background would hide the label of the next prompt.
        public override ConsoleColor ForegroundColor { get => _raw.ForegroundColor; set => Draw(() => { if (value != _raw.BackgroundColor) _raw.ForegroundColor = value; }); }
        public override ConsoleColor BackgroundColor { get => _raw.BackgroundColor; set => Draw(() => { if (value != _raw.ForegroundColor) _raw.BackgroundColor = value; }); }
        public override Coordinates CursorPosition { get => _raw.CursorPosition; set => Draw(() => _raw.CursorPosition = value); }
        public override Coordinates WindowPosition { get => _raw.WindowPosition; set { } }
        public override int CursorSize { get => _raw.CursorSize; set => _raw.CursorSize = value; }
        public override Size BufferSize { get => _raw.BufferSize; set { } }
        public override Size WindowSize { get => _raw.WindowSize; set { } }
        public override Size MaxWindowSize => _raw.MaxWindowSize;
        public override Size MaxPhysicalWindowSize => _raw.MaxPhysicalWindowSize;
        public override bool KeyAvailable => _raw.KeyAvailable;
        public override string WindowTitle { get => ""; set { } }

        public override KeyInfo ReadKey(ReadKeyOptions options) => _ui.ReadKey(_raw, options);
        public override void FlushInputBuffer() => _raw.FlushInputBuffer();
        public override void SetBufferContents(Coordinates origin, BufferCell[,] contents) => Draw(() => _raw.SetBufferContents(origin, contents));
        public override void SetBufferContents(Rectangle rectangle, BufferCell fill) => Draw(() => _raw.SetBufferContents(rectangle, fill));
        public override void ScrollBufferContents(Rectangle source, Coordinates destination, Rectangle clip, BufferCell fill) => Draw(() => _raw.ScrollBufferContents(source, destination, clip, fill));
        public override BufferCell[,] GetBufferContents(Rectangle rectangle) => throw new NotSupportedException("A contained command cannot read the screen (GetBufferContents). Have it keep in a variable what it needs again.");
    }
}
