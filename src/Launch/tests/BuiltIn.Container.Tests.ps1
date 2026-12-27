# -MxcPolicy on Start-Process, Start-Job and Invoke-Command, in real containers. CollectAudit.ps1, through RealSetup.ps1, keeps the audit records.
BeforeAll {
    . "$PSScriptRoot/RealSetup.ps1"
    $box = New-Sandbox $TestDrive
    $work = $box.Work
    $secret = $box.Secret
    $policy = $box.Policy
    Set-Location $work

    function New-Named([string] $Prefix) {
        New-MxcPolicy -Name "$Prefix$([guid]::NewGuid().ToString('n').Substring(0, 8))" -ForPowerShell | Add-MxcFileRule -ReadWrite $work
    }
    # Its parameter must not have the name of a variable that the block reads: the block sees this scope.
    function Get-Failure([scriptblock] $Attempt) {
        try { $null = & $Attempt } catch { return $_ }
    }
}

Describe 'Invoke-Command -MxcPolicy' {
    It 'runs in a contained pwsh, which cannot read what the policy does not grant' {
        $out = @(Invoke-Command -MxcPolicy $policy { $PID; Get-Content $using:secret -ErrorAction Ignore; 'end' })
        $out.Count | Should -Be 2
        $out[0] | Should -Not -Be $PID
        $out[1] | Should -Be 'end'
    }
    It 'takes $using:, -ArgumentList, pipeline input and -InputObject' {
        $v = 'used'
        Invoke-Command -MxcPolicy $policy { "$using:v $args" } -ArgumentList 1, 2 | Should -Be 'used 1 2'
        @(1, 2 | Invoke-Command -MxcPolicy $policy { $input | ForEach-Object { $_ * 10 } }) | Should -Be 10, 20
        Invoke-Command -MxcPolicy $policy -InputObject 7 { $input } | Should -Be 7
    }
    It 'keeps errors, $? and the variables of the streams, each once' {
        $ev = [Collections.ArrayList]@()
        $out = @(Invoke-Command -MxcPolicy $policy { Write-Error boom; Write-Warning careful; 'done' } -ErrorVariable +ev `
                -WarningVariable wv -OutVariable ov -ErrorAction SilentlyContinue 3>$null)
        $out | Should -Be 'done'
        $ov.Count | Should -Be 1
        $ev.Count | Should -Be 1
        "$($ev[0])" | Should -Be 'boom'
        $wv.Count | Should -Be 1
        $null = Invoke-Command -MxcPolicy $policy { Write-Error again } 2>$null
        $? | Should -BeFalse
    }
    It 'rethrows a terminating error' {
        "$(Get-Failure { Invoke-Command -MxcPolicy $policy { throw 'thrown' } })" | Should -Match 'thrown'
    }
    It 'leaves no session behind in Get-PSSession, and neither do the other commands that run one script' {
        $before = @(Get-PSSession).Count
        $null = Invoke-Command -MxcPolicy $policy { 1 }
        $null = Invoke-MxcCommand -MxcPolicy $policy { 1 }
        if ($IsWindows) { $null = Invoke-MxcLearning -MxcPolicy $policy { 1 } 6>$null }
        @(Get-PSSession).Count | Should -Be $before
    }
    It '-AsJob starts a contained job, with -JobName' {
        $job = Invoke-Command -MxcPolicy $policy -AsJob -JobName named { Get-Content $using:secret -ErrorAction Ignore; 'job' }
        try {
            $job.Name | Should -Be 'named'
            $job.PSJobTypeName | Should -Be 'MxcJob'
            @($job | Receive-Job -Wait) | Should -Be 'job'
        }
        finally { $job | Remove-Job -Force }
    }
    It 'stops at once, and ends the container' {
        $mine = New-Named Stop
        $shell = [powershell]::Create()
        try {
            $null = $shell.AddScript("Import-Module '$($env:MXC_TEST_MODULE.Replace("'", "''"))'").Invoke()
            $shell.Commands.Clear()
            $null = $shell.AddScript('param($p, $w) Set-Location $w; Invoke-Command -MxcPolicy $p { Set-Content started.txt x; Start-Sleep 300 }').
                AddArgument($mine).AddArgument($work)
            $run = $shell.BeginInvoke()
            $limit = [datetime]::Now.AddSeconds(60)
            while (-not (Test-Path "$work/started.txt") -and [datetime]::Now -lt $limit) { Start-Sleep -Milliseconds 100 }
            Test-Path "$work/started.txt" | Should -BeTrue
            $watch = [Diagnostics.Stopwatch]::StartNew()
            $shell.Stop()
            $watch.Elapsed.TotalSeconds | Should -BeLessThan 30
            $run.IsCompleted | Should -BeTrue
            $limit = [datetime]::Now.AddSeconds(30)
            while (@(Get-MxcContainer -PolicyName $mine.Name -ErrorAction Ignore) -and [datetime]::Now -lt $limit) { Start-Sleep -Milliseconds 100 }
            @(Get-MxcContainer -PolicyName $mine.Name -ErrorAction Ignore).Count | Should -Be 0
        }
        finally { $shell.Dispose() }
    }
}

Describe 'Start-Job -MxcPolicy' {
    It 'starts a contained job with -Name, $using: and -ArgumentList' {
        $v = 'used'
        $job = Start-Job -MxcPolicy $policy -Name mine { "$using:v $args"; Get-Content $using:secret -ErrorAction Ignore } -ArgumentList 3
        try {
            $job.Name | Should -Be 'mine'
            @($job | Receive-Job -Wait) | Should -Be 'used 3'
        }
        finally { $job | Remove-Job -Force }
    }
    It 'takes pipeline input' {
        @(1, 2 | Start-Job -MxcPolicy $policy { $input | ForEach-Object { $_ * 10 } } | Receive-Job -Wait -AutoRemoveJob) | Should -Be 10, 20
    }
}

Describe 'Start-Process -MxcPolicy' {
    It 'runs the program contained, and -Wait and -PassThru work' {
        Set-Content "$work/sp.ps1" "Set-Content '$work/sp.txt' `"[`$(Get-Content '$secret' -ErrorAction Ignore)]`"; exit 5"
        $handle = Start-Process pwsh -ArgumentList '-NoProfile', '-File', "$work/sp.ps1" -MxcPolicy $policy -Wait -PassThru
        $handle.GetType().Name | Should -Be 'MxcProcessHandle'
        $handle.ExitCode | Should -Be 5
        Get-Content "$work/sp.txt" | Should -Be '[]'
    }
    It 'joins the argument list as Start-Process does: <Name>' -ForEach @(
        @{ Name = 'an argument with a space is two'; List = 'a b', 'c' }
        @{ Name = 'quotes keep one together'; List = '"a b"', 'c' }
        @{ Name = 'one string holds them all'; List = , 'x "y z" w\"q' }
    ) {
        Set-Content "$work/args.ps1" 'ConvertTo-Json -Compress -InputObject @($args)'
        $all = @('-NoProfile', '-File', "`"$work/args.ps1`"") + $List
        Start-Process pwsh -ArgumentList $all -Wait -RedirectStandardOutput "$work/plain.txt"
        Start-Process pwsh -ArgumentList $all -Wait -RedirectStandardOutput "$work/held.txt" -MxcPolicy $policy
        Get-Content "$work/held.txt" | Should -BeExactly (Get-Content "$work/plain.txt")
    }
    It 'takes -Environment, -WorkingDirectory and redirected input' {
        $sub = (New-Item -ItemType Directory "$work/sub" -Force).FullName
        Set-Content "$work/in.txt" 'from the file'
        Set-Content "$work/env.ps1" '"$env:MXC_GIVEN|$($PWD.Path)|$($input)"'
        Start-Process pwsh -ArgumentList '-NoProfile', '-File', "$work/env.ps1" -MxcPolicy $policy -Wait -Environment @{ MXC_GIVEN = 'given' } `
            -WorkingDirectory $sub -RedirectStandardInput "$work/in.txt" -RedirectStandardOutput "$work/env.txt"
        Get-Content "$work/env.txt" | Should -Be "given|$sub|from the file"
    }
    It 'starts nothing under -WhatIf' {
        Start-Process pwsh -ArgumentList '-NoProfile', '-Command', "Set-Content '$work/whatif.txt' x" -MxcPolicy $policy -Wait -WhatIf
        Test-Path "$work/whatif.txt" | Should -BeFalse
    }
}

Describe 'Example 4 of the specification' {
    It 'starts a contained job whose denials -MxcDenialVariable holds (design D49; only Windows records denials)' -Skip:(-not $IsWindows) {
        $tools = New-Named BuildTools
        Set-Content "$work/build.ps1" "Get-Content '$secret' -ErrorAction Ignore; 'built'"
        $job = Start-Job -MxcPolicy $tools -MxcDenialVariable d { & "$using:work/build.ps1" }
        try { $job | Receive-Job -Wait | Should -Be 'built' }
        finally { $job | Remove-Job -Force }
        @($d | Group-Object ResourceType).Count | Should -BeGreaterThan 0
    }
}
