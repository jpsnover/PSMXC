# A host that answers every question at once and keeps what it was asked. Dot-sourced after Common.ps1.
if (-not ('AnsweringHost' -as [type])) {
    Add-Type -IgnoreWarnings -WarningAction SilentlyContinue -TypeDefinition @'
using System;
using System.Collections.Concurrent;
using System.Collections.Generic;
using System.Collections.ObjectModel;
using System.Globalization;
using System.Management.Automation;
using System.Management.Automation.Host;
using System.Security;
public sealed class AnsweringHost : PSHost
{
    readonly AnsweringUI _ui = new();
    public ConcurrentQueue<string> Asked => _ui.Asked;
    public override CultureInfo CurrentCulture => CultureInfo.InvariantCulture;
    public override CultureInfo CurrentUICulture => CultureInfo.InvariantCulture;
    public override Guid InstanceId { get; } = Guid.NewGuid();
    public override string Name => "Answering";
    public override Version Version { get; } = new(1, 0);
    public override PSHostUserInterface UI => _ui;
    public override void EnterNestedPrompt() => throw new NotSupportedException();
    public override void ExitNestedPrompt() => throw new NotSupportedException();
    public override void NotifyBeginApplication() { }
    public override void NotifyEndApplication() { }
    public override void SetShouldExit(int exitCode) { }
}
public sealed class AnsweringUI : PSHostUserInterface
{
    readonly System.Text.StringBuilder _shown = new();
    public ConcurrentQueue<string> Asked { get; } = new();
    string Answer(string text) { Asked.Enqueue(_shown.ToString() + text); _shown.Clear(); return "yes"; }
    public override PSHostRawUserInterface RawUI => null;
    public override string ReadLine() => Answer("");
    public override SecureString ReadLineAsSecureString() => throw new NotSupportedException();
    public override Dictionary<string, PSObject> Prompt(string caption, string message, Collection<FieldDescription> fields)
    {
        var answers = new Dictionary<string, PSObject>();
        foreach (var f in fields) answers[f.Name] = PSObject.AsPSObject(Answer(caption + " " + message + " " + f.Name));
        return answers;
    }
    public override int PromptForChoice(string caption, string message, Collection<ChoiceDescription> choices, int defaultChoice) { Answer(caption + " " + message); return defaultChoice; }
    public override PSCredential PromptForCredential(string caption, string message, string userName, string targetName) => throw new NotSupportedException();
    public override PSCredential PromptForCredential(string caption, string message, string userName, string targetName, PSCredentialTypes types, PSCredentialUIOptions options) => throw new NotSupportedException();
    public override void Write(string value) => _shown.Append(value);
    public override void Write(ConsoleColor foreground, ConsoleColor background, string value) => _shown.Append(value);
    public override void WriteLine(string value) => _shown.Append(value);
    public override void WriteErrorLine(string value) { }
    public override void WriteDebugLine(string value) { }
    public override void WriteVerboseLine(string value) { }
    public override void WriteWarningLine(string value) { }
    public override void WriteProgress(long sourceId, ProgressRecord record) { }
}
'@
}
# Runs a pipeline with this host in a runspace of its own, or throws when it takes too long.
function Invoke-Answering($Session, [string] $ProxyPath, [string] $Text, [int] $Seconds) {
    $answering = [AnsweringHost]::new()
    $rs = [runspacefactory]::CreateRunspace($answering); $rs.Open()
    $ps = [powershell]::Create($rs)
    try {
        $null = $ps.AddScript("param(`$module, `$mxc, `$bind, `$work) Import-Module `$mxc; `$m = Import-Module `$module -PassThru -DisableNameChecking; [Microsoft.PowerShell.Mxc.MxcProxyModules]::Bind(`$m, `$bind); Set-Location `$work; $Text")
        foreach ($a in $ProxyPath, $env:MXC_TEST_MODULE, [Microsoft.PowerShell.Mxc.MxcProxyBinding]::new($Session, 'Widgets', $WidgetsPath), $Work) { $null = $ps.AddArgument($a) }
        $run = $ps.BeginInvoke()
        if (-not $run.AsyncWaitHandle.WaitOne($Seconds * 1000)) { $null = $ps.BeginStop($null, $null); throw "Not finished within $Seconds seconds. Asked: $($answering.Asked -join '; ')" }
        $out = $ps.EndInvoke($run)
        if ($ps.HadErrors) { throw $ps.Streams.Error[0] }
        [pscustomobject]@{ Out = @($out); Asked = @($answering.Asked) }
    }
    finally { if ($run.IsCompleted) { $ps.Dispose(); $rs.Dispose() } }
}
