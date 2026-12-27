BeforeAll {
    . "$PSScriptRoot/RealSetup.ps1"
    $box = New-Sandbox $TestDrive
    $work = $box.Work
    $policy = $box.Policy
    $hostile = 'a b', 'q"uote', "single'quote", 'back\slash\', 'trail \', '\"', '%PATH%', '$HOME', '$(whoami)', '`id`',
        '; echo INJECTED', '& echo INJECTED', '| more', '> redirected.txt', '*', '~', "tab`there", "line`nbreak", 'ünï©ode', '', '--%', '^&'
    Set-Content "$work/args.ps1" '$all = [Environment]::GetCommandLineArgs(); $all[([Array]::IndexOf($all, "--marker") + 1)..($all.Count - 1)] | ForEach-Object { ">" + [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($_)) }'
    function ConvertFrom-Line([string[]] $Line) { $Line | ForEach-Object { [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($_.Substring(1))) } }
    Set-Location $work
}

Describe 'Start-MxcProcess in a real container' {
    BeforeEach { Set-Location $work }

    It 'delivers hostile arguments exactly, and none of them runs' {
        Start-MxcProcess pwsh -ArgumentList (@('-NoProfile', '-File', "$work/args.ps1", '--marker') + $hostile) -MxcPolicy $policy `
            -Wait -RedirectStandardOutput out.txt -RedirectStandardError err.txt
        $received = @(ConvertFrom-Line (Get-Content out.txt))
        $received.Count | Should -Be $hostile.Count -Because (Get-Content -Raw err.txt)
        for ($i = 0; $i -lt $hostile.Count; $i++) { $received[$i] | Should -BeExactly $hostile[$i] }
        "$work/redirected.txt" | Should -Not -Exist
    }

    It 'preserves the exit code' {
        (Start-MxcProcess pwsh '-NoProfile', '-Command', 'exit 7' -MxcPolicy $policy -Wait -PassThru).ExitCode | Should -Be 7
    }

    It 'contains the process: no read outside the grants, no network' {
        Set-Content probe.ps1 @"
Get-Content '$($box.Secret)' -ErrorAction Ignore
try { `$null = [Net.Sockets.TcpClient]::new('1.1.1.1', 443); 'NET-OPEN' } catch { 'net-denied' }
"@
        Start-MxcProcess pwsh '-NoProfile', '-File', "$work/probe.ps1" -MxcPolicy $policy -Wait -RedirectStandardOutput out.txt
        $out = Get-Content -Raw out.txt
        $out | Should -Match 'net-denied'
        $out | Should -Not -Match 'TOPSECRET'
    }

    It 'never lets a *TOKEN* variable reach the child' {
        $env:MXC_REAL_TOKEN = 'host-secret'
        try {
            Start-MxcProcess pwsh '-NoProfile', '-Command', 'Get-ChildItem Env: | ForEach-Object { "$($_.Name)=$($_.Value)" }' `
                -MxcPolicy $policy -Wait -RedirectStandardOutput env.txt -Environment @{ OTHER_TOKEN = 'explicit-secret'; PLAIN_ONE = 'here' } `
                -WarningAction SilentlyContinue
        }
        finally { Remove-Item Env:MXC_REAL_TOKEN }
        $block = Get-Content -Raw env.txt
        $block | Should -Match 'PLAIN_ONE=here'
        $block | Should -Not -Match 'host-secret|explicit-secret|_TOKEN'
    }

    It 'gives the child the filtered block only: a removed variable does not come back from a default environment' {
        # With process.inheritDefaultEnv on, MXC adds this variable back whatever the block says.
        $name = $IsWindows ? 'COMPUTERNAME' : 'TERM'
        Start-MxcProcess pwsh '-NoProfile', '-Command', "`"value=`$env:$name`"" -MxcPolicy $policy -Wait -RedirectStandardOutput value.txt `
            -Environment @{ $name = $null }
        Get-Content value.txt | Should -Be 'value='
    }

    It 'takes -Wait, -PassThru, -RedirectStandard*, -WorkingDirectory, -Environment and -NoNewWindow' {
        $sub = (New-Item -ItemType Directory (Join-Path $work all) -Force).FullName
        Set-Content "$work/all.ps1" '"in=$([Console]::In.ReadLine())"; "at=$PWD"; "env=$env:MXC_EXTRA"; [Console]::Error.WriteLine("to-error"); exit 5'
        Set-Content in.txt 'from-input'
        $p = Start-MxcProcess pwsh '-NoProfile', '-File', "$work/all.ps1" -MxcPolicy $policy -Wait -PassThru -NoNewWindow `
            -RedirectStandardInput in.txt -RedirectStandardOutput o.txt -RedirectStandardError e.txt `
            -WorkingDirectory $sub -Environment @{ MXC_EXTRA = 'extra' }
        $p.HasExited | Should -BeTrue
        $p.ExitCode | Should -Be 5
        Get-Content o.txt | Should -Be 'in=from-input', "at=$sub", 'env=extra'
        Get-Content e.txt | Should -Be 'to-error'
        # Nothing redirected: the program shares this console.
        Start-MxcProcess pwsh '-NoProfile', '-Command', "Set-Content '$work/console.txt' x" -MxcPolicy $policy -Wait -NoNewWindow
        "$work/console.txt" | Should -Exist
    }

    It 'fails before launch from a location the policy does not grant' {
        Set-Location $TestDrive
        $failure = $null
        try { Start-MxcProcess pwsh -MxcPolicy $policy } catch { $failure = $_ }
        $failure.FullyQualifiedErrorId | Should -BeLike 'MxcWorkingDirectoryNotGranted,*'
    }

    It 'runs a batch file with arguments cmd.exe cannot turn into commands (batch files exist only on Windows)' -Skip:(-not $IsWindows) {
        # %~1 strips the quotes; delayed expansion then prints the value without cmd parsing it again.
        Set-Content tool.cmd "@echo off`r`nsetlocal`r`n:next`r`nif `"%~1`"==`"`" exit /b 5`r`nset `"a=%~1`"`r`nsetlocal enabledelayedexpansion`r`necho [!a!]`r`nendlocal`r`nshift`r`ngoto next"
        $arguments = 'run', 'a b', 'x&echo INJECTED', 'y|more', '>made.txt', '^', '(paren)', 'a=b;c,d', '!bang!', 'trail\'
        $p = Start-MxcProcess ./tool.cmd $arguments -MxcPolicy $policy -Wait -PassThru -RedirectStandardOutput out.txt
        $lines = @(Get-Content out.txt)
        $lines | Should -Be '[run]', '[a b]', '[x&echo INJECTED]', '[y|more]', '[>made.txt]', '[^]', '[(paren)]', '[a=b;c,d]', '[!bang!]', '[trail\]'
        $p.ExitCode | Should -Be 5
        "$work/made.txt" | Should -Not -Exist
    }

    It 'refuses batch arguments that cannot be passed safely: <Name> (batch files exist only on Windows)' -Skip:(-not $IsWindows) -ForEach @(
        @{ Name = 'a quote'; Value = 'a"&whoami&"' }
        @{ Name = 'a percent sign'; Value = '%PATH%' }
        @{ Name = 'a line break'; Value = "a`r`nwhoami" }
    ) {
        Set-Content tool.cmd '@echo off'
        $failure = $null
        try { Start-MxcProcess ./tool.cmd $Value -MxcPolicy $policy -Wait } catch { $failure = $_ }
        $failure.FullyQualifiedErrorId | Should -BeLike 'MxcUnsafeBatchArgument,*'
        $failure.TargetObject.Name | Should -Be 'ContainedTest'
    }
}

Describe 'Invoke-MxcNative in a real container' {
    BeforeEach { Set-Location $work }

    It 'keeps pipes, $LASTEXITCODE and $?' {
        Set-Content filter.ps1 "`$input | ForEach-Object { `"got:`$_`" }; `"got:secret=`$(Get-Content '$($box.Secret)' -ErrorAction Ignore)`"; [Console]::Error.WriteLine('to-error'); exit 3"
        $all = 'a', 'b c' | Invoke-MxcNative -MxcPolicy $policy -- pwsh -NoProfile -File "$work/filter.ps1" 2>&1
        $ok = $?
        # The secret is outside the grants, so the command ran under the policy.
        @($all | Where-Object { $_ -is [string] }) | Should -Be 'got:a', 'got:b c', 'got:secret='
        "$($all | Where-Object { $_ -is [Management.Automation.ErrorRecord] })" | Should -Be 'to-error'
        $LASTEXITCODE | Should -Be 3
        $ok | Should -BeFalse
    }

    It 'delivers hostile arguments to a system program (sh is the parser to defeat on Unix)' -Skip:$IsWindows {
        $lines = Invoke-MxcNative -MxcPolicy $policy -- /usr/bin/printf '[%s]\n' 'a b' '$(id)' "x'y" '; echo INJECTED' '`id`' '*'
        $lines | Should -Be '[a b]', '[$(id)]', "[x'y]", '[; echo INJECTED]', '[`id`]', '[*]'
    }

    It 'runs a native program found on the PATH (Windows system program)' -Skip:(-not $IsWindows) {
        # findstr, not sort: Git for Windows puts its own sort.exe on the PATH, which can't start in a container.
        'beta', 'alpha' | Invoke-MxcNative -MxcPolicy $policy findstr.exe al | Should -Be 'alpha'
    }
}

Describe 'Invoke-MxcNative against a container that floods it' {
    BeforeEach { Set-Location $work }

    It 'ends the container when a line on standard <Stream> never ends' -ForEach @(@{ Stream = 'Out' }, @{ Stream = 'Error' }) {
        Set-Content "$work/endless.ps1" "`$chunk = 'a' * 1MB; foreach (`$i in 1..70) { [Console]::$Stream.Write(`$chunk) }; [Console]::$Stream.Flush(); Start-Sleep 120"
        $sw = [Diagnostics.Stopwatch]::StartNew()
        try { Invoke-MxcNative -MxcPolicy $policy -- pwsh -NoProfile -File "$work/endless.ps1"; $failure = 'no error' }
        catch { $failure = $_.FullyQualifiedErrorId }
        $failure | Should -BeLike 'MxcOutputTooLarge,*'
        $sw.Elapsed.TotalSeconds | Should -BeLessThan 90
    }

    It 'makes the command wait for a slow reader, and loses nothing' {
        Set-Content "$work/flood.ps1" '$chunk = (("x" * 1023) + "`n") * 1024; foreach ($i in 1..64) { [Console]::Out.Write($chunk); [Console]::Out.Flush(); Set-Content progress.txt $i }'
        $count = 0
        $written = $null
        Invoke-MxcNative -MxcPolicy $policy -- pwsh -NoProfile -File "$work/flood.ps1" | ForEach-Object {
            if (-not $count++) { Start-Sleep 5; $written = [int](Get-Content "$work/progress.txt") }
        }
        $written | Should -BeLessThan 32 -Because 'of the 64 MB only the unread limit and what the pipes hold can be written'
        $count | Should -Be 65536
        $LASTEXITCODE | Should -Be 0
    }
}
