BeforeAll {
    . "$PSScriptRoot/TestSetup.ps1"
    $work = (New-Item -ItemType Directory (Join-Path $TestDrive work)).FullName
    $policy = New-TestPolicy $work
    Set-Location $work
}

Describe 'Invoke-MxcCommand' {
    BeforeEach { Set-Location $work }

    It 'runs the script block in a contained pwsh server, in the current location' {
        $r = Invoke-MxcCommand -MxcPolicy $policy { [pscustomobject]@{ Id = $PID; Location = "$PWD" } }
        $r.Id | Should -Not -Be $PID
        $r.Location | Should -Be $work
        $request = $mxc.Remoting.Requests[-1]
        $request.Process.CommandLine | Should -Match 'pwsh'
        $request.Process.CommandLine | Should -Match '-s'
        $request.InheritConsole | Should -BeFalse
        $mxc.Remoting.Processes[-1].Process.HasExited | Should -BeTrue
    }

    It 'resolves $using: from the caller''s scope, a function and a module' {
        $pattern = 'TODO'
        Invoke-MxcCommand -MxcPolicy $policy { "$using:pattern" } | Should -Be 'TODO'
        function Test-Using { $local = @{ Key = 'fn-value' }; Invoke-MxcCommand -MxcPolicy $policy { $using:local.Key } }
        Test-Using | Should -Be 'fn-value'
        $module = New-Module { function Test-ModuleUsing($p) { $inner = 'module-value'; Invoke-MxcCommand -MxcPolicy $p { $using:inner } } }
        & $module { Test-ModuleUsing $args[0] } $policy | Should -Be 'module-value'
    }

    It 'passes -ArgumentList and pipeline input' {
        Invoke-MxcCommand -MxcPolicy $policy { param($a, $b) "$a-$b" } -ArgumentList 'x', 'y' | Should -Be 'x-y'
        1, 2, 3 | Invoke-MxcCommand -MxcPolicy $policy { $input | ForEach-Object { $_ * 10 } } | Should -Be 10, 20, 30
    }

    It 'streams output before the script block ends' {
        $sw = [Diagnostics.Stopwatch]::StartNew()
        $arrived = Invoke-MxcCommand -MxcPolicy $policy { 'first'; Start-Sleep 4; 'second' } |
            ForEach-Object { [pscustomobject]@{ Value = $_; At = $sw.Elapsed.TotalSeconds } }
        ($arrived[1].At - $arrived[0].At) | Should -BeGreaterThan 3
    }

    It 'stops the container when the pipeline stops early' {
        $first = Invoke-MxcCommand -MxcPolicy $policy { 'first'; Start-Sleep 3; 'second' } | Select-Object -First 1
        $first | Should -Be 'first'
        $mxc.Remoting.Processes[-1].Process.WaitForExit(20000) | Should -BeTrue
    }

    It 'brings back errors and warnings, honouring -ErrorAction' {
        $r = Invoke-MxcCommand -MxcPolicy $policy { Write-Error 'contained-error'; Write-Warning 'contained-warning'; 'done' } `
            -ErrorVariable errors -ErrorAction SilentlyContinue -WarningVariable warnings -WarningAction SilentlyContinue
        $r | Should -Be 'done'
        "$errors" | Should -Match 'contained-error'
        $e = Get-TerminatingError { Invoke-MxcCommand -MxcPolicy $policy { Write-Error 'stop-me' } -ErrorAction Stop }
        "$e" | Should -Match 'stop-me'
    }

    It 'rethrows a terminating error and ends the container' {
        $e = Get-TerminatingError { Invoke-MxcCommand -MxcPolicy $policy { throw 'boom' } }
        "$e" | Should -Match 'boom'
        $mxc.Remoting.Processes[-1].Process.WaitForExit(20000) | Should -BeTrue
    }

    It 'sends the filtered environment' {
        $env:MXC_COMMAND_TOKEN = 'nope'
        $env:MXC_COMMAND_PLAIN = 'yes'
        try { $r = Invoke-MxcCommand -MxcPolicy $policy { "[$env:MXC_COMMAND_TOKEN][$env:MXC_COMMAND_PLAIN]" } }
        finally { Remove-Item Env:MXC_COMMAND_TOKEN, Env:MXC_COMMAND_PLAIN }
        $r | Should -Be '[][yes]'
    }

    It 'applies the policy''s language mode' {
        $clm = $policy.Clone()
        $clm.Sidecar.LanguageMode = 'ConstrainedLanguage'
        Invoke-MxcCommand -MxcPolicy $clm { "$($ExecutionContext.SessionState.LanguageMode)" } | Should -Be 'ConstrainedLanguage'
    }

    It 'fails before launch from an ungranted location' {
        Set-Location $TestDrive
        $started = $mxc.Remoting.Requests.Count
        $e = Get-TerminatingError { Invoke-MxcCommand -MxcPolicy $policy { 1 } }
        $e.FullyQualifiedErrorId | Should -BeLike 'MxcWorkingDirectoryNotGranted,*'
        $mxc.Remoting.Requests.Count | Should -Be $started
    }

    It 'turns a refused launch into a terminating error naming the policy and field' {
        $mxc.Remoting.Refusal = [Microsoft.PowerShell.Mxc.MxcException]::new('MxcPolicyRejected', 'MXC refused.', 'filesystem.deniedPaths', $null, $null)
        try { $e = Get-TerminatingError { Invoke-MxcCommand -MxcPolicy $policy { 1 } } }
        finally { $mxc.Remoting.Refusal = $null }
        $e.FullyQualifiedErrorId | Should -BeLike 'MxcPolicyRejected,*'
        $e.TargetObject.Name | Should -Be 'TestPolicy'
        $e.ErrorDetails.Message | Should -Match 'filesystem\.deniedPaths'
    }

    It 'fills -MxcDenialVariable (Windows records denials)' -Skip:(-not $IsWindows) {
        $mxc.Remoting.Denials.Add((New-TestDenial 'C:\data\in.txt'))
        try { $null = Invoke-MxcCommand -MxcPolicy $policy { 1 } -MxcDenialVariable d }
        finally { $mxc.Remoting.Denials.Clear() }
        $d.Resource | Should -Be 'C:\data\in.txt'
        $mxc.Remoting.Requests[-1].Permissive | Should -BeFalse
    }
}

Describe 'Enter-MxcSession' {
    BeforeAll {
        # A real console host with its input piped: what is typed after Enter-MxcSession runs in the entered session.
        # The host here is the test double, so this covers the cmdlet; Runtime's host is covered in a real container.
        function Invoke-Console([string[]] $Line) {
            $setup = Join-Path $work 'setup.ps1'
            Set-Content $setup @"
`$env:MXC_TEST_MODULE = '$env:MXC_TEST_MODULE'
. '$PSScriptRoot/TestSetup.ps1'
Set-Location '$work'
`$policy = New-TestPolicy '$work'
"@
            $all = @(". '$setup'") + $Line
            Invoke-TypedHost $mxc.Launcher.Pwsh $all
        }
    }

    It 'enters an interactive contained session, and exit returns and ends it' {
        $out = Invoke-Console 'Enter-MxcSession $policy', '"inside=$([bool]$mxc) at=$PWD"', 'exit', 'Start-Sleep 1',
            '"back=$([bool]$mxc)"',  'Start-Sleep 1',
            '"ended=$($mxc.Remoting.Processes[0].Process.HasExited) state=$($mxc.Remoting.Runspaces[0].RunspaceStateInfo.State)"'
        # $mxc exists only in the host, so it shows which side ran each line.
        $out | Should -Match ([regex]::Escape("inside=False at=$work"))
        $out | Should -Match 'back=True'
        $out | Should -Match 'ended=True state=Closed'
    }

    Context 'when the session cannot be prepared' {
        # A read-only Exit-PSSession stands in for any reason the one Windows needs cannot be defined.
        BeforeEach {
            Set-Location $work
            $mxc.Remoting.Arrange = 'Set-Item function:global:Exit-PSSession -Value { } -Options ReadOnly'
        }
        AfterEach { $mxc.Remoting.Arrange = $null }

        It 'fails and ends the container' {
            $null = Invoke-MxcCommand -MxcPolicy $policy { 1 }
            $setup = [Microsoft.PowerShell.Mxc.EnterMxcSessionCommand].GetField('ExitFunction', 'NonPublic,Static').GetRawConstantValue()
            $type = [Microsoft.PowerShell.Mxc.EnterMxcSessionCommand].Assembly.GetType('Microsoft.PowerShell.Mxc.MxcContainedRunspace', $true)
            $arguments = [object[]]@($mxc.Remoting.Requests[-1], $Host, $null, [Threading.CancellationToken]::None, $setup)
            $failure = (Get-TerminatingError { $type.GetMethod('Open').Invoke($null, $arguments) }).Exception
            while ($failure -and $failure -isnot [Microsoft.PowerShell.Mxc.MxcException]) { $failure = $failure.InnerException }
            $failure.ErrorId | Should -Be 'MxcSessionSetupFailed'
            $failure.Policy.Name | Should -Be $policy.Name
            $mxc.Remoting.Processes[-1].Process.HasExited | Should -BeTrue
        }

        It 'is not entered (only Windows prepares an entered session)' -Skip:(-not $IsWindows) {
            $e = Get-TerminatingError { Enter-MxcSession $policy }
            $e.FullyQualifiedErrorId | Should -BeLike 'MxcSessionSetupFailed,*'
            $e.TargetObject.Name | Should -Be $policy.Name
            $mxc.Remoting.Processes[-1].Process.HasExited | Should -BeTrue
        }
    }

    It 'fails before launch from an ungranted location' {
        Set-Location $TestDrive
        $e = Get-TerminatingError { Enter-MxcSession $policy }
        $e.FullyQualifiedErrorId | Should -BeLike 'MxcWorkingDirectoryNotGranted,*'
    }

    It 'fails in a host without interactive sessions, without starting a container' {
        Set-Location $work
        $started = $mxc.Remoting.Requests.Count
        $shell = [powershell]::Create()
        try {
            $null = $shell.AddScript('param($policy, $work) Set-Location $work; Enter-MxcSession $policy').AddArgument($policy).AddArgument($work)
            try { $shell.Invoke() } catch { $failure = $_ }
            "$failure $($shell.Streams.Error)" | Should -Match 'interactive|session'
        }
        finally { $shell.Dispose() }
        $mxc.Remoting.Processes | Where-Object { -not $_.Process.HasExited } | Should -BeNullOrEmpty
    }
}
