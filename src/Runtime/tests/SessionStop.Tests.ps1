BeforeAll { . "$PSScriptRoot/Helpers.ps1" }

Describe 'Stopping' {
    BeforeAll { $session = New-TestSession; $session.EnsureStarted() }
    AfterAll { $session.Dispose() }
    BeforeEach { $id = $session.ProcessId }
    AfterEach { $session.ProcessId | Should -Be $id -Because 'the container is not replaced'; Get-Output $session (New-Stage Get-Simple) | Should -Be 0 }

    It 'ends a command that writes without end, and runs its cleanup' {
        $i = Start-Stage $session (New-Stage Get-Endless); $r = $null
        1..5 | ForEach-Object { $i.TryRead([ref] $r, 5000) | Should -BeTrue }
        $i.Stop(); (Read-All $i 10)[-1].Data.ErrorId | Should -Be MxcInvocationStopped; $i.Dispose()
        Get-Output $session (New-Stage Get-Cleaned) | Should -BeTrue
    }
    It 'interrupts a command that is busy and writes nothing, and keeps the module''s state' {
        $n = Get-Output $session (New-Stage Add-Count)
        $i = Start-Stage $session (New-Stage Wait-Long); $sw = [Diagnostics.Stopwatch]::StartNew()
        $i.Stop(); (Read-All $i 10)[-1].Data.ErrorId | Should -Be MxcInvocationStopped
        $sw.Elapsed.TotalSeconds | Should -BeLessThan 5; $i.Dispose()
        Get-Output $session (New-Stage Add-Count) | Should -Be ($n + 1)
    }
    It 'ends one that waits for input, and one never read' {
        $a = Start-Stage $session (New-Stage Use-Item) -ExpectsInput; $b = Start-Stage $session (New-Stage Write-Many @{ Count = 5000 })
        $a.Dispose(); $b.Dispose()
    }
    It 'lets another invocation finish when only one is stopped' {
        $a = Start-Stage $session (New-Stage Use-Item) -ExpectsInput; $a.WriteInput(1)
        $b = Start-Stage $session (New-Stage Get-Endless); $r = $null; $b.TryRead([ref] $r, 5000) | Should -BeTrue; $b.Dispose()
        $a.CompleteInput(); @(Read-All $a | Where-Object Kind -eq Output).Count | Should -Be 3; $a.Dispose()
    }
}

Describe 'A session that ends' {
    It 'leaves no process behind on Dispose, even while a command runs' {
        $s = New-TestSession; $i = Start-Stage $s (New-Stage Wait-Long); $id = $s.ProcessId; Test-Process $id | Should -BeTrue
        $sw = [Diagnostics.Stopwatch]::StartNew(); $s.Dispose(); $sw.Elapsed.TotalSeconds | Should -BeLessThan 5
        Test-Process $id | Should -BeFalse; (Read-All $i 5)[-1].Data | Should -BeOfType Microsoft.PowerShell.Mxc.MxcException
    }
    It 'reports a server that dies, and says so again on the next call' {
        $s = New-TestSession; $s.EnsureStarted(); $id = $s.ProcessId
        $e = (Invoke-Stage $s (New-Stage Stop-Server))[-1].Data
        $e | Should -BeOfType Microsoft.PowerShell.Mxc.MxcException; $e.Message | Should -Match 'exit code 4'
        $s.State | Should -Be Broken; (Get-MxcError { Start-Stage $s (New-Stage Get-Simple) }).ErrorId | Should -Be MxcSessionBroken
        Wait-Gone $id | Should -BeTrue
    }
    It 'ends the container of a command that cannot be stopped' {
        $limit = $sessions.GetType().Assembly.GetType('Microsoft.PowerShell.Mxc.Runtime.MxcSession').GetProperty('StopLimit', [Reflection.BindingFlags]'Static,NonPublic')
        $limit.SetValue($null, [timespan]::FromSeconds(2))
        $s = New-TestSession; $i = Start-Stage $s (New-Stage Wait-Forever); $id = $s.ProcessId
        $i.Stop(); (Read-All $i 15)[-1].Data | Should -BeOfType Microsoft.PowerShell.Mxc.MxcException
        Wait-Gone $id | Should -BeTrue; $s.State | Should -Be Broken
    }
    It 'takes the container along when the host is killed' {
        $script = Join-Path $TestDrive host.ps1
        Set-Content $script "`$TestDrive = '$TestDrive'; . '$PSScriptRoot/Helpers.ps1'; `$s = New-TestSession; `$s.EnsureStarted(); [Console]::Out.WriteLine(`"id=`$(`$s.ProcessId)`"); Start-Sleep 60"
        $info = [Diagnostics.ProcessStartInfo]::new($pwsh); $info.RedirectStandardOutput = $true; '-NoProfile', '-File', $script | ForEach-Object { $info.ArgumentList.Add($_) }
        $p = [Diagnostics.Process]::Start($info)
        do { $line = $p.StandardOutput.ReadLine() } until ($null -eq $line -or $line -match 'id=(\d+)')
        $id = [int]$Matches[1]; Test-Process $id | Should -BeTrue
        $p.Kill(); Wait-Gone $id | Should -BeTrue
    }
}
