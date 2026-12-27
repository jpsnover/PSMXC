# A host that records, in order, everything that would reach the user's terminal. Dot-sourced by tests.
Add-Type -ReferencedAssemblies ([psobject].Assembly.Location), System.Collections, System.Runtime, System.Threading, System.Security.SecureString, System.ObjectModel, System.Console, System.Linq @"
using System; using System.Collections.Generic; using System.Collections.ObjectModel; using System.Globalization; using System.Linq; using System.Management.Automation; using System.Management.Automation.Host; using System.Security; using System.Threading.Tasks;
public class ScreenHost : PSHost {
    public ScreenUI Screen = new ScreenUI();
    public override string Name => "Screen"; public override Version Version => new Version(1, 0); public override Guid InstanceId { get; } = Guid.NewGuid();
    public override CultureInfo CurrentCulture => CultureInfo.InvariantCulture; public override CultureInfo CurrentUICulture => CultureInfo.InvariantCulture;
    public override PSHostUserInterface UI => Screen; public override void EnterNestedPrompt() { } public override void ExitNestedPrompt() { }
    public override void NotifyBeginApplication() { } public override void NotifyEndApplication() { } public override void SetShouldExit(int c) { }
}
public class ScreenUI : PSHostUserInterface, IHostUISupportsMultipleChoiceSelection {
    public List<string> Log = new List<string>(); public ScreenRaw Raw; public PSHostUserInterface Other; public ScreenUI() { Raw = new ScreenRaw(this); }
    public void L(params string[] s) { lock (Log) Log.AddRange(s.Select(x => x ?? "")); }
    public override PSHostRawUserInterface RawUI => Raw; public override bool SupportsVirtualTerminal => true;
    public override string ReadLine() {
        // Someone else writes while the user is typing.
        if (Other != null) { var o = Other; Other = null; var t = Task.Run(() => o.WriteLine("late")); L("early=" + t.Wait(300)); }
        L("(read)"); return "typed";
    }
    public override SecureString ReadLineAsSecureString() { L("(read)"); return new SecureString(); }
    public override void Write(string v) => L(v); public override void Write(ConsoleColor f, ConsoleColor b, string v) => L(v); public override void WriteLine(string v) => L(v);
    public override void WriteErrorLine(string v) => L(v); public override void WriteDebugLine(string v) => L(v); public override void WriteVerboseLine(string v) => L(v); public override void WriteWarningLine(string v) => L(v);
    public override void WriteProgress(long i, ProgressRecord r) => L(r.Activity, r.StatusDescription, r.CurrentOperation);
    public InformationRecord LastInformation; public override void WriteInformation(InformationRecord r) { LastInformation = r; L(r.MessageData.ToString()); }
    public override Dictionary<string, PSObject> Prompt(string c, string m, Collection<FieldDescription> d) { L(c, m); foreach (var f in d) L(f.Name, f.Label, f.HelpMessage); L("(read)"); return d.ToDictionary(f => f.Name, f => PSObject.AsPSObject(f.ParameterTypeName == "SecureString" ? new SecureString() : (object)"typed")); }
    public override int PromptForChoice(string c, string m, Collection<ChoiceDescription> ch, int d) { L(c, m); foreach (var x in ch) L(x.Label, x.HelpMessage); L("(read)"); return 0; }
    public Collection<int> PromptForChoice(string c, string m, Collection<ChoiceDescription> ch, IEnumerable<int> d) { PromptForChoice(c, m, ch, 0); return new Collection<int> { 0 }; }
    public override PSCredential PromptForCredential(string c, string m, string u, string t) { L(c, m, u, t, "(read)"); return new PSCredential("u", new SecureString()); }
    public override PSCredential PromptForCredential(string c, string m, string u, string t, PSCredentialTypes a, PSCredentialUIOptions o) => PromptForCredential(c, m, u, t);
}
public class ScreenRaw : PSHostRawUserInterface {
    ScreenUI _ui; public ScreenRaw(ScreenUI ui) { _ui = ui; }
    public override ConsoleColor ForegroundColor { get; set; } = ConsoleColor.Gray; public override ConsoleColor BackgroundColor { get; set; } = ConsoleColor.Black;
    public override Coordinates CursorPosition { get; set; } public override Coordinates WindowPosition { get; set; } public override int CursorSize { get; set; } = 1;
    public override Size BufferSize { get; set; } = new Size(120, 50); public override Size WindowSize { get; set; } = new Size(120, 50); public override Size MaxWindowSize => new Size(120, 50); public override Size MaxPhysicalWindowSize => new Size(120, 50);
    public override bool KeyAvailable => false; public override string WindowTitle { get; set; } = "";
    public override KeyInfo ReadKey(ReadKeyOptions o) { _ui.L("(read)"); return new KeyInfo(65, 'a', 0, true); }
    public override void FlushInputBuffer() { } public override void SetBufferContents(Coordinates o, BufferCell[,] c) { } public override void SetBufferContents(Rectangle r, BufferCell f) { }
    public override BufferCell[,] GetBufferContents(Rectangle r) => null; public override void ScrollBufferContents(Rectangle s, Coordinates d, Rectangle c, BufferCell f) { }
}
"@
