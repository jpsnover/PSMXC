BeforeAll {
    . "$PSScriptRoot/Helpers.ps1"
    $ref = [psobject].Assembly.Location, 'System.Collections', 'System.Runtime', 'System.Threading', 'System.Security.SecureString', 'System.ObjectModel', 'System.Console', 'System.Linq'
    Add-Type -ReferencedAssemblies $ref @"
using System; using System.Collections.Generic; using System.Collections.ObjectModel; using System.Globalization; using System.Management.Automation; using System.Management.Automation.Host; using System.Security;
public class AnswerHost : PSHost { public AnswerUI A = new AnswerUI(); public override string Name => "A"; public override Version Version => new Version(1, 0); public override Guid InstanceId { get; } = Guid.NewGuid();
  public override CultureInfo CurrentCulture => CultureInfo.InvariantCulture; public override CultureInfo CurrentUICulture => CultureInfo.InvariantCulture; public override PSHostUserInterface UI => A;
  public override void EnterNestedPrompt() { } public override void ExitNestedPrompt() { } public override void NotifyBeginApplication() { } public override void NotifyEndApplication() { } public override void SetShouldExit(int c) { } }
public class AnswerUI : PSHostUserInterface { public List<string> Log = new List<string>(); public int N; public override PSHostRawUserInterface RawUI => null;
  public override string ReadLine() { N++; return "r" + N; } public override SecureString ReadLineAsSecureString() => new SecureString();
  public override void Write(string v) => Log.Add(v); public override void Write(ConsoleColor f, ConsoleColor b, string v) => Log.Add(v); public override void WriteLine(string v) => Log.Add(v);
  public override void WriteErrorLine(string v) { } public override void WriteDebugLine(string v) { } public override void WriteVerboseLine(string v) { } public override void WriteWarningLine(string v) { } public override void WriteProgress(long i, ProgressRecord r) { }
  public override Dictionary<string, PSObject> Prompt(string c, string m, Collection<FieldDescription> d) { Log.Add(c); var r = new Dictionary<string, PSObject>(); foreach (var f in d) r[f.Name] = "typed"; return r; }
  public override int PromptForChoice(string c, string m, Collection<ChoiceDescription> ch, int d) => 0; public override PSCredential PromptForCredential(string c, string m, string u, string t) => null;
  public override PSCredential PromptForCredential(string c, string m, string u, string t, PSCredentialTypes a, PSCredentialUIOptions o) => null; }
"@
    $session = New-TestSession -Module $Gadgets, (Join-Path $PSScriptRoot Modules Second Second.psm1)
    $session.EnsureStarted()
}
AfterAll { $session.Dispose() }

# The limit is 1000 unread records per invocation.
Describe 'Overlapping invocations of one session' {
    It 'A | B: B waits for input while A writes more than the limit' {
        $a = Start-Stage $session (New-Stage Write-Many @{ Count = 3500 }); $b = Start-Stage $session (New-Stage Use-Item) -ExpectsInput
        $r = $null; $out = [Collections.Generic.List[object]]::new(); $end = [DateTime]::Now.AddSeconds(40)
        do {
            if ($a.TryRead([ref] $r, 200) -and $r.Kind -eq 'Output') { $b.WriteInput($r.Data) }
            $a_done = $r.Kind -eq 'Completed'
            while ($b.TryRead([ref] $r, 0)) { $out.Add($r.Data) }
        } until ($a_done -or [DateTime]::Now -gt $end)
        $b.CompleteInput(); Read-All $b | Where-Object Kind -eq Output | ForEach-Object { $out.Add($_.Data) }
        $out.Count | Should -Be 3502; $out[1] | Should -Be i:m1; $out[3500] | Should -Be i:m3500
        $a.Dispose(); $b.Dispose()
    }
    It 'A | ForEach-Object { B $_ }: B runs to its end while A is paused at the limit' {
        $a = Start-Stage $session (New-Stage Write-Many @{ Count = 2500 }); $r = $null; $n = 0; $inner = 0
        while ($a.TryRead([ref] $r, 20000) -and $r.Kind -eq 'Output') {
            if (++$n % 500 -eq 1) { $inner += @(Get-Output $session (New-Stage Use-Item) -In $r.Data).Count }
        }
        $r.Kind | Should -Be Completed; $n | Should -Be 2500; $inner | Should -Be 15
        $a.Dispose()
    }
    It 'an invocation under another one still finishes when only it is read' -ForEach 'first', 'second' {
        $one = Start-Stage $session (New-Stage Write-Many @{ Count = 3000; Tag = 'x' }); $two = Start-Stage $session (New-Stage Write-Many @{ Count = 3000; Tag = 'y' })
        Start-Sleep -Milliseconds 300   # both are at their limit now, one step on top of the other
        $read, $rest = if ($_ -eq 'first') { $one, $two } else { $two, $one }
        @(Read-All $read | Where-Object Kind -eq Output).Count | Should -Be 3000
        @(Read-All $rest | Where-Object Kind -eq Output).Count | Should -Be 3000
        $one.Dispose(); $two.Dispose()
    }
    It 'hands a prompt to the caller of another invocation, with the label of the module that asked' {
        $h = [AnswerHost]::new()
        $a = Start-Stage $session (New-Stage Read-Each) -ExpectsInput -TestHost $h -Label Gadgets; $b = Start-Stage $session (New-Stage Read-Second @{} Second) -TestHost $h -Label Second
        $a.WriteInput(1); $a.CompleteInput()
        # Nobody reads A, so reading B runs whichever prompt is on top.
        @(Read-All $b | Where-Object Kind -eq Output).Count | Should -Be 1
        @(Read-All $a | Where-Object Kind -eq Output).Count | Should -Be 1
        $h.A.Log -join "`n" | Should -Match 'MXC Test: Gadgets'; $h.A.Log -join "`n" | Should -Match 'MXC Test: Second'
        $h.A.N | Should -Be 2
        $a.Dispose(); $b.Dispose()
    }
    It 'shares the module''s state between them' {
        $a = Start-Stage $session (New-Stage Use-Item) -ExpectsInput; $a.WriteInput(1)
        $n = Get-Output $session (New-Stage Add-Count); Get-Output $session (New-Stage Add-Count) | Should -Be ($n + 1)
        $a.CompleteInput(); @(Read-All $a | Where-Object Kind -eq Output).Count | Should -Be 3; $a.Dispose()
    }
}
