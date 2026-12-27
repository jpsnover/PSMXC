BeforeAll {
    . "$PSScriptRoot/TestSetup.ps1"
    $work = (New-Item -ItemType Directory (Join-Path $TestDrive work)).FullName
    $policy = New-TestPolicy $work
    Set-Location $work
}

Describe 'Start-MxcJob' {
    BeforeEach { Set-Location $work }
    AfterEach { Get-Job | Remove-Job -Force }

    It 'returns a real job that Receive-Job and Wait-Job handle' {
        $pattern = 'used'
        $job = Start-MxcJob -MxcPolicy $policy { "value=$using:pattern"; "pid=$PID"; "location=$PWD" } -Name contained
        $job | Should -BeOfType ([System.Management.Automation.Job])
        $job.Name | Should -Be 'contained'
        $job.PSJobTypeName | Should -Be 'MxcJob'
        $job.PolicyName | Should -Be 'TestPolicy'
        (Get-Job -Name contained).Id | Should -Be $job.Id
        ($job | Wait-Job -Timeout 60).State | Should -Be 'Completed'
        $out = Receive-Job $job
        $out | Should -Contain 'value=used'
        $out | Should -Contain "location=$work"
        $out | Should -Not -Contain "pid=$PID"
        $mxc.Remoting.Processes[-1].Process.HasExited | Should -BeTrue
    }

    It 'works with Receive-Job -Wait, -ArgumentList and pipeline input' {
        $r = 1, 2 | Start-MxcJob -MxcPolicy $policy { param($factor) $input | ForEach-Object { $_ * $factor } } -ArgumentList 5 |
            Receive-Job -Wait -AutoRemoveJob
        $r | Should -Be 5, 10
    }

    It 'delivers errors and warnings through the job' {
        $job = Start-MxcJob -MxcPolicy $policy { Write-Error 'job-error'; Write-Warning 'job-warning'; 'ok' }
        $r = Receive-Job $job -Wait -ErrorVariable errors -ErrorAction SilentlyContinue -WarningVariable warnings -WarningAction SilentlyContinue
        $r | Should -Be 'ok'
        "$errors" | Should -Match 'job-error'
        "$warnings" | Should -Match 'job-warning'
        $job.State | Should -Be 'Completed'
    }

    It 'takes terminal control codes out of every message stream, and leaves output objects alone' {
        $job = Start-MxcJob -MxcPolicy $policy {
            $e = [char]27
            Write-Warning "w$e[2Kx $e[31mred"
            Write-Verbose "v$e[2Kx" -Verbose
            $DebugPreference = 'Continue'; Write-Debug "d$e[2Kx"
            Write-Host "h$e[2Kx"
            Write-Information "i$e[2Kx" -InformationAction Continue
            Write-Information ([pscustomobject]@{ Name = "o$e[2Kx" }) -InformationAction Continue
            Write-Host "c$e[2Kx" -ForegroundColor Red -NoNewline
            Write-Progress -Activity "a$e[2Kx" -Status "s$e[2Kx" -CurrentOperation "o$e[2Kx"
            "out$e[2Kx"
        }
        $null = Wait-Job $job -Timeout 60
        $job.State | Should -Be 'Completed'
        $job.Warning.Message | Should -BeExactly "wx $([char]27)[31mred"
        $job.Verbose.Message | Should -BeExactly 'vx'
        $job.Debug.Message | Should -BeExactly 'dx'
        $job.Information | ForEach-Object { "$($_.MessageData)" } | Should -BeExactly 'hx', 'ix', '@{Name=ox}', 'cx'
        $job.Information[3].MessageData.ForegroundColor | Should -Be 'Red'
        $job.Information[3].MessageData.NoNewLine | Should -BeTrue
        $progress = $job.Progress | Where-Object Activity -Like 'a*' | Select-Object -First 1
        $progress.Activity, $progress.StatusDescription, $progress.CurrentOperation | Should -BeExactly 'ax', 'sx', 'ox'
        $job.Output[0] | Should -BeExactly "out$([char]27)[2Kx"
    }

    It 'fails with the reason when the script block throws' {
        $job = Start-MxcJob -MxcPolicy $policy { 'before'; throw 'job-boom' }
        ($job | Wait-Job -Timeout 60).State | Should -Be 'Failed'
        $r = Receive-Job $job -ErrorVariable errors -ErrorAction SilentlyContinue
        $r | Should -Be 'before'
        "$errors" | Should -Match 'job-boom'
        Stop-Job $job
        $job.State | Should -Be 'Failed'
    }

    It 'stops with Stop-Job and ends the container' {
        $job = Start-MxcJob -MxcPolicy $policy { 'running'; Start-Sleep 120 }
        $job.State | Should -Be 'Running'
        $sw = [Diagnostics.Stopwatch]::StartNew()
        Stop-Job $job
        $sw.Elapsed.TotalSeconds | Should -BeLessThan 30
        $job.State | Should -Be 'Stopped'
        $mxc.Remoting.Processes[-1].Process.WaitForExit(10000) | Should -BeTrue
    }

    # PowerShell's remoting can report a job stopped before its script block runs as failed, so this repeats.
    It 'is Stopped, without errors, when stopped as soon as it starts' {
        $results = foreach ($i in 1..8) {
            $job = Start-MxcJob -MxcPolicy $policy { Start-Sleep 120 }
            Stop-Job $job
            "$($job.State) errors=$($job.Error.Count) $($job.Error)"
            Remove-Job $job
        }
        $results | Should -Be (@('Stopped errors=0 ') * 8)
    }

    It 'stays Failed when stopped and its denials cannot be read (Windows records denials)' -Skip:(-not $IsWindows) {
        $mxc.Remoting.DenialFailure = [Microsoft.PowerShell.Mxc.MxcException]::new('MxcDenialCaptureFailed', 'no report', $null, $null, $null)
        try { $job = Start-MxcJob -MxcPolicy $policy { Start-Sleep 120 } -MxcDenialVariable d }
        finally { $mxc.Remoting.DenialFailure = $null }
        Stop-Job $job
        $job.State | Should -Be 'Failed'
        "$($job.Error)" | Should -Match 'no report'
    }

    It 'is removed by Remove-Job, -Force while it runs, ending the container' {
        $job = Start-MxcJob -MxcPolicy $policy { Start-Sleep 120 }
        { Remove-Job $job -ErrorAction Stop } | Should -Throw
        Remove-Job $job -Force
        Get-Job | Should -BeNullOrEmpty
        $mxc.Remoting.Processes[-1].Process.WaitForExit(10000) | Should -BeTrue
    }

    It 'fills -MxcDenialVariable by the time Receive-Job -Wait returns (Windows records denials)' -Skip:(-not $IsWindows) {
        $mxc.Remoting.Denials.Add((New-TestDenial 'C:\src\x'))
        try {
            $job = Start-MxcJob -MxcPolicy $policy { 1 } -MxcDenialVariable d
            $null = Receive-Job $job -Wait
        }
        finally { $mxc.Remoting.Denials.Clear() }
        $d.Resource | Should -Be 'C:\src\x'
        $job.Denials.Resource | Should -Be 'C:\src\x'
    }

    It 'fails at once, leaving no job, when the launch is refused' {
        $mxc.Remoting.Refusal = [Microsoft.PowerShell.Mxc.MxcException]::new('MxcLaunchFailed', 'no', $null, $null, $null)
        try { $e = Get-TerminatingError { Start-MxcJob -MxcPolicy $policy { 1 } } }
        finally { $mxc.Remoting.Refusal = $null }
        $e.FullyQualifiedErrorId | Should -BeLike 'MxcLaunchFailed,*'
        $e.TargetObject.Name | Should -Be 'TestPolicy'
        Get-Job | Should -BeNullOrEmpty
    }

    It 'fails before launch from an ungranted location' {
        Set-Location $TestDrive
        $e = Get-TerminatingError { Start-MxcJob -MxcPolicy $policy { 1 } }
        $e.FullyQualifiedErrorId | Should -BeLike 'MxcWorkingDirectoryNotGranted,*'
    }
}
