BeforeAll {
    . "$PSScriptRoot/Helpers.ps1"
    Add-Type -ReferencedAssemblies ([psobject].Assembly.Location), System.Collections, System.Runtime, System.Threading, System.Security.SecureString, System.ObjectModel, System.Console, System.Linq @"
using System; using System.Collections.Generic; using System.Collections.ObjectModel; using System.Globalization; using System.Management.Automation; using System.Management.Automation.Host; using System.Security;
public class RecordingHost : PSHost {
    public RecordingUI Rec = new RecordingUI(); public int Exits;
    public override string Name => "Recording"; public override Version Version => new Version(1, 0); public override Guid InstanceId { get; } = Guid.NewGuid();
    public override CultureInfo CurrentCulture => CultureInfo.InvariantCulture; public override CultureInfo CurrentUICulture => CultureInfo.InvariantCulture;
    public override PSHostUserInterface UI => Rec; public override void EnterNestedPrompt() => Exits++; public override void ExitNestedPrompt() { }
    public override void NotifyBeginApplication() { } public override void NotifyEndApplication() { } public override void SetShouldExit(int c) => Exits++;
}
public class RecordingUI : PSHostUserInterface {
    public List<string> Log = new List<string>(); void L(string s) { lock (Log) Log.Add(s); }
    public override PSHostRawUserInterface RawUI => null;
    public override string ReadLine() { L("ReadLine"); return "typed"; } public override SecureString ReadLineAsSecureString() { L("Secure"); return new SecureString(); }
    public override void Write(string v) => L(v); public override void Write(ConsoleColor f, ConsoleColor b, string v) => L(v); public override void WriteLine(string v) => L(v);
    public override void WriteErrorLine(string v) => L(v); public override void WriteDebugLine(string v) => L(v); public override void WriteVerboseLine(string v) => L(v); public override void WriteWarningLine(string v) => L(v);
    public override void WriteProgress(long i, ProgressRecord r) { }
    public override Dictionary<string, PSObject> Prompt(string c, string m, Collection<FieldDescription> d) { L("Prompt:" + c); var r = new Dictionary<string, PSObject>(); foreach (var f in d) r[f.Name] = PSObject.AsPSObject("typed"); return r; }
    public override int PromptForChoice(string c, string m, Collection<ChoiceDescription> ch, int d) { L("Choice:" + c); return 0; }
    public override PSCredential PromptForCredential(string c, string m, string u, string t) { L("Credential:" + c); return new PSCredential("u", new SecureString()); }
    public override PSCredential PromptForCredential(string c, string m, string u, string t, PSCredentialTypes a, PSCredentialUIOptions o) => PromptForCredential(c, m, u, t);
}
"@
    $started = [Action[Microsoft.PowerShell.Mxc.IMxcProcess]] { param($p) $script:process = $p }
}

Describe 'IMxcRemotingService' {
    BeforeAll {
        $work = New-Work; $policy = New-TestPolicy $work 'Remote'
        $secret = Join-Path $TestDrive secret.txt; Set-Content $secret TOPSECRET
        $testHost = [RecordingHost]::new()
        $runspace = $remoting.OpenRunspace((New-ServerRequest $policy $work), $testHost, $started)
        $session = [System.Management.Automation.Runspaces.PSSession]::Create($runspace, 'MXC', $null)
        $opened = $process
    }
    AfterAll { $runspace.Dispose() }

    It 'runs Invoke-Command -Session, with $using:' {
        $n = 20
        Invoke-Command -Session $session { $using:n + 1 } | Should -Be 21
        Invoke-Command -Session $session { "$($ExecutionContext.SessionState.LanguageMode)" } | Should -Be 'FullLanguage'
    }
    It 'runs in the container: an ungranted read is denied' {
        $out = Invoke-Command -Session $session { param($s) Get-Content $s } -ArgumentList $secret -ErrorVariable e -ErrorAction SilentlyContinue
        $out | Should -BeNullOrEmpty
        $e.Count | Should -BeGreaterThan 0
        # A process this container cannot see is this one.
        Invoke-Command -Session $session { param($id, $file) Set-Content $file x; Test-Path $file } -ArgumentList $PID, (Join-Path $work ok.txt) | Should -BeTrue
        Join-Path $work ok.txt | Should -Exist
    }
    It 'streams a large payload both ways' {
        $big = 'x' * 3MB
        (Invoke-Command -Session $session { param($b) $b + 'y' } -ArgumentList $big).Length | Should -Be (3MB + 1)
        (1..2000 | Invoke-Command -Session $session { $input | ForEach-Object { $_ * 2 } } | Measure-Object -Sum).Sum | Should -Be 4002000
    }
    It 'labels prompts and ignores calls that would steer the host' {
        $ps = [powershell]::Create(); $ps.Runspace = $runspace
        $r = $ps.AddScript('Read-Host name; $null = $Host.UI.PromptForChoice("Delete?", "sure", @("&Yes","&No"), 0); $null = $Host.UI.PromptForCredential("Sign in", "m", "u", "t"); $Host.SetShouldExit(3); $Host.UI.ReadLine()').Invoke()
        $r | Should -Be @('typed', 'typed')
        $testHost.Exits | Should -Be 0
        $log = $testHost.Rec.Log -join "`n"
        $log | Should -Match '(Prompt:\[MXC Remote\]|\[MXC Remote\] asks for input)'
        $log | Should -Match 'Choice:\[MXC Remote\] Delete\?'
        $log | Should -Match 'Credential:\[MXC Remote\]'
        $ps.Dispose()
    }
    It 'survives a program that prints to the server''s own stdout' {
        Invoke-Command -Session $session {
            $o = [Diagnostics.ProcessStartInfo]::new($(if ($IsWindows) { "$env:SYSTEMROOT\System32\cmd.exe" } else { '/bin/sh' }), $(if ($IsWindows) { '/c echo stray' } else { '-c "echo stray"' }))
            $o.UseShellExecute = $false; [Diagnostics.Process]::Start($o).WaitForExit(); 'fine'
        } | Should -Be 'fine'
    }
    It 'ends the container before Dispose returns' {
        $r = $remoting.OpenRunspace((New-ServerRequest $policy $work), $null, $started)
        $id = $process.Id; Test-Process $id | Should -BeTrue
        $r.Dispose()
        $process.HasExited | Should -BeTrue
        Test-Process $id | Should -BeFalse
    }
    It 'breaks the runspace, and says why, when the server exits' {
        $r = $remoting.OpenRunspace((New-ServerRequest $policy $work), $null, $started)
        $ps = [powershell]::Create(); $ps.Runspace = $r
        { $ps.AddScript('[Environment]::Exit(9)').Invoke() } | Should -Throw
        for ($i = 0; $i -lt 100 -and $r.RunspaceStateInfo.State -ne 'Broken'; $i++) { Start-Sleep -Milliseconds 50 }
        $r.RunspaceStateInfo.State | Should -Be 'Broken'
        $r.RunspaceStateInfo.Reason.Message | Should -Match "'Remote' ended \(exit code 9\)"
        $r.Dispose()
    }
}

Describe 'An ordinary contained runspace' {
    # A session refuses these (SessionProtocol.Tests.ps1); jobs and Invoke-MxcCommand need them.
    It 'still brings every stream and forwarded events' {
        $work = New-Work; $rs = $remoting.OpenRunspace((New-ServerRequest (New-TestPolicy $work) $work), $null)
        try {
            $ps = [powershell]::Create($rs)
            $null = $ps.AddScript('$VerbosePreference = $DebugPreference = "Continue"; Write-Warning w; Write-Verbose v; Write-Debug d; Write-Information i; Write-Progress p; Register-EngineEvent Plain.Event -Forward; $null = New-Event Plain.Event -MessageData m; "out"').Invoke()
            foreach ($kind in 'Warning', 'Verbose', 'Debug', 'Information') { "$($ps.Streams.$kind)" | Should -Be "$kind".Substring(0, 1).ToLower() -Because $kind }
            $ps.Streams.Progress[0].Activity | Should -Be p
            for ($n = 0; $n -lt 100 -and -not $rs.Events.ReceivedEvents.Count; $n++) { Start-Sleep -Milliseconds 50 }; $rs.Events.ReceivedEvents[0].MessageData | Should -Be m; $ps.Dispose()
        } finally { $rs.Dispose() }
    }
}
