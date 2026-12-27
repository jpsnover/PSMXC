BeforeAll {
    . "$PSScriptRoot/RealSetup.ps1"
    $box = New-Sandbox $TestDrive
    $work = $box.Work
    $policy = $box.Policy
    $secret = $box.Secret
    $sub = (New-Item -ItemType Directory (Join-Path $work sub)).FullName

    # The user policy store is this test's own, never the real one (as src/Policy/tests does it).
    $store = [Microsoft.PowerShell.Mxc.MergeMxcPolicyCommand].Assembly.GetType('Microsoft.PowerShell.Mxc.PolicyStore', $true)
    $flags = [Reflection.BindingFlags]'NonPublic, Static'
    $store.GetProperty('UserRootOverride', $flags).SetValue($null, (Join-Path $TestDrive 'store-user'))
    $store.GetProperty('MachineRootOverride', $flags).SetValue($null, (Join-Path $TestDrive 'store-machine'))

    Set-Content "$work/probe.ps1" 'param($Tag, $Secret) Set-Content "$PSScriptRoot/ran-$Tag.txt" x; "read=$(Get-Content $Secret -ErrorAction Ignore)"'
    Set-Location $work
}

Describe 'What -MxcPolicy accepts' {
    BeforeEach { Set-Location $work; Remove-Item "$work/ran-*.txt" -ErrorAction Ignore }

    It 'takes <Form> on each launch cmdlet, and contains the program under it' -ForEach @(
        @{ Form = 'a policy object' }
        @{ Form = 'a registered name' }
        @{ Form = 'a path to MXC JSON' }
    ) {
        $value = switch ($Form) {
            'a policy object' { $policy }
            'a registered name' {
                $policy | Register-MxcPolicy -Name ContainedRegistered
                Join-Path $TestDrive store-user ContainedRegistered.mxc.json | Should -Exist
                'ContainedRegistered'
            }
            'a path to MXC JSON' { $file = Join-Path $TestDrive exported.mxc.json; $policy | Export-MxcPolicy $file; $file }
        }
        $probe = "$work/probe.ps1"
        Start-MxcProcess pwsh '-NoProfile', '-File', $probe, 'Process', $secret -MxcPolicy $value -Wait -RedirectStandardOutput "$work/out.txt"
        Get-Content "$work/out.txt" | Should -Be 'read='
        Invoke-MxcNative -MxcPolicy $value -- pwsh -NoProfile -File $probe Native $secret | Should -Be 'read='
        Invoke-MxcCommand -MxcPolicy $value { & $using:probe Command $using:secret } | Should -Be 'read='
        Start-MxcJob -MxcPolicy $value { & $using:probe Job $using:secret } | Receive-Job -Wait -AutoRemoveJob | Should -Be 'read='
        foreach ($tag in 'Process', 'Native', 'Command', 'Job') { "$work/ran-$tag.txt" | Should -Exist }
    }
}

Describe 'The working directory of a contained launch' {
    It '<Cmdlet> runs in the current location, or in a granted -WorkingDirectory from a location that is not' -ForEach @(
        @{ Cmdlet = 'Start-MxcProcess' }, @{ Cmdlet = 'Invoke-MxcNative' }, @{ Cmdlet = 'Invoke-MxcCommand' }, @{ Cmdlet = 'Start-MxcJob' }
    ) {
        $run = switch ($Cmdlet) {
            'Start-MxcProcess' {
                {
                    param($splat)
                    Start-MxcProcess pwsh '-NoProfile', '-Command', '"$PWD"' -MxcPolicy $policy -Wait -RedirectStandardOutput "$work/cwd.txt" @splat
                    Get-Content "$work/cwd.txt"
                }
            }
            'Invoke-MxcNative' { { param($splat) Invoke-MxcNative -MxcPolicy $policy @splat -- pwsh -NoProfile -Command '"$PWD"' } }
            'Invoke-MxcCommand' { { param($splat) Invoke-MxcCommand -MxcPolicy $policy { "$PWD" } @splat } }
            'Start-MxcJob' { { param($splat) Start-MxcJob -MxcPolicy $policy { "$PWD" } @splat | Receive-Job -Wait -AutoRemoveJob } }
        }
        Set-Location $sub
        & $run @{} | Should -Be $sub
        Set-Location $TestDrive
        & $run @{ WorkingDirectory = $sub } | Should -Be $sub
        $failure = $null
        try { $null = & $run @{} } catch { $failure = $_ }
        $failure.FullyQualifiedErrorId | Should -BeLike 'MxcWorkingDirectoryNotGranted,*'
        Set-Location $work
        $failure = $null
        try { $null = & $run @{ WorkingDirectory = "$TestDrive" } } catch { $failure = $_ }
        $failure.FullyQualifiedErrorId | Should -BeLike 'MxcWorkingDirectoryNotGranted,*'
    }
}

Describe '-MxcDenialVariable in a real container' {
    BeforeEach { Set-Location $work }

    It 'holds what <Cmdlet> was denied (Windows records denials)' -Skip:(-not $IsWindows) -ForEach @(
        @{ Cmdlet = 'Start-MxcProcess' }, @{ Cmdlet = 'Invoke-MxcNative' }, @{ Cmdlet = 'Invoke-MxcCommand' }, @{ Cmdlet = 'Start-MxcJob' }
    ) {
        $probe = "$work/probe.ps1"
        $denied = $null
        switch ($Cmdlet) {
            'Start-MxcProcess' {
                Start-MxcProcess pwsh '-NoProfile', '-File', $probe, 'D', $secret -MxcPolicy $policy -Wait -RedirectStandardOutput "$work/out.txt" `
                    -MxcDenialVariable denied
                $output = Get-Content "$work/out.txt"
            }
            'Invoke-MxcNative' { $output = Invoke-MxcNative -MxcPolicy $policy -MxcDenialVariable denied -- pwsh -NoProfile -File $probe D $secret }
            'Invoke-MxcCommand' { $output = Invoke-MxcCommand -MxcPolicy $policy { & $using:probe D $using:secret } -MxcDenialVariable denied }
            'Start-MxcJob' {
                $output = Start-MxcJob -MxcPolicy $policy { & $using:probe D $using:secret } -MxcDenialVariable denied |
                    Receive-Job -Wait -AutoRemoveJob
            }
        }
        $output | Should -Be 'read='
        $mine = @($denied | Where-Object Resource -eq $secret)
        $mine | Should -Not -BeNullOrEmpty
        $mine[0] | Should -BeOfType ([Microsoft.PowerShell.Mxc.MxcDenial])
    }
}

Describe 'The audit record of each launch' {
    # Enter-MxcSession's record is checked where a host can enter a session: ContainedSession.Tests.ps1.
    It 'records each launch with the hash of the policy it ran under' {
        Set-Location $work
        $service = [Microsoft.PowerShell.Mxc.MxcServices]::Get[Microsoft.PowerShell.Mxc.IMxcPolicyService]()
        $other = $policy | Add-MxcFileRule -ReadOnly (New-Item -ItemType Directory (Join-Path $TestDrive extra)).FullName
        $hash = $service.GetHash($policy)
        $otherHash = $service.GetHash($other)
        $otherHash | Should -Not -Be $hash

        $auditRecords.Clear()
        Start-MxcProcess pwsh '-NoProfile', '-Command', '"SECRET-ARGUMENT"' -MxcPolicy $policy -Wait -RedirectStandardOutput "$work/out.txt"
        $null = Invoke-MxcNative -MxcPolicy $policy -- pwsh -NoProfile -Command '"SECRET-ARGUMENT"'
        $null = Invoke-MxcCommand -MxcPolicy $policy { 1 }
        $null = Start-MxcJob -MxcPolicy $policy { 1 } | Receive-Job -Wait -AutoRemoveJob
        $expected = [Collections.Generic.List[string]]('Process', 'Native', 'Command', 'Job')
        if ($IsWindows) {
            $null = Invoke-MxcLearning -MxcPolicy $policy { 1 } -WarningAction SilentlyContinue
            $expected.Add('Learning')
        }
        $records = @($auditRecords.ToArray())
        $records.Count | Should -Be $expected.Count
        ($records -replace '^.*kind=(\w+).*$', '$1') | Should -Be $expected
        $program = [regex]::Escape([Microsoft.PowerShell.Mxc.MxcServices]::Get[Microsoft.PowerShell.Mxc.IMxcLauncher]().ResolveContainedPwsh())
        foreach ($record in $records) { $record | Should -Match " hash=$hash .* pid=\d+ executable=`"$program`"" }
        "$records" | Should -Not -Match 'SECRET-ARGUMENT'
        $null = Invoke-MxcNative -MxcPolicy $other -- pwsh -NoProfile -Command '1'
        @($auditRecords.ToArray())[-1] | Should -Match " hash=$otherHash "
    }
}

Describe 'Get-MxcContainer and Stop-MxcContainer on what the launch cmdlets start' {
    It 'lists a Start-MxcProcess and a Start-MxcJob container, and ends the whole tree of each' {
        Set-Location $work
        $tree = New-MxcPolicy -Name "Tree$([guid]::NewGuid().ToString('n').Substring(0, 8))" -ForPowerShell | Add-MxcFileRule -ReadWrite $work
        # On Linux the container has its own pid namespace, so a grandchild is found by its command line.
        $marker = "mxc-$([guid]::NewGuid().ToString('n'))"
        $hidden = $IsWindows ? '-WindowStyle Hidden' : ''
        Set-Content "$work/parent.ps1" "`$null = Start-Process '$pwshExe' -ArgumentList '-NoProfile', '-Command', 'Start-Sleep 300 # $marker-process' $hidden -PassThru; Start-Sleep 300"
        $find = { param($tag) @(Get-Process pwsh -ErrorAction Ignore | Where-Object { $_.CommandLine -match "$marker-$tag" }) }
        $waitFor = {
            param($tag, [bool] $present)
            $limit = [datetime]::Now.AddSeconds(30)
            while ([bool](& $find $tag) -ne $present -and [datetime]::Now -lt $limit) { Start-Sleep -Milliseconds 100 }
            [bool](& $find $tag) | Should -Be $present -Because "grandchild $tag"
        }
        $process = Start-MxcProcess pwsh '-NoProfile', '-File', "$work/parent.ps1" -MxcPolicy $tree -PassThru -RedirectStandardOutput "$work/tree.txt"
        $job = $null
        try {
            $job = Start-MxcJob -MxcPolicy $tree {
                $hidden = $IsWindows ? @{ WindowStyle = 'Hidden' } : @{}
                $null = Start-Process $using:pwshExe -ArgumentList '-NoProfile', '-Command', "Start-Sleep 300 # $using:marker-job" -PassThru @hidden
                Start-Sleep 300
            }
            & $waitFor 'process' $true
            & $waitFor 'job' $true

            $listed = @(Get-MxcContainer -PolicyName $tree.Name)
            $listed.Count | Should -Be 2
            $listed.Id | Should -Contain $process.Id

            Stop-MxcContainer -PolicyName $tree.Name
            & $waitFor 'process' $false
            & $waitFor 'job' $false
            # The handle finishes once the redirected output is written, which is a moment after the container is gone.
            $process.WaitForExit(30000) | Should -BeTrue
            $process.HasExited | Should -BeTrue
            $null = Wait-Job $job -Timeout 30
            $job.State | Should -BeIn 'Failed', 'Stopped', 'Completed'
            Get-MxcContainer -PolicyName $tree.Name -ErrorAction Ignore | Should -BeNullOrEmpty
        }
        finally {
            Get-MxcContainer -PolicyName $tree.Name -ErrorAction Ignore | Stop-MxcContainer
            if ($job) { Remove-Job $job -Force }
        }
    }
}
