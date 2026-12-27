BeforeAll {
    . "$PSScriptRoot/TestSetup.ps1"
    $work = (New-Item -ItemType Directory (Join-Path $TestDrive work)).FullName
    $policy = New-TestPolicy $work
    # Runs a script file in a child pwsh; -File keeps the command line free of anything the tests are about.
    function New-Script([string] $Body) {
        $file = Join-Path $work "$([guid]::NewGuid().ToString('n')).ps1"
        Set-Content $file $Body
        $file
    }
    $echoInput = New-Script '$input | ForEach-Object { "got:$_" }'
    $fail = New-Script '[Console]::Out.WriteLine("out-line"); [Console]::Error.WriteLine("err-line"); exit 3'
    $quietError = New-Script '[Console]::Error.WriteLine("progress"); exit 0'
    Set-Location $work
    $PSNativeCommandMxcPolicy = $null
}

Describe 'Invoke-MxcNative' {
    BeforeEach { Set-Location $work; $global:LASTEXITCODE = $null }

    It 'emits output lines and sets $LASTEXITCODE and $?' {
        $lines = Invoke-MxcNative -MxcPolicy $policy -- pwsh -NoProfile -Command "'one'; 'two'"
        $ok = $?
        $lines | Should -Be 'one', 'two'
        $LASTEXITCODE | Should -Be 0
        $ok | Should -BeTrue
    }

    It 'passes pipeline input to standard input as it arrives' {
        $lines = 'a', 2, 'c c' | Invoke-MxcNative -MxcPolicy $policy -- pwsh -NoProfile -File $echoInput
        $lines | Should -Be 'got:a', 'got:2', 'got:c c'
    }

    It 'formats objects piped to it as a native command receives them' {
        $lines = [pscustomobject]@{ Name = 'widget' } | Invoke-MxcNative -MxcPolicy $policy -- pwsh -NoProfile -File $echoInput
        ($lines -join "`n") | Should -Match 'got:widget'
    }

    It 'pipes into another command and stops early' {
        $loop = New-Script '1..100000 | ForEach-Object { [Console]::Out.WriteLine($_) }; Start-Sleep 60'
        $sw = [Diagnostics.Stopwatch]::StartNew()
        $first = Invoke-MxcNative -MxcPolicy $policy -- pwsh -NoProfile -File $loop | Select-Object -First 1
        $first | Should -Be '1'
        $sw.Elapsed.TotalSeconds | Should -BeLessThan 45
        $mxc.Launcher.Processes[-1].Process.WaitForExit(10000) | Should -BeTrue
    }

    It 'writes standard error to the error stream and follows the exit code' {
        $all = Invoke-MxcNative -MxcPolicy $policy -- pwsh -NoProfile -File $fail 2>&1
        $ok = $?
        $ok | Should -BeFalse
        $LASTEXITCODE | Should -Be 3
        @($all | Where-Object { $_ -is [string] }) | Should -Be 'out-line'
        $errors = @($all | Where-Object { $_ -is [Management.Automation.ErrorRecord] })
        "$($errors[0])" | Should -Be 'err-line'
        $errors[0].FullyQualifiedErrorId | Should -BeLike 'NativeCommandError,*'
    }

    It 'keeps $? true when a successful command writes to standard error' {
        Invoke-MxcNative -MxcPolicy $policy -- pwsh -NoProfile -File $quietError 2>$null
        $? | Should -BeTrue
    }

    It 'does not terminate on standard error under $ErrorActionPreference Stop' {
        $ErrorActionPreference = 'Stop'
        $all = Invoke-MxcNative -MxcPolicy $policy -- pwsh -NoProfile -File $fail 2>&1
        $LASTEXITCODE | Should -Be 3
        $all.Count | Should -Be 2
        $ErrorActionPreference | Should -Be 'Stop'
    }

    It 'works with && and ||' {
        $result = Invoke-MxcNative -MxcPolicy $policy -- pwsh -NoProfile -Command 'exit 1' && 'and-ran' || 'or-ran'
        $result | Should -Be 'or-ran'
    }

    It 'honours $PSNativeCommandUseErrorActionPreference' {
        $PSNativeCommandUseErrorActionPreference = $true
        $ErrorActionPreference = 'Stop'
        $e = Get-TerminatingError { Invoke-MxcNative -MxcPolicy $policy -- pwsh -NoProfile -Command 'exit 4' }
        $e.FullyQualifiedErrorId | Should -BeLike 'ProgramExitedWithNonZeroCode,*'
        $LASTEXITCODE | Should -Be 4
    }

    It 'passes native switches, arrays and empty strings through unchanged after --' {
        $show = New-Script '$args | ForEach-Object { "[$_]" }'
        $lines = Invoke-MxcNative -MxcPolicy $policy -- pwsh -NoProfile -File $show -v -d -m 'a b' '' @('x', 'y') $null '$(oops)' ';&|'
        $lines | Should -Be '[-v]', '[-d]', '[-m]', '[a b]', '[]', '[x]', '[y]', '[$(oops)]', '[;&|]'
    }

    It 'refuses a switch PowerShell would silently take for itself (<Text>)' -ForEach @(
        @{ Text = 'Invoke-MxcNative -MxcPolicy $policy pwsh -v' }
        @{ Text = 'Invoke-MxcNative -MxcPolicy $policy pwsh -NoProfile -d' }
    ) {
        $started = $mxc.Launcher.Requests.Count
        $e = Get-TerminatingError ([scriptblock]::Create($Text))
        $e.FullyQualifiedErrorId | Should -BeLike 'MxcAmbiguousNativeSwitch,*'
        "$e" | Should -Match '--'
        $mxc.Launcher.Requests.Count | Should -Be $started
    }

    It 'allows a full parameter name after the command' {
        Invoke-MxcNative -MxcPolicy $policy pwsh '-NoProfile' '-Command' '1' -Verbose | Should -Be '1'
    }

    It 'sets $? from a non-zero exit code alone, leaving nothing else behind' {
        $count = $Error.Count
        $all = Invoke-MxcNative -ErrorVariable errors -MxcPolicy $policy -- pwsh -NoProfile -Command 'exit 3' 2>&1
        $ok = $?
        $ok | Should -BeFalse
        $all | Should -BeNullOrEmpty
        $errors | Should -BeNullOrEmpty
        $Error.Count | Should -Be $count
        $ErrorActionPreference | Should -Not -Be 'Ignore'
    }

    It 'sets $? false for a non-zero exit code under -ErrorAction <Action>' -ForEach @(
        @{ Action = 'Continue' }, @{ Action = 'SilentlyContinue' }, @{ Action = 'Ignore' }
    ) {
        Invoke-MxcNative -ErrorAction $Action -MxcPolicy $policy -- pwsh -NoProfile -Command 'exit 3' 2>$null
        $? | Should -BeFalse
        $LASTEXITCODE | Should -Be 3
    }

    It 'terminates on a non-zero exit code under -ErrorAction Stop' {
        $e = Get-TerminatingError { Invoke-MxcNative -ErrorAction Stop -MxcPolicy $policy -- pwsh -NoProfile -Command 'exit 3' }
        $e.FullyQualifiedErrorId | Should -BeLike 'ProgramExitedWithNonZeroCode,*'
    }

    It 'gives -ErrorVariable the standard error lines of a successful command, with $? true' {
        Invoke-MxcNative -ErrorVariable errors -ErrorAction SilentlyContinue -MxcPolicy $policy -- pwsh -NoProfile -File $quietError
        $ok = $?
        $ok | Should -BeTrue
        "$errors" | Should -Be 'progress'
    }

    It 'splits lines at CR, LF and CRLF, also when one arrives in pieces' {
        $pieces = New-Script @"
`$out = [Console]::OpenStandardOutput()
foreach (`$piece in '97,13', '10,98,13,99,10,10', '195', '169') {
    [byte[]] `$bytes = `$piece -split ','; `$out.Write(`$bytes, 0, `$bytes.Length); `$out.Flush(); Start-Sleep -Milliseconds 200
}
"@
        $encoding = [Console]::OutputEncoding
        [Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)
        try { $lines = @(Invoke-MxcNative -MxcPolicy $policy -- pwsh -NoProfile -File $pieces) }
        finally { [Console]::OutputEncoding = $encoding }
        $lines | Should -Be 'a', 'b', 'c', '', ([string][char]0xE9)
    }

    Context 'with low limits on unread output' {
        BeforeAll {
            $buffer = [Microsoft.PowerShell.Mxc.InvokeMxcNativeCommand].Assembly.GetType('Microsoft.PowerShell.Mxc.NativeOutput')
            $flags = [Reflection.BindingFlags]'Static, NonPublic'
            $maxLine = $buffer.GetProperty('MaxLineLength', $flags)
            $maxUnread = $buffer.GetProperty('MaxUnreadBytes', $flags)
            $defaults = $maxLine.GetValue($null), $maxUnread.GetValue($null)
        }
        AfterEach {
            $maxLine.SetValue($null, $defaults[0])
            $maxUnread.SetValue($null, $defaults[1])
        }

        It 'ends the command when a line on standard <Stream> is too long' -ForEach @(@{ Stream = 'Out' }, @{ Stream = 'Error' }) {
            $maxLine.SetValue($null, 1000)
            $endless = New-Script "[Console]::$Stream.Write('x' * 5000); [Console]::$Stream.Flush(); Start-Sleep 90"
            $sw = [Diagnostics.Stopwatch]::StartNew()
            $e = Get-TerminatingError { Invoke-MxcNative -MxcPolicy $policy -- pwsh -NoProfile -File $endless }
            $e.FullyQualifiedErrorId | Should -BeLike 'MxcOutputTooLarge,*'
            $e.TargetObject.Name | Should -Be $policy.Name
            $sw.Elapsed.TotalSeconds | Should -BeLessThan 45
            $mxc.Launcher.Processes[-1].Process.WaitForExit(10000) | Should -BeTrue
        }

        # The command stops reading input while its output is not taken, so both must be served at once.
        It 'takes output while it is still writing input' {
            $maxUnread.SetValue($null, [long] 64KB)
            $copy = New-Script '$in = [Console]::OpenStandardInput(); $out = [Console]::OpenStandardOutput(); $in.CopyTo($out); $out.Flush()'
            $text = (1..4000 | ForEach-Object { "$_ " + 'y' * 1000 }) -join "`n"
            # Ends a deadlock, so that it fails this test instead of hanging the file.
            $watch = Start-ThreadJob { param($launcher, $index) Start-Sleep 90; $launcher.Processes[$index].Kill() } `
                -ArgumentList $mxc.Launcher, $mxc.Launcher.Processes.Count
            try { $lines = @($text | Invoke-MxcNative -MxcPolicy $policy -- pwsh -NoProfile -File $copy) }
            finally { $watch | Remove-Job -Force }
            $lines.Count | Should -Be 4000
        }
    }

    It 'takes the policy from $PSNativeCommandMxcPolicy' {
        $mxc.Policies.Named['BuildTools'] = $policy
        & {
            $PSNativeCommandMxcPolicy = 'BuildTools'
            Invoke-MxcNative -- pwsh -NoProfile -Command "'via-preference'"
        } | Should -Be 'via-preference'
        $mxc.Launcher.Requests[-1].Policy | Should -Be $policy
    }

    It 'never runs uncontained: with no policy it fails' {
        $started = $mxc.Launcher.Requests.Count
        $e = Get-TerminatingError { Invoke-MxcNative -- pwsh -NoProfile }
        $e.FullyQualifiedErrorId | Should -BeLike 'MxcPolicyRequired,*'
        $mxc.Launcher.Requests.Count | Should -Be $started
    }

    It 'keeps bytes intact with -AsByteStream, in and out' {
        $copy = New-Script '$in = [Console]::OpenStandardInput(); $out = [Console]::OpenStandardOutput(); $in.CopyTo($out); $out.Flush()'
        [byte[]] $bytes = 0, 255, 13, 10, 0, 128, 65
        $result = [byte[]](, $bytes | Invoke-MxcNative -MxcPolicy $policy -AsByteStream -- pwsh -NoProfile -File $copy | ForEach-Object { $_ })
        $result | Should -Be $bytes
    }

    It 'filters the environment' {
        $env:MXC_NATIVE_SECRET = 'nope'
        try { $line = Invoke-MxcNative -MxcPolicy $policy -- pwsh -NoProfile -Command '"[$env:MXC_NATIVE_SECRET]"' }
        finally { Remove-Item Env:MXC_NATIVE_SECRET }
        $line | Should -Be '[]'
    }

    It 'fails before launch from an ungranted location' {
        Set-Location $TestDrive
        $e = Get-TerminatingError { Invoke-MxcNative -MxcPolicy $policy -- pwsh }
        $e.FullyQualifiedErrorId | Should -BeLike 'MxcWorkingDirectoryNotGranted,*'
    }

    It 'fails for a command that does not exist' {
        $e = Get-TerminatingError { Invoke-MxcNative -MxcPolicy $policy -- mxc-no-such-program }
        $e.FullyQualifiedErrorId | Should -BeLike 'MxcCommandNotFound,*'
    }

    It 'fills -MxcDenialVariable (Windows records denials)' -Skip:(-not $IsWindows) {
        $mxc.Launcher.Denials.Add((New-TestDenial 'tcp://104.16.0.35:443' 'network' 'unknown'))
        try { Invoke-MxcNative -MxcPolicy $policy -MxcDenialVariable d -- pwsh -NoProfile -Command '1' }
        finally { $mxc.Launcher.Denials.Clear() }
        $d.ResourceType | Should -Be 'network'
    }
}
