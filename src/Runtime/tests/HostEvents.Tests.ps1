# A contained module's engine events arrive in the caller's own event queue, as they would without a container.
BeforeAll {
    . "$PSScriptRoot/Helpers.ps1"; . "$PSScriptRoot/ScreenHost.ps1"
    $module = Join-Path $PSScriptRoot Modules Events Events.psm1; $hostile = Join-Path $PSScriptRoot Modules Hostile Hostile.psm1
    $limits = $remoting.GetType().Assembly.GetType('Microsoft.PowerShell.Mxc.Runtime.HostEvents'); $flags = [Reflection.BindingFlags]'Static,NonPublic'
    function Set-Limit([string] $Name, $Value) { $p = $limits.GetProperty($Name, $flags); $p.GetValue($null); $p.SetValue($null, $Value) }
    function Clear-Queue { Get-Event | Remove-Event }
    # Runs a command and returns its output; what the user would see is in $screen.
    function Invoke-Shown($Stage) {
        $screen.Screen.Log.Clear(); $r = @(Invoke-Stage $s $Stage -TestHost $screen); if ($r[-1].Data) { throw $r[-1].Data }
        $script:warnings = @(($r | Where-Object Kind -eq Warning).Data.Message) + @($screen.Screen.Log); ($r | Where-Object Kind -eq Output).Data
    }
    $screen = [ScreenHost]::new()
}

Describe 'An event raised by a contained module' {
    BeforeAll { $s = New-TestSession -Module $module; $loaded = Get-Output $s (New-Stage Get-One @{} Events); $first = @(Get-Event) }
    AfterAll { $s.Dispose(); Clear-Queue }
    BeforeEach { Clear-Queue }

    It 'while it was imported arrives with the first command' { $loaded | Should -Be 1; $first.SourceIdentifier | Should -Be Mxc.Loaded; $first.MessageData | Should -Be 'at import' }
    It 'arrives with its sender, data and arguments' {
        $null = Get-Output $s (New-Stage Send-Event @{ Sender = 'me'; Data = @{ a = 1 }; Arguments = 5, $null, 'x' } Events)
        $e = @(Get-Event); $e.Count | Should -Be 1; $e[0].SourceIdentifier | Should -Be Mxc.Test; $e[0].Sender | Should -Be me; $e[0].MessageData.a | Should -Be 1
        $e[0].SourceArgs.Count | Should -Be 3; $e[0].SourceArgs[0] | Should -Be 5; $e[0].SourceArgs[1] | Should -BeNullOrEmpty; $e[0].SourceArgs[2] | Should -Be x
        $e[0].RunspaceId | Should -Be ([runspace]::DefaultRunspace.InstanceId)
    }
    It 'arrives with nothing in it when nothing was given' { $null = Get-Output $s (New-Stage Send-Event @{} Events); $e = @(Get-Event); $e.Count | Should -Be 1; $e[0].MessageData | Should -BeNullOrEmpty; $e[0].Sender | Should -BeNullOrEmpty; $e[0].SourceArgs.Count | Should -Be 0 }
    It 'runs the action the user registered, and is then not in the queue' {
        $global:seen = @(); $null = Register-EngineEvent Mxc.Test -Action { $global:seen += "$($Event.MessageData) from $sender with $args" }
        try { $null = Get-Output $s (New-Stage Send-Event @{ Sender = 'me'; Data = 'd'; Arguments = 1, 2 } Events); $global:seen | Should -Be 'd from me with 1 2'; Get-Event | Should -BeNullOrEmpty }
        finally { Get-EventSubscriber | Where-Object SourceIdentifier -eq Mxc.Test | Unregister-Event; Remove-Variable seen -Scope Global }
    }
    It 'keeps its place between the outputs' {
        $i = Start-Stage $s (New-Stage Send-Between @{} Events); $r = $null
        try {
            $order = do { $null = $i.TryRead([ref] $r, 20000); if ($r.Kind -eq 'HostCall') { $r.Data.Invoke(); "$(@(Get-Event)[-1].MessageData)" } elseif ($r.Kind -eq 'Warning') { 'w' } elseif ($r.Kind -eq 'Output') { "$($r.Data)" } } until ($r.Kind -eq 'Completed')
            $order | Should -Be 1, first, 2, w, second, 3
        } finally { $i.Dispose() }
    }
    It 'arrives when the command fails after it' { { Get-Output $s (New-Stage Send-AndFail @{} Events) } | Should -Throw '*failed*'; (Get-Event).SourceIdentifier | Should -Be Mxc.Failed }
    It 'by a timer that nobody handles arrives as well, also when nothing ran at the time' {
        $null = Get-Output $s (New-Stage Start-Timer @{} Events); Get-Event | Should -BeNullOrEmpty; Start-Sleep -Milliseconds 800
        Get-Output $s (New-Stage Get-One @{} Events) | Should -Be 1; $e = @(Get-Event); $e.SourceIdentifier | Should -Be Mxc.Timer; $e.Sender.Interval | Should -Be 200
    }
    It 'and handled by the module itself does not reach the host' { Get-Output $s (New-Stage Use-OwnHandler @{} Events) | Should -Be 'handled mine'; Get-Event | Should -BeNullOrEmpty }
    It 'and taken from the queue by the module itself does not reach the host' { Get-Output $s (New-Stage Wait-Own @{} Events) | Should -Be 'waited for own'; Get-Event | Should -BeNullOrEmpty }
    It 'can still be waited for by the module after it was sent' { Get-Output $s (New-Stage Wait-Told @{} Events) | Should -Be 'waited for own'; (Get-Event).SourceIdentifier | Should -Be Mxc.Told }
    It 'that cannot be sent becomes a warning, and the session goes on' {
        Invoke-Shown (New-Stage Send-Odd @{} Events) | Should -Be after; "$warnings" | Should -BeLike '*Mxc.Odd*could not be sent*Mxc.Deep*could not be sent*'
        Get-Event | Should -BeNullOrEmpty; Get-Output $s (New-Stage Get-One @{} Events) | Should -Be 1
    }
}

Describe 'A hostile module' {
    BeforeAll { $s = New-TestSession -Module $module, $hostile; $null = Get-Output $s (New-Stage Get-One @{} Events) }
    AfterAll { $s.Dispose(); Clear-Queue }
    BeforeEach { Clear-Queue }

    It 'cannot raise <_>, which only this PowerShell may' -ForEach 'PowerShell.Exiting', 'powershell.OnIdle' {
        $global:ran = 0; $job = Register-EngineEvent $_ -Action { $global:ran++ }
        try {
            $null = Get-Output $s (New-Stage Send-Event @{ Id = $_ } Events)
            Invoke-Shown (New-Stage Send-RawEvent @{ Id = $_ } Hostile) | Should -Be survived; "$warnings" | Should -BeLike '*only this PowerShell*dropped*'
            $global:ran | Should -Be 0; Get-Event | Should -BeNullOrEmpty
        } finally { Get-EventSubscriber | Where-Object Action -eq $job | Unregister-Event; Remove-Variable ran -Scope Global }
    }
    It 'cannot pose as an object the user is watching' {
        $timer = [Timers.Timer]::new(1e6); $global:ran = 0; $null = Register-ObjectEvent $timer Elapsed -SourceIdentifier Mxc.Mine -Action { $global:ran++ }
        try { $null = Invoke-Shown (New-Stage Send-Event @{ Id = 'Mxc.Mine'; Count = 3 } Events); $global:ran | Should -Be 0; Get-Event | Should -BeNullOrEmpty; @($warnings -like '*Mxc.Mine*dropped*').Count | Should -Be 1 }
        finally { Unregister-Event Mxc.Mine; $timer.Dispose(); Remove-Variable ran -Scope Global }
    }
    It 'cannot fill the user''s queue, by number' {
        $old = Set-Limit MaxWaiting 50
        try {
            $null = Invoke-Shown (New-Stage Send-Event @{ Count = 200 } Events); @(Get-Event).Count | Should -Be 50; @($warnings -like '*Remove-Event*').Count | Should -Be 1
            Clear-Queue; $null = Invoke-Shown (New-Stage Send-Event @{ Count = 20 } Events); @(Get-Event).Count | Should -Be 20 -Because 'removing events makes room'
        } finally { $null = Set-Limit MaxWaiting $old }
    }
    It 'cannot fill the user''s queue, by size' {
        $t = New-TestSession -Module $module; $old = Set-Limit MaxWaitingBytes 4MB
        try { $null = Get-Output $t (New-Stage Get-One @{} Events); Clear-Queue; $null = Get-Output $t (New-Stage Send-Event @{ Count = 10; Data = 'x' * 1MB } Events); @(Get-Event).Count | Should -Be 2 -Because 'each takes 1.4 MB in the pipe' }
        finally { $null = Set-Limit MaxWaitingBytes $old; $t.Dispose() }
    }
}
