BeforeAll {
    . "$PSScriptRoot/Helpers.ps1"; $Stateful = Join-Path $PSScriptRoot Modules Stateful Stateful.psm1; $start = "$PWD"
    function New-BackSession([string] $Sync = 'Bidirectional', [string[]] $Allow = @()) {
        $p = New-SessionPolicy; $p.Sidecar.StateSync = $Sync; $p.Sidecar.EnvironmentBackflow = $Allow
        $o = [Microsoft.PowerShell.Mxc.MxcSessionOptions]::new(); $o.Dedicated = $true; $script:work = $p.ReadWritePaths[0]; $s = $sessions.GetOrCreate($p, $o); $s.AddModule($Stateful); $s
    }
}
AfterAll { Set-Location $start }

Describe 'Changes a module makes to its own state' {
    AfterEach { Set-Location $start; $env:MXC_T_BACK = $env:MXC_T_OTHER = $null; if ($s) { $s.Dispose() } }
    It 'reach the caller with Bidirectional: the location, and variables the policy names' {
        $s = New-BackSession -Allow 'MXC_T_B*'; $sub = (New-Item -ItemType Directory (Join-Path $work 'x [y]')).FullName; $env:MXC_T_OTHER = 'old'
        $r = Invoke-Stage $s (New-Stage Set-State @{ Path = ([WildcardPattern]::Escape($sub)); Variables = @{ MXC_T_BACK = 'yes'; MXC_T_OTHER = 'new' } } Stateful)
        "$PWD" | Should -Be $sub; $env:MXC_T_BACK | Should -Be yes; $env:MXC_T_OTHER | Should -Be old
        $i = @($r | Where-Object Kind -eq Information).Data; $i.Count | Should -Be 2; $i.ForEach{ $_.Tags } | Should -Be 'MxcStateBackflow', 'MxcStateBackflow'
        $i.MessageData | Should -Contain "MXC Test: the location is now $sub."; $r[-1].Kind | Should -Be Completed; $r[-1].Data | Should -BeNullOrEmpty
        (Invoke-Stage $s (New-Stage Get-State @{} Stateful)).Kind | Should -Be Output, Completed
        $null = Invoke-Stage $s (New-Stage Set-State @{ Variables = @{ MXC_T_BACK = $null } } Stateful); $env:MXC_T_BACK | Should -BeNullOrEmpty
    }
    It 'stay in the container without it' {
        $s = New-BackSession HostToContainer "*"; Set-Location $work; $sub = (New-Item -ItemType Directory (Join-Path $work sub)).FullName; $r = Invoke-Stage $s (New-Stage Set-State @{ Path = $sub; Variables = @{ MXC_T_BACK = "yes" } } Stateful)
        $r.Kind | Should -Be Output, Completed; "$PWD" | Should -Be $work; $env:MXC_T_BACK | Should -BeNullOrEmpty
    }
    It 'are not applied for a caller that stopped' {
        $s = New-BackSession -Allow "*"; Set-Location $work; $sub = (New-Item -ItemType Directory (Join-Path $work sub)).FullName; $i = Start-Stage $s (New-Stage Set-State @{ Path = $sub } Stateful); $r = $null; $null = $i.TryRead([ref] $r, 20000); $r.Data | Should -Be set
        Start-Sleep 1; $i.Stop(); $null = Read-All $i 10; $i.Dispose(); "$PWD" | Should -Be $work
    }
}

Describe 'What a container sends back' {
    BeforeAll {
        $flags = [Reflection.BindingFlags]'Instance,Static,Public,NonPublic'; $type = $sessions.GetType().Assembly.GetType('Microsoft.PowerShell.Mxc.Runtime.HostState')
        function Send-Back([string] $Json, [string[]] $Allow = '*', [string] $Sync = 'Bidirectional') {
            $p = New-SessionPolicy; $p.Sidecar.StateSync = $Sync; $p.Sidecar.EnvironmentBackflow = $Allow
            , $type.GetMethod('Apply', $flags).Invoke($type.GetConstructors($flags)[0].Invoke(@($p, 'Test')), @([Text.Json.Nodes.JsonNode]::Parse($Json), $ExecutionContext.SessionState, 'M'))
        }
    }
    AfterEach { Set-Location $start }
    It 'cannot set the location to <_>' -ForEach '\\\\server\\share', '//server/share', '\\\\?\\C:\\', 'Env:', 'relative', '..', '', '/no/such/folder', "/tmp/a\u001b[2K" {
        (Send-Back "{`"l`":`"$_`"}").Count | Should -Be 0; "$PWD" | Should -Be $start
    }
    It 'is ignored when it is malformed, or not allowed' {
        foreach ($json in '{"l":5}', '{"l":{}}', '{"e":[]}', '{"e":{"MXC_T_BACK":5}}', '{"e":{"MXC_T_BACK":"a\u0000b"}}', '{"e":{"":"x"}}', '{"e":{"A=B":"x"}}', '{}') { (Send-Back $json).Count | Should -Be 0 -Because $json }
        (Send-Back '{"e":{"PATH":"x"}}' 'MXC_T_*').Count | Should -Be 0; (Send-Back '{"e":{"PATH":"x"}}' @()).Count | Should -Be 0; (Send-Back '{"e":{"MXC_T_BACK":"x"}}' '*' HostToContainer).Count | Should -Be 0
        $env:PATH | Should -Not -Be x; $env:MXC_T_BACK | Should -BeNullOrEmpty
    }
}

Describe 'A server that was interrupted' {
    AfterEach { Set-Location $start; $env:MXC_T_MODE = $null; $s.Dispose() }
    It 'still gets what was sent while it was busy' {
        $s = New-BackSession HostToContainer; Set-Location (Split-Path $Stateful); $i = Start-Stage $s (New-Stage Wait-Forever @{} Stateful); $r = $null; $null = $i.TryRead([ref] $r, 20000)
        # Both wait in the container's queue, which the interruption empties.
        Set-Location $work; $env:MXC_T_MODE = 'kept'; $s.AddModule($Gadgets); $j = Start-Stage $s (New-Stage Get-State @{} Stateful); Start-Sleep -Milliseconds 300
        $i.Stop(); $j.Stop(); $null = Read-All $i 20; $null = Read-All $j 20; $i.Dispose(); $j.Dispose()
        $state = Get-Output $s (New-Stage Get-State @{} Stateful); $state.Mode | Should -Be kept; $state.Location | Should -Be $work
        Get-Output $s (New-Stage Get-Simple) | Should -Be 0; $s.State | Should -Be Open
    }
    It 'that dies while it is interrupted leaves a broken session, a clear error and no call hanging' {
        $s = New-BackSession HostToContainer; Set-Location $work; $i = Start-Stage $s (New-Stage Wait-AndDie @{} Stateful); $r = $null; $null = $i.TryRead([ref] $r, 20000); $id = $s.ProcessId
        $watch = [Diagnostics.Stopwatch]::StartNew(); $i.Stop()
        # Sent while the stop is under way.
        $second = Get-MxcError { Get-Output $s (New-Stage Get-State @{} Stateful) }; $end = (Read-All $i 15)[-1].Data
        $watch.Elapsed.TotalSeconds | Should -BeLessThan 9; $end | Should -BeOfType Microsoft.PowerShell.Mxc.MxcException; # That call was stopped, as asked, and may say so.
       
        $second.Message | Should -BeLike "*exit code 7*"; $second.ErrorId | Should -BeIn MxcSessionBroken, MxcServerFailed; $s.State | Should -Be Broken; Wait-Gone $id | Should -BeTrue; (Get-MxcError { Get-Output $s (New-Stage Get-State @{} Stateful) }).ErrorId | Should -Be MxcSessionBroken
    }
}
