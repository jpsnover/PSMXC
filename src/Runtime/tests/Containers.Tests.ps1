BeforeAll { . "$PSScriptRoot/Helpers.ps1"; $stateful = Join-Path $PSScriptRoot Modules Stateful Stateful.psm1 }

Describe 'Get-MxcContainer and Stop-MxcContainer' {
    BeforeAll {
        $s = New-TestSession @{} Listed; $s.EnsureStarted()
        $work = New-Work; $p = New-TestPolicy $work Sleeper; $process = $launcher.Start((New-ScriptRequest $p $work 'Start-Sleep 100'))
        $q = New-SessionPolicy Remote; $w = New-Work; $q.ReadWritePaths.Add($w); $rs = $remoting.OpenRunspace((New-ServerRequest $q $w), $null)
    }
    AfterAll { $s.Dispose(); $process.Dispose(); $rs.Dispose() }
    It 'lists what this PowerShell started, whatever for' {
        $all = Get-MxcContainer; $all | Should -HaveCount 3
        ($all | Sort-Object PolicyName | ForEach-Object { "$($_.PolicyName) $($_.Kind)" }) -join ', ' | Should -Be 'Listed Session, Remote Remoting, Sleeper Process'
        $all.Backend | Select-Object -Unique | Should -Be ($IsWindows ? 'ProcessContainer' : $IsMacOS ? 'Seatbelt' : 'Bubblewrap')
        ($all | Where-Object Kind -eq Session).Session.Id | Should -Be $s.Id; ($all | Where-Object Kind -eq Session).Id | Should -Be $s.ProcessId
    }
    It 'finds by id and by a policy name with wildcards' {
        (Get-MxcContainer -Id $process.Id).PolicyName | Should -Be Sleeper; (Get-MxcContainer sl*, Remote).PolicyName | Sort-Object | Should -Be Remote, Sleeper
        Get-MxcContainer nobody* | Should -BeNullOrEmpty
    }
    It 'reports an id and a name that nothing has' {
        Get-MxcContainer -Id 1 -ErrorAction SilentlyContinue -ErrorVariable e; $e[0].FullyQualifiedErrorId | Should -BeLike MxcContainerNotFound*
        Stop-MxcContainer -PolicyName Nobody -ErrorAction SilentlyContinue -ErrorVariable e; $e[0].FullyQualifiedErrorId | Should -BeLike MxcContainerNotFound*
        # Not a container, so not ours to stop.
        Stop-MxcContainer $PID -ErrorAction SilentlyContinue -ErrorVariable e; $e[0].FullyQualifiedErrorId | Should -BeLike MxcContainerNotFound*
    }
    It 'shows a table' { $text = Get-MxcContainer | Out-String; $text | Should -Match 'PolicyName\s+Kind\s+Backend'; $text | Should -Match 'Listed\s+Session' }
    It 'stops nothing with -WhatIf' { Get-MxcContainer | Stop-MxcContainer -WhatIf; Get-MxcContainer | Should -HaveCount 3 }
    It 'stops a process by policy name, and its owner sees it end' {
        Stop-MxcContainer -PolicyName Sleep*; Test-Process $process.Id | Should -BeFalse; $process.HasExited | Should -BeTrue
        $process.WaitForExitAsync().Wait(5000) | Should -BeTrue; Get-MxcContainer Sleep* | Should -BeNullOrEmpty
    }
    It 'stops a remoting session by id' {
        Stop-MxcContainer (Get-MxcContainer Remote).Id
        for ($i = 0; $i -lt 100 -and $rs.RunspaceStateInfo.State -eq 'Opened'; $i++) { Start-Sleep -Milliseconds 50 }; $rs.RunspaceStateInfo.State | Should -Be Broken
    }
    It 'stops a session from the pipeline, even one that is busy, and its command ends' {
        $i = Start-Stage $s (New-Stage Start-Sleep @{ Seconds = 60 } '')
        Start-Sleep -Milliseconds 300; Get-MxcContainer Listed | Stop-MxcContainer
        $s.State | Should -Be Closed; (Read-All $i 10)[-1].Data | Should -Not -BeNullOrEmpty; Get-MxcContainer | Should -BeNullOrEmpty
        (Get-MxcError { Start-Stage $s (New-Stage Get-Date @{} '') }).ErrorId | Should -Be MxcSessionClosed
    }
}

Describe 'New-MxcSession' {
    AfterEach { foreach ($x in $s, $t) { if ($x) { $x.Dispose() } } }
    It 'gives a session of its own that has not started' {
        $p = New-SessionPolicy New; $s = New-MxcSession $p; $t = New-MxcSession -MxcPolicy $p
        $s.State | Should -Be NotStarted; $s.Id | Should -Not -Be $t.Id; $s.Name | Should -Be New; $sessions.Sessions.Id | Should -Contain $s.Id
        $o = [Microsoft.PowerShell.Mxc.MxcSessionOptions]::new(); $shared = $sessions.GetOrCreate($p, $o); try { $shared.Id | Should -Not -BeIn $s.Id, $t.Id } finally { $shared.Dispose() }
        $s | Out-String | Should -Match 'New\s+NotStarted'
    }
    It 'takes the language modes from the policy, unless they are given' {
        $p = New-SessionPolicy; $p.Sidecar.LanguageMode = 'ConstrainedLanguage'; $p.Sidecar.EndpointLanguageMode = 'ConstrainedLanguage'
        $s = New-MxcSession $p; $s.Options.LanguageMode | Should -Be ConstrainedLanguage; $s.Options.EndpointLanguageMode | Should -Be ConstrainedLanguage
        $t = New-MxcSession $p -LanguageMode FullLanguage -EndpointLanguageMode NoLanguage; $t.Options.LanguageMode | Should -Be FullLanguage; $t.Options.EndpointLanguageMode | Should -Be NoLanguage
    }
    It 'passes on the other options' {
        $s = New-MxcSession (New-SessionPolicy) -ShareVariable a, b -NoHostPrompt -AllowUnenforced; $s.Options.ShareVariable | Should -Be a, b
        $s.Options.NoHostPrompt | Should -BeTrue; $s.Options.AllowUnenforced | Should -BeTrue; $s.Options.Dedicated | Should -BeTrue
    }
    It 'reports an unknown policy' { { New-MxcSession NoSuchPolicy } | Should -Throw -ErrorId '*NewMxcSessionCommand' }
    It 'with an eager start has the module imported before the first command' {
        $s = New-MxcSession (New-SessionPolicy) -MxcStart Eager; $mark = Join-Path $s.Policy.ReadWritePaths[0] imported.txt
        $module = Join-Path $s.Policy.ReadWritePaths[0] Marks.psm1; Set-Content $module "Set-Content '$mark' x; function Get-One { 1 }"
        $s.AddModule($module)
        for ($i = 0; $i -lt 600 -and -not (Test-Path $mark); $i++) { Start-Sleep -Milliseconds 50 }; $mark | Should -Exist
        Get-Output $s (New-Stage Get-One @{} Marks) | Should -Be 1
    }
    It 'with an eager start still reports a module that does not load' {
        $s = New-MxcSession (New-SessionPolicy) -MxcStart Eager; $s.AddModule((Join-Path $PSScriptRoot Modules Broken Broken.psm1)); $s.EnsureStarted(); Start-Sleep 1
        { Get-Output $s (New-Stage Get-Never @{} Broken) } | Should -Throw; $s.State | Should -Be Open
    }
    It 'stops a command that waits behind an eager import' {
        $s = New-MxcSession (New-SessionPolicy) -MxcStart Eager; $module = Join-Path $s.Policy.ReadWritePaths[0] Slow.psm1; Set-Content $module 'Start-Sleep 40; function Get-One { 1 }'
        $s.EnsureStarted(); $s.AddModule($module); Start-Sleep 1; $i = Start-Stage $s (New-Stage Get-Date @{} '')
        $clock = [Diagnostics.Stopwatch]::StartNew(); $i.Stop(); $null = Read-All $i 20; $clock.Elapsed.TotalSeconds | Should -BeLessThan 15
    }
}

Describe 'Measure-MxcStartup' {
    It 'measures starts and calls and leaves nothing running' {
        $m = Measure-MxcStartup (New-SessionPolicy Measured) -Count 1
        $m.PolicyName | Should -Be Measured; $m.Count | Should -Be 1; foreach ($n in 'ColdStart', 'Launch', 'Connect', 'Load', 'Ready', 'WarmStart', 'Call', 'Call95') { $m.$n | Should -BeGreaterThan 0 -Because $n }
        $m.WarmStart | Should -BeLessThan $m.ColdStart; Get-MxcContainer Measured* | Should -BeNullOrEmpty
    }
    It 'reports a policy that cannot start' {
        $p = New-SessionPolicy Refused; $null = $p.ReadOnlyPaths.Remove($PSHOME); { Measure-MxcStartup $p } | Should -Throw -ErrorId 'MxcPwshNotGranted*'
    }
    It 'can be stopped, and ends its containers' {
        $ps = [powershell]::Create(); $null = $ps.AddScript('param($m, $p) Import-Module $m; Measure-MxcStartup $p -Count 50').AddArgument($env:MXC_TEST_MODULE).AddArgument((New-SessionPolicy Endless))
        $null = $ps.BeginInvoke(); for ($i = 0; $i -lt 400 -and -not (Get-MxcContainer Endless*); $i++) { Start-Sleep -Milliseconds 50 }; $ps.Stop()
        for ($i = 0; $i -lt 200 -and (Get-MxcContainer Endless*); $i++) { Start-Sleep -Milliseconds 50 }; Get-MxcContainer Endless* | Should -BeNullOrEmpty; $ps.Dispose()
    }
}
