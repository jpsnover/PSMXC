BeforeAll {
    . "$PSScriptRoot/TestSetup.ps1"
    $work = (New-Item -ItemType Directory (Join-Path $TestDrive work)).FullName
    $policy = New-TestPolicy $work
    $pwshExe = $mxc.Launcher.Pwsh
    # Writes each argument the process received after the "--marker" one, as base64 behind a ">", on its own line.
    # The raw command line is read: pwsh -File itself reinterprets some arguments before they reach $args.
    Set-Content "$work/args.ps1" '$all = [Environment]::GetCommandLineArgs(); $all[([Array]::IndexOf($all, "--marker") + 1)..($all.Count - 1)] | ForEach-Object { ">" + [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($_)) }'
    function Get-ChildArgument([string[]] $Argument) {
        $out = Join-Path $work "$([guid]::NewGuid().ToString('n')).txt"
        Start-MxcProcess pwsh -ArgumentList (@('-NoProfile', '-File', "$work/args.ps1", '--marker') + $Argument) -MxcPolicy $policy `
            -WorkingDirectory $work -RedirectStandardOutput $out -Wait
        Get-Content $out | ForEach-Object { [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($_.Substring(1))) }
    }
}

Describe 'Start-MxcProcess' {
    BeforeEach { Set-Location $work }

    It 'passes each element of -ArgumentList as exactly one argument, however hostile' {
        $hostile = 'a b', 'q"uote', "single'quote", 'back\slash\', 'trail \', '\"', '%PATH%', '$HOME', '$(whoami)', '`id`',
            '; echo INJECTED', '& echo INJECTED', '| more', '> out.txt', '*', '~', "tab`there", "line`nbreak", 'ünï©ode', '', '--%', '^&'
        $received = @(Get-ChildArgument $hostile)
        $received.Count | Should -Be $hostile.Count
        for ($i = 0; $i -lt $hostile.Count; $i++) { $received[$i] | Should -BeExactly $hostile[$i] }
    }

    It 'preserves exit code <_>' -ForEach 0, 7, 255 {
        $p = Start-MxcProcess pwsh '-NoProfile', '-Command', "exit $_" -MxcPolicy $policy -Wait -PassThru
        $p.HasExited | Should -BeTrue
        $p.ExitCode | Should -Be $_
        $p.PolicyName | Should -Be 'TestPolicy'
        $p.PolicyHash | Should -Be $mxc.Policies.GetHash($policy)
    }

    It 'returns before the process ends without -Wait, and the handle can kill it' {
        $p = Start-MxcProcess pwsh '-NoProfile', '-Command', 'Start-Sleep 60' -MxcPolicy $policy -PassThru
        $p.HasExited | Should -BeFalse
        $p.ExitCode | Should -BeNullOrEmpty
        $p.Id | Should -BeGreaterThan 0
        $p.Kill()
        $p.WaitForExit(30000) | Should -BeTrue
        $mxc.Launcher.Processes[-1].Disposed | Should -BeTrue
    }

    It 'attaches to the console when nothing is redirected, with or without -NoNewWindow' {
        Start-MxcProcess pwsh '-NoProfile', '-Command', '' -MxcPolicy $policy -Wait -NoNewWindow
        $mxc.Launcher.Requests[-1].InheritConsole | Should -BeTrue
        Start-MxcProcess pwsh '-NoProfile', '-Command', '' -MxcPolicy $policy -Wait
        $mxc.Launcher.Requests[-1].InheritConsole | Should -BeTrue
    }

    It 'redirects standard input, output and error to files' {
        Set-Content "$work/in.txt" 'from-input'
        Set-Content "$work/io.ps1" '"out:$([Console]::In.ReadLine())"; [Console]::Error.WriteLine("err-line")'
        Start-MxcProcess pwsh '-NoProfile', '-File', "$work/io.ps1" -MxcPolicy $policy -Wait `
            -RedirectStandardInput in.txt -RedirectStandardOutput o.txt -RedirectStandardError e.txt
        Get-Content "$work/o.txt" | Should -Be 'out:from-input'
        Get-Content "$work/e.txt" | Should -Be 'err-line'
        $mxc.Launcher.Requests[-1].InheritConsole | Should -BeFalse
    }

    It 'finishes writing redirected output without -Wait' {
        $p = Start-MxcProcess pwsh '-NoProfile', '-Command', "'late'" -MxcPolicy $policy -RedirectStandardOutput late.txt -PassThru
        $p.WaitForExit()
        Get-Content "$work/late.txt" | Should -Be 'late'
    }

    It 'refuses the same file for two redirections' {
        $e = Get-TerminatingError { Start-MxcProcess pwsh -MxcPolicy $policy -RedirectStandardOutput a.txt -RedirectStandardError a.txt }
        $e.FullyQualifiedErrorId | Should -BeLike 'MxcDuplicateRedirect,*'
    }

    It 'refuses to redirect through a link the container could have created' {
        # Beside the granted folder, not above it: a link to a parent would make TestDrive cleanup recurse forever.
        $target = New-Item -ItemType File (Join-Path $TestDrive 'outside/host-file.txt') -Force
        # A junction needs no privilege on Windows; a symlink is the Unix equivalent.
        $type = $IsWindows ? 'Junction' : 'SymbolicLink'
        $null = New-Item -ItemType $type "$work/hop" -Target $target.DirectoryName
        try {
            $started = $mxc.Launcher.Requests.Count
            foreach ($parameter in 'RedirectStandardOutput', 'RedirectStandardError', 'RedirectStandardInput') {
                $splat = @{ $parameter = "$work/hop/host-file.txt" }
                $e = Get-TerminatingError { Start-MxcProcess pwsh -MxcPolicy $policy @splat }
                $e.FullyQualifiedErrorId | Should -BeLike 'MxcRedirectThroughLink,*'
            }
            $mxc.Launcher.Requests.Count | Should -Be $started
        }
        finally { (Get-Item "$work/hop" -Force).Delete() }
    }

    It 'runs in the current location, or in -WorkingDirectory' {
        $sub = (New-Item -ItemType Directory "$work/sub" -Force).FullName
        Start-MxcProcess pwsh '-NoProfile', '-Command', '' -MxcPolicy $policy -Wait
        $mxc.Launcher.Requests[-1].Process.WorkingDirectory | Should -Be $work
        Start-MxcProcess pwsh '-NoProfile', '-Command', '' -MxcPolicy $policy -Wait -WorkingDirectory sub
        $mxc.Launcher.Requests[-1].Process.WorkingDirectory | Should -Be $sub
    }

    It 'fails before launch from an ungranted location, naming the policy' {
        Set-Location $TestDrive
        $started = $mxc.Launcher.Requests.Count
        $e = Get-TerminatingError { Start-MxcProcess pwsh -MxcPolicy $policy }
        $e.FullyQualifiedErrorId | Should -BeLike 'MxcWorkingDirectoryNotGranted,*'
        $e.TargetObject.Name | Should -Be 'TestPolicy'
        $mxc.Launcher.Requests.Count | Should -Be $started
        # A granted -WorkingDirectory makes the same launch valid.
        Start-MxcProcess pwsh '-NoProfile', '-Command', '' -MxcPolicy $policy -Wait -WorkingDirectory $work
        $mxc.Launcher.Requests.Count | Should -Be ($started + 1)
    }

    It 'fails for a working directory that is <Name>, naming the policy' -ForEach @(
        @{ Name = 'ungranted'; Directory = { $TestDrive }; Id = 'MxcWorkingDirectoryNotGranted'; Field = 'filesystem.' }
        @{ Name = 'missing'; Directory = { "$work/nope" }; Id = 'MxcWorkingDirectoryNotFound'; Field = 'process.cwd' }
        @{ Name = 'not in the file system'; Directory = { 'Env:' }; Id = 'MxcNotAFileSystemPath'; Field = '-WorkingDirectory' }
    ) {
        $e = Get-TerminatingError { Start-MxcProcess pwsh -MxcPolicy $policy -WorkingDirectory (& $Directory) }
        $e.FullyQualifiedErrorId | Should -BeLike "$Id,*"
        $e.TargetObject.Name | Should -Be 'TestPolicy'
        $e.Exception.Message | Should -Match ([regex]::Escape($Field))
    }

    It 'fails from a location outside the file system' {
        Set-Location Env:
        $e = Get-TerminatingError { Start-MxcProcess pwsh -MxcPolicy $policy }
        $e.FullyQualifiedErrorId | Should -BeLike 'MxcWorkingDirectoryNotFileSystem,*'
    }

    It 'never passes a *TOKEN* variable to the child' {
        $env:MXC_TEST_TOKEN_X = 'host-secret'
        $env:MXC_TEST_PLAIN = 'visible'
        try {
            Start-MxcProcess pwsh '-NoProfile', '-Command', '"[$env:MXC_TEST_TOKEN_X][$env:MY_TOKEN][$env:MXC_TEST_PLAIN]"' `
                -MxcPolicy $policy -Wait -RedirectStandardOutput env.txt -Environment @{ MY_TOKEN = 'explicit-secret' } `
                -WarningVariable warnings -WarningAction SilentlyContinue
        }
        finally { Remove-Item Env:MXC_TEST_TOKEN_X, Env:MXC_TEST_PLAIN }
        Get-Content "$work/env.txt" | Should -Be '[][][visible]'
        $sent = $mxc.Launcher.Requests[-1].Process.Environment
        $sent.Keys | Where-Object { $_ -like '*TOKEN*' } | Should -BeNullOrEmpty
        $sent.Values | Should -Not -Contain 'host-secret'
        "$warnings" | Should -Match 'MY_TOKEN'
    }

    It 'adds, overrides and removes variables with -Environment' {
        $env:MXC_TEST_GONE = 'x'
        try {
            Start-MxcProcess pwsh '-NoProfile', '-Command', '"[$env:MXC_TEST_ADDED][$env:MXC_TEST_GONE]"' -MxcPolicy $policy `
                -Wait -RedirectStandardOutput env2.txt -Environment @{ MXC_TEST_ADDED = 5; MXC_TEST_GONE = $null }
        }
        finally { Remove-Item Env:MXC_TEST_GONE }
        Get-Content "$work/env2.txt" | Should -Be '[5][]'
    }

    It 'rejects an environment variable name containing "="' {
        $e = Get-TerminatingError { Start-MxcProcess pwsh -MxcPolicy $policy -Environment @{ 'A=B' = 1 } }
        $e.FullyQualifiedErrorId | Should -BeLike 'MxcInvalidEnvironmentName,*'
    }

    It 'rejects -<_>, which bypasses the MXC launch path' -ForEach 'Verb', 'Credential' {
        $splat = @{ $_ = 'runas' }
        $started = $mxc.Launcher.Requests.Count
        $e = Get-TerminatingError { Start-MxcProcess pwsh -MxcPolicy $policy @splat }
        $e.FullyQualifiedErrorId | Should -BeLike 'MxcUnsupportedParameter,*'
        $mxc.Launcher.Requests.Count | Should -Be $started
    }

    It 'turns a refused launch into a terminating error with the policy as target and the field named' {
        $mxc.Launcher.Refusal = [Microsoft.PowerShell.Mxc.MxcException]::new('MxcRefused', 'MXC refused the request.', 'network.egress', $null, $null)
        try { $e = Get-TerminatingError { Start-MxcProcess pwsh -MxcPolicy $policy } }
        finally { $mxc.Launcher.Refusal = $null }
        $e.FullyQualifiedErrorId | Should -BeLike 'MxcRefused,*'
        $e.TargetObject.Name | Should -Be 'TestPolicy'
        "$($e.ErrorDetails.Message)" | Should -Match 'network\.egress'
    }

    It 'resolves a registered policy name, and fails for an unknown one' {
        $mxc.Policies.Named['BuildTools'] = $policy
        Start-MxcProcess pwsh '-NoProfile', '-Command', '' -MxcPolicy BuildTools -Wait
        $mxc.Launcher.Requests[-1].Policy | Should -Be $policy
        (Get-TerminatingError { Start-MxcProcess pwsh -MxcPolicy Nope }).FullyQualifiedErrorId | Should -BeLike 'MxcPolicyNotFound,*'
    }

    It 'passes -AllowUnenforced to the launcher, and only when asked' {
        Start-MxcProcess pwsh '-NoProfile', '-Command', '' -MxcPolicy $policy -Wait
        $mxc.Launcher.Requests[-1].AllowUnenforced | Should -BeFalse
        Start-MxcProcess pwsh '-NoProfile', '-Command', '' -MxcPolicy $policy -Wait -AllowUnenforced
        $mxc.Launcher.Requests[-1].AllowUnenforced | Should -BeTrue
        $mxc.Launcher.Requests[-1].Permissive | Should -BeFalse
    }

    It 'fails before launch for a program that <Name>' -ForEach @(
        @{ Name = 'is not on the PATH'; FilePath = 'mxc-no-such-program' }
        @{ Name = 'does not exist at its path'; FilePath = './missing/tool' }
    ) {
        $started = $mxc.Launcher.Requests.Count
        $e = Get-TerminatingError { Start-MxcProcess $FilePath -MxcPolicy $policy }
        $e.FullyQualifiedErrorId | Should -BeLike 'MxcCommandNotFound,*'
        $e.TargetObject.Name | Should -Be 'TestPolicy'
        $e.Exception.Message | Should -Match 'process\.commandLine'
        $mxc.Launcher.Requests.Count | Should -Be $started
    }

    It 'fails before launch for a file without execute permission (Unix file modes)' -Skip:$IsWindows {
        Set-Content "$work/noexec" '#!/bin/sh'
        $e = Get-TerminatingError { Start-MxcProcess ./noexec -MxcPolicy $policy }
        $e.FullyQualifiedErrorId | Should -BeLike 'MxcCommandNotFound,*'
    }

    It 'does not start pwsh when the policy disables UI, and never loosens the policy (UI is enforced on Windows and macOS)' -Skip:$IsLinux {
        $locked = New-TestPolicy $work -Name Locked
        $locked.UiDisable = $true
        $started = $mxc.Launcher.Requests.Count
        foreach ($file in 'pwsh', $pwshExe) {
            $e = Get-TerminatingError { Start-MxcProcess $file -MxcPolicy $locked }
            $e.FullyQualifiedErrorId | Should -BeLike 'MxcUiDisabledBlocksPwsh,*'
            $e.ErrorDetails.Message ?? $e.Exception.Message | Should -Match 'ui\.disable'
        }
        $mxc.Launcher.Requests.Count | Should -Be $started
        $locked.UiDisable | Should -BeTrue
    }

    It 'starts nothing with -WhatIf' {
        $started = $mxc.Launcher.Requests.Count
        Start-MxcProcess pwsh -MxcPolicy $policy -RedirectStandardOutput whatif.txt -WhatIf
        $mxc.Launcher.Requests.Count | Should -Be $started
        "$work/whatif.txt" | Should -Not -Exist
    }

    It 'stops a waited-for process when the pipeline is stopped' {
        $shell = [powershell]::Create()
        $null = $shell.AddScript('param($policy, $work) Set-Location $work; Start-MxcProcess pwsh ''-NoProfile'', ''-Command'', ''Start-Sleep 60'' -MxcPolicy $policy -Wait').
            AddArgument($policy).AddArgument($work)
        $count = $mxc.Launcher.Processes.Count
        $running = $shell.BeginInvoke()
        while ($mxc.Launcher.Processes.Count -eq $count -and -not $running.IsCompleted) { Start-Sleep -Milliseconds 50 }
        Start-Sleep -Milliseconds 200
        $shell.Stop()
        $mxc.Launcher.Processes[-1].Process.WaitForExit(30000) | Should -BeTrue
        $shell.Dispose()
    }
}

Describe 'Start-MxcProcess -MxcDenialVariable' {
    BeforeAll { Set-Location $work }

    It 'needs -Wait or -PassThru, so that an empty list cannot be mistaken for "nothing denied"' {
        $started = $mxc.Launcher.Requests.Count
        $e = Get-TerminatingError { Start-MxcProcess pwsh -MxcPolicy $policy -MxcDenialVariable d }
        $e.FullyQualifiedErrorId | Should -BeLike 'MxcDenialVariableNeedsWait,*'
        $mxc.Launcher.Requests.Count | Should -Be $started
    }

    It 'fills the variable with MxcDenial objects, outside what the container can write (Windows records denials)' -Skip:(-not $IsWindows) {
        $mxc.Launcher.Denials.Add((New-TestDenial 'C:\secret.txt'))
        try { Start-MxcProcess pwsh '-NoProfile', '-Command', '' -MxcPolicy $policy -Wait -MxcDenialVariable denied }
        finally { $mxc.Launcher.Denials.Clear() }
        $denied.Count | Should -Be 1
        $denied[0] | Should -BeOfType ([Microsoft.PowerShell.Mxc.MxcDenial])
        $denied[0].Resource | Should -Be 'C:\secret.txt'
        $path = $mxc.Launcher.Requests[-1].DenialsPath
        $path | Should -Not -BeNullOrEmpty
        $mxc.Policies.IsPathGranted($policy, $path, $true) | Should -BeFalse
        Split-Path $path | Should -Not -Exist
    }

    It 'appends with +name (Windows records denials)' -Skip:(-not $IsWindows) {
        $mxc.Launcher.Denials.Add((New-TestDenial 'one'))
        try {
            Start-MxcProcess pwsh '-NoProfile', '-Command', '' -MxcPolicy $policy -Wait -MxcDenialVariable all
            Start-MxcProcess pwsh '-NoProfile', '-Command', '' -MxcPolicy $policy -Wait -MxcDenialVariable +all
        }
        finally { $mxc.Launcher.Denials.Clear() }
        $all.Count | Should -Be 2
    }

    It 'fails closed when the policy lets the container write every place denials could go (Windows records denials)' -Skip:(-not $IsWindows) {
        $wide = New-TestPolicy $work
        $wide.ReadWritePaths.Add($env:LOCALAPPDATA); $wide.ReadWritePaths.Add([IO.Path]::GetTempPath())
        $started = $mxc.Launcher.Requests.Count
        $e = Get-TerminatingError { Start-MxcProcess pwsh -MxcPolicy $wide -MxcDenialVariable d -Wait }
        $e.FullyQualifiedErrorId | Should -BeLike 'MxcDenialPathWritable,*'
        $mxc.Launcher.Requests.Count | Should -Be $started
    }

    It 'is unavailable where MXC records no denials (not Windows)' -Skip:$IsWindows {
        $started = $mxc.Launcher.Requests.Count
        $e = Get-TerminatingError { Start-MxcProcess pwsh -MxcPolicy $policy -MxcDenialVariable d -Wait }
        $e.FullyQualifiedErrorId | Should -BeLike 'MxcDenialCaptureUnavailable,*'
        $mxc.Launcher.Requests.Count | Should -Be $started
    }
}
