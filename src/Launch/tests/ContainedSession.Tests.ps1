BeforeAll {
    . "$PSScriptRoot/RealSetup.ps1"
    $box = New-Sandbox $TestDrive
    $work = $box.Work
    $policy = $box.Policy
    Set-Location $work
}

Describe 'Invoke-MxcCommand in a real container' {
    BeforeEach { Set-Location $work }

    It 'runs contained, with $using:, arguments, pipeline input and the location' {
        $secret = $box.Secret
        $r = 1, 2 | Invoke-MxcCommand -MxcPolicy $policy {
            param($tag)
            [pscustomobject]@{
                Sum = ($input | Measure-Object -Sum).Sum
                Tag = $tag
                Location = "$PWD"
                Secret = [string](Get-Content $using:secret -ErrorAction Ignore)
            }
        } -ArgumentList 'arg'
        $r.Sum | Should -Be 3
        $r.Tag | Should -Be 'arg'
        $r.Location | Should -Be $work
        $r.Secret | Should -BeNullOrEmpty
    }

    It 'runs under the policy''s language mode' {
        $restricted = $policy.Clone()
        $restricted.Sidecar.LanguageMode = 'ConstrainedLanguage'
        Invoke-MxcCommand -MxcPolicy $restricted { "$($ExecutionContext.SessionState.LanguageMode)" } | Should -Be 'ConstrainedLanguage'
        $null = Invoke-MxcCommand -MxcPolicy $restricted { [Net.WebClient]::new() } -ErrorVariable errors -ErrorAction SilentlyContinue
        $errors.Count | Should -BeGreaterThan 0
        Invoke-MxcCommand -MxcPolicy $restricted { "$ErrorActionPreference" } | Should -Be 'Continue'
    }

    It 'streams results while the script block is still running' {
        $go = Join-Path $work "go-$([guid]::NewGuid().ToString('n').Substring(0, 6))"
        # The block waits for a file that is written only when its first result has reached the caller.
        $seen = Invoke-MxcCommand -MxcPolicy $policy {
            'first'
            $limit = [datetime]::Now.AddSeconds(30)
            while (-not (Test-Path $using:go) -and [datetime]::Now -lt $limit) { Start-Sleep -Milliseconds 50 }
            (Test-Path $using:go) ? 'streamed' : 'held back'
        } | ForEach-Object { if ($_ -eq 'first') { Set-Content $go x }; $_ }
        $seen | Should -Be 'first', 'streamed'
    }

    It 'fills the error stream from the container' {
        $null = Invoke-MxcCommand -MxcPolicy $policy { Get-Content $using:box.Secret } -ErrorVariable errors -ErrorAction SilentlyContinue
        $errors.Count | Should -BeGreaterThan 0
    }
}

Describe 'Start-MxcJob in a real container' {
    BeforeEach { Set-Location $work }
    AfterEach { Get-Job | Remove-Job -Force }

    It 'is received, waited for and contained' {
        $job = Start-MxcJob -MxcPolicy $policy { "id=$PID"; [string](Get-Content $using:box.Secret -ErrorAction Ignore); 'end' }
        $out = Receive-Job $job -Wait
        $job.State | Should -Be 'Completed'
        $out | Should -Not -Contain 'TOPSECRET'
        $out[-1] | Should -Be 'end'
    }

    It 'works with Wait-Job, and Remove-Job -Force ends the container of a running job' {
        $named = New-MxcPolicy -Name "Removed$([guid]::NewGuid().ToString('n').Substring(0, 8))" -ForPowerShell | Add-MxcFileRule -ReadWrite $work
        $done = Start-MxcJob -MxcPolicy $named { 'result' }
        ($done | Wait-Job -Timeout 60).State | Should -Be 'Completed'
        Receive-Job $done | Should -Be 'result'
        Remove-Job $done
        Get-Job -Id $done.Id -ErrorAction Ignore | Should -BeNullOrEmpty

        $running = Start-MxcJob -MxcPolicy $named { 'up'; Start-Sleep 120 }
        $limit = [datetime]::Now.AddSeconds(60)
        while (-not $running.Output.Count -and [datetime]::Now -lt $limit) { Start-Sleep -Milliseconds 50 }
        @(Get-MxcContainer -PolicyName $named.Name).Count | Should -Be 1
        { Remove-Job $running -ErrorAction Stop } | Should -Throw
        Remove-Job $running -Force
        Get-Job -Id $running.Id -ErrorAction Ignore | Should -BeNullOrEmpty
        $limit = [datetime]::Now.AddSeconds(30)
        while ((Get-MxcContainer -PolicyName $named.Name -ErrorAction Ignore) -and [datetime]::Now -lt $limit) { Start-Sleep -Milliseconds 100 }
        Get-MxcContainer -PolicyName $named.Name -ErrorAction Ignore | Should -BeNullOrEmpty
    }

    It 'shows no terminal control code a contained script writes to a message stream' {
        $job = Start-MxcJob -MxcPolicy $policy {
            $e = [char]27
            $hostile = "$e[2K$e]52;c;aGk=$([char]7)$e[1A`r"
            Write-Warning "warning$hostile"
            Write-Verbose "verbose$hostile" -Verbose
            $DebugPreference = 'Continue'; Write-Debug "debug$hostile"
            Write-Host "host$hostile"
            Write-Information "information$hostile" -InformationAction Continue
            Write-Progress -Activity "progress$hostile" -Status "status$hostile"
        }
        $null = Wait-Job $job -Timeout 60
        $held = @($job.Warning.Message; $job.Verbose.Message; $job.Debug.Message
            $job.Information | ForEach-Object { "$($_.MessageData)" }; $job.Progress.Activity; $job.Progress.StatusDescription)
        foreach ($word in 'warning', 'verbose', 'debug', 'host', 'information', 'progress', 'status') { $held | Should -Contain $word }
        ($held -join '') | Should -Not -Match '[\x00-\x1F]'
        $shown = Receive-Job $job -Verbose -Debug *>&1 | Out-String
        $shown | Should -Match 'warning'
        $shown | Should -Not -Match '\x1b\[2K|\x1b\]52|\x1b\[1A'
        Remove-Job $job
    }

    # A .NET call cannot be interrupted, so the stop request goes unanswered and Stop-Job kills the container.
    It 'is Stopped when the container has to be killed because it does not answer' {
        $job = Start-MxcJob -MxcPolicy $policy { 'running'; [Threading.Thread]::Sleep(120000) }
        $limit = [datetime]::Now.AddSeconds(60)
        while (-not $job.Output.Count -and [datetime]::Now -lt $limit) { Start-Sleep -Milliseconds 50 }
        $sw = [Diagnostics.Stopwatch]::StartNew()
        Stop-Job $job
        $sw.Elapsed.TotalSeconds | Should -BeGreaterThan 9
        $sw.Elapsed.TotalSeconds | Should -BeLessThan 45
        "$($job.State) errors=$($job.Error.Count) $($job.Error)" | Should -Be 'Stopped errors=0 '
        Remove-Job $job
    }

    It 'is stopped by Stop-Job, and the container goes with it' {
        $job = Start-MxcJob -MxcPolicy $policy { Start-Sleep 120 }
        $sw = [Diagnostics.Stopwatch]::StartNew()
        Stop-Job $job
        $job.State | Should -Be 'Stopped'
        $job.Error | Should -BeNullOrEmpty
        $sw.Elapsed.TotalSeconds | Should -BeLessThan 30
        Remove-Job $job
    }
}

Describe 'Enter-MxcSession in a real container' {
    It 'enters a <Mode> contained session; <Leave> returns to the shell and ends the container' -ForEach @(
        @{ Leave = 'exit'; Mode = 'FullLanguage' }
        @{ Leave = 'Exit-PSSession'; Mode = 'FullLanguage' }
        @{ Leave = 'exit'; Mode = 'ConstrainedLanguage' }
    ) {
        $setup = Join-Path $work 'setup.ps1'
        # Outside what any container here can write.
        $audit = Join-Path $TestDrive "audit-$([guid]::NewGuid().ToString('n').Substring(0, 6)).txt"
        Set-Content $setup @"
`$env:MXC_TEST_MODULE = '$env:MXC_TEST_MODULE'
. '$PSScriptRoot/RealSetup.ps1'
`$inHost = 'host'
Set-Location '$work'
`$policy = New-MxcPolicy -Name Entered -ForPowerShell | Add-MxcFileRule -ReadWrite '$work'
`$policy.Sidecar.LanguageMode = '$Mode'
Set-Content '$audit.hash' ([Microsoft.PowerShell.Mxc.MxcServices]::Get[Microsoft.PowerShell.Mxc.IMxcPolicyService]().GetHash(`$policy))
"@
        # What is typed after Enter-MxcSession runs in the session. The lines after the exit can be lost while it closes.
        $typed = @(
            ". '$setup'"
            'Enter-MxcSession $policy'
            "`"inside=`$([bool]`$inHost) secret=`$(Get-Content '$($box.Secret)' -ErrorAction Ignore) at=`$PWD`""
            "Set-Content '$work/entered.txt' `$PID"
            $Leave
            'Start-Sleep 2'
            "`"back=`$([bool]`$inHost)`""
            '"left=$(@(Get-Process | Where-Object { $_.Parent.Id -eq $PID -and $_.Name -match "pwsh|bwrap|-exec" }).Count)"'
            "Set-Content '$audit' `$auditRecords.ToArray()"
        )
        $out = Invoke-TypedHost $pwshExe $typed
        $out | Should -Match ([regex]::Escape("inside=False secret= at=$work"))
        $out | Should -Match 'back=True'
        "$work/entered.txt" | Should -Exist
        $out | Should -Match 'left=0'
        $records = @(Get-Content $audit)
        $records.Count | Should -Be 1
        $records[0] | Should -Match "kind=Session .*hash=$(Get-Content "$audit.hash") "
    }
}

Describe 'Invoke-MxcLearning in a real container' {
    BeforeEach { Set-Location $work }

    It 'shows no terminal control code from the script as a warning or information (Windows records denials)' -Skip:(-not $IsWindows) {
        $null = Invoke-MxcLearning -MxcPolicy $policy {
            "output$([char]27)[2Kx"
            Write-Error "failure$([char]27)[2Kx"
            throw "thrown$([char]27)[2Kx"
        } -WarningVariable warnings -InformationVariable information -WarningAction SilentlyContinue
        "$warnings" | Should -Match 'failurex'
        "$warnings" | Should -Match 'thrownx'
        ($information | ForEach-Object { "$($_.MessageData)" }) | Should -Contain 'outputx'
        "$warnings $($information.MessageData)" | Should -Not -Match '\x1b'
    }

    It 'reports what the script was denied, and Update-MxcPolicy accepts it (Windows records denials)' -Skip:(-not $IsWindows) {
        $secret = $box.Secret
        $denials = @(Invoke-MxcLearning -MxcPolicy $policy { Get-Content $using:secret } -WarningAction SilentlyContinue -InformationVariable seen)
        # The read was blocked, not only recorded.
        "$seen" | Should -Not -Match 'TOPSECRET'
        foreach ($denial in $denials) { $denial | Should -BeOfType ([Microsoft.PowerShell.Mxc.MxcDenial]) }
        $denials.Resource | Should -Contain $secret
        $updated = $denials | Where-Object Resource -eq $secret | Update-MxcPolicy $policy -Confirm:$false
        Invoke-MxcCommand -MxcPolicy $updated { Get-Content $using:secret } | Should -Be 'TOPSECRET'
    }

    It 'allows and records with -Permissive -Force (Windows records denials)' -Skip:(-not $IsWindows) {
        $secret = $box.Secret
        $r = @(Invoke-MxcLearning -MxcPolicy $policy { Get-Content $using:secret } -Permissive -Force `
                -InformationVariable info -WarningAction SilentlyContinue)
        "$info" | Should -Match 'TOPSECRET'
        $r.Resource | Should -Contain $secret
    }

    It 'needs -Force for -Permissive, and runs nothing without it' {
        $marker = Join-Path $work 'permissive-ran.txt'
        $failure = $null
        try { Invoke-MxcLearning -MxcPolicy $policy { Set-Content $using:marker x } -Permissive } catch { $failure = $_ }
        $failure.FullyQualifiedErrorId | Should -BeLike 'MxcPermissiveRequiresForce,*'
        $marker | Should -Not -Exist
    }

    It 'reports itself unavailable (MXC records denials only on Windows)' -Skip:$IsWindows {
        $failure = $null
        try { Invoke-MxcLearning -MxcPolicy $policy { 1 } } catch { $failure = $_ }
        $failure.FullyQualifiedErrorId | Should -BeLike 'MxcLearningUnavailable,*'
    }
}
