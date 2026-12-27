# $PSNativeCommandMxcPolicy (LCH-08, design D51): a program PowerShell starts while it is set runs in a real container.
BeforeAll {
    . "$PSScriptRoot/RealSetup.ps1"
    $box = New-Sandbox $TestDrive
    $work = $box.Work
    $secret = $box.Secret
    Push-Location $work
    # Prints each of its arguments. The program the tests run is pwsh itself, the one program every system here has.
    $echo = Join-Path $work 'echo.ps1'
    Set-Content $echo '$args | ForEach-Object { "[$_]" }'
    # Prints the file it is given, and says so when it cannot: what a contained program must not be able to do to $secret.
    $reader = Join-Path $work 'read.ps1'
    Set-Content $reader 'try { Get-Content -LiteralPath $args[0] -ErrorAction Stop } catch { "DENIED"; exit 7 }'
    $run = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File')
    function Get-Failure([scriptblock] $Attempt) {
        try { & $Attempt | Out-Null } catch { return $_ }
        throw 'Nothing was thrown.'
    }
}
AfterAll {
    $global:PSNativeCommandMxcPolicy = $null
    Pop-Location
}
Describe '$PSNativeCommandMxcPolicy' {
    BeforeEach { $global:PSNativeCommandMxcPolicy = $box.Policy }
    AfterEach { $global:PSNativeCommandMxcPolicy = $null }

    It 'contains a program called <How>' -ForEach @(
        @{ How = 'by name'; Call = { pwsh @run $reader $secret } }
        @{ How = 'by path'; Call = { & $pwshExe @run $reader $secret } }
        @{ How = 'in a pipeline'; Call = { 'x' | pwsh @run $reader $secret } }
        @{ How = 'from Invoke-Expression'; Call = { Invoke-Expression 'pwsh @run $reader $secret' } }
        @{ How = 'in a function'; Call = { function f { pwsh @run $reader $secret }; f } }
        @{ How = 'by a steppable pipeline'; Call = {
                $steps = { & $pwshExe @run $reader $secret }.GetSteppablePipeline()
                $steps.Begin($false); $steps.End()
            } }
        @{ How = 'through the PowerShell API, in this runspace'; Call = {
                $shell = [powershell]::Create('CurrentRunspace')
                try { $shell.AddCommand($pwshExe).AddArgument('-NoProfile').AddArgument('-ExecutionPolicy').AddArgument('Bypass').
                        AddArgument('-File').AddArgument($reader).AddArgument($secret).Invoke() }
                finally { $shell.Dispose() }
            } }
    ) {
        $output = & $Call
        "$output" | Should -Match 'DENIED'
        "$output" | Should -Not -Match 'TOPSECRET'
    }

    It 'is read where the program is called: a variable of a function or script counts' {
        $global:PSNativeCommandMxcPolicy = $null
        function f { $PSNativeCommandMxcPolicy = $box.Policy; pwsh @run $reader $secret }
        "$(f)" | Should -Be 'DENIED'
        "$(pwsh @run $reader $secret)" | Should -Be 'TOPSECRET' -Because 'the variable ends with the function'
    }

    It 'works under Set-StrictMode, set or not' {
        Set-StrictMode -Version Latest
        try {
            "$(pwsh @run $reader $secret)" | Should -Be 'DENIED'
            Remove-Variable PSNativeCommandMxcPolicy -Scope Global
            "$(pwsh @run $reader $secret)" | Should -Be 'TOPSECRET'
        } finally { Set-StrictMode -Off }
    }

    It 'gives the program the arguments it gets uncontained: <Name>' -ForEach @(
        @{ Name = 'spaces, quotes and empty text'; Arguments = { pwsh @run $echo a 'b c' 'd"e' "f'g" '' 'x\' 'y z\' } }
        @{ Name = 'parameters, colons and --'; Arguments = { pwsh @run $echo -x -- -p:x -q: y --flag='1 2' -- z } }
        @{ Name = 'arrays, splats, numbers and $null'; Arguments = { $many = 'm', 'n o'; pwsh @run $echo 1,2 @many 0x10 1kb $null (1 + 1) } }
        @{ Name = 'wildcards and ~'; Arguments = { pwsh @run $echo *.ps1 '*.ps1' ~ '~' "$work/*.ps1" } }
        @{ Name = 'legacy argument passing'; Arguments = { $PSNativeCommandArgumentPassing = 'Legacy'; pwsh @run $echo 'b c' 'd"e' '' -p:x } }
    ) {
        $contained = @(& $Arguments)
        $contained.Count | Should -BeGreaterThan 0
        $global:PSNativeCommandMxcPolicy = $null
        $contained -join "`n" | Should -BeExactly (@(& $Arguments) -join "`n")
    }

    It 'passes what follows --% as written (not on Linux or macOS: --% is for Windows command lines)' -Skip:(!$IsWindows) {
        $env:MXC_TEST_WORD = 'word'
        try {
            function Get-Verbatim {
                pwsh -NoProfile -ExecutionPolicy Bypass -File $echo --% a^b "c  d" e""f %MXC_TEST_WORD%
            }
            $contained = @(Get-Verbatim)
            $contained.Count | Should -BeGreaterThan 0
            $global:PSNativeCommandMxcPolicy = $null
            $contained -join "`n" | Should -BeExactly (@(Get-Verbatim) -join "`n")
        } finally { Remove-Item env:MXC_TEST_WORD }
    }

    It 'sets $LASTEXITCODE and $?' {
        pwsh -NoProfile -Command 'exit 7'
        $ok = $?
        $LASTEXITCODE | Should -Be 7
        $ok | Should -BeFalse
        pwsh -NoProfile -Command 'exit 0'
        $ok = $?
        $LASTEXITCODE | Should -Be 0
        $ok | Should -BeTrue
    }

    It 'passes pipeline input, and keeps capture and redirection' {
        $lines = 'one', 'two' | pwsh -NoProfile -Command '$input | ForEach-Object { "got $_" }'
        $lines | Should -Be 'got one', 'got two'

        $file = Join-Path $work 'out.txt'
        pwsh @run $echo to-a-file > $file
        Get-Content $file | Should -Be '[to-a-file]'
        pwsh @run $echo appended >> $file
        Get-Content $file | Should -Be '[to-a-file]', '[appended]'

        $both = pwsh -NoProfile -Command '[Console]::Error.WriteLine("on stderr"); "on stdout"' 2>&1
        @($both | Where-Object { $_ -is [System.Management.Automation.ErrorRecord] }) | Should -Be 'on stderr'
        @($both | Where-Object { $_ -is [string] }) | Should -Be 'on stdout'
        $only = pwsh -NoProfile -Command '[Console]::Error.WriteLine("on stderr"); "on stdout"' 2>$null
        $only | Should -Be 'on stdout'
    }

    It 'refuses the program, and runs nothing, when the value is <Value>' -ForEach @(
        @{ Value = 'the name of no policy' }
        @{ Value = 'true' }
        @{ Value = 'a number' }
        @{ Value = 'a table' }
    ) {
        $global:PSNativeCommandMxcPolicy = switch ($Value) {
            'the name of no policy' { 'NoSuchPolicy' }
            'true' { $true }
            'a number' { 42 }
            'a table' { @{ Name = 'x' } }
        }
        $marker = Join-Path $work "ran-$([guid]::NewGuid().ToString('n').Substring(0, 6))"
        $failure = Get-Failure { pwsh -NoProfile -Command "Set-Content '$marker' 1" }
        $failure.FullyQualifiedErrorId | Should -Not -BeNullOrEmpty
        $marker | Should -Not -Exist
        Get-Failure { & $pwshExe -NoProfile -Command "Set-Content '$marker' 1" } | Should -Not -BeNullOrEmpty
        $marker | Should -Not -Exist
    }

    It 'leaves a lookup that does not run the program its answer' {
        $found = $ExecutionContext.InvokeCommand.GetCommand('pwsh', 'Application')
        $found | Should -BeOfType System.Management.Automation.ApplicationInfo
        (Get-Command pwsh -CommandType Application)[0] | Should -BeOfType System.Management.Automation.ApplicationInfo
        "$(pwsh @run $reader $secret)" | Should -Be 'DENIED' -Because 'the question before it changes nothing'
    }

    It 'contains what Start-Process starts' {
        $out = Join-Path $work 'start.txt'
        $process = Start-Process pwsh -ArgumentList '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$reader`"", "`"$secret`"" `
            -Wait -PassThru -RedirectStandardOutput $out
        $process.ExitCode | Should -Be 7
        Get-Content $out | Should -Be 'DENIED'
    }

    It 'refuses what Start-Process cannot honour contained, and starts nothing' {
        $marker = Join-Path $work 'start-verb'
        $failure = Get-Failure { Start-Process pwsh -ArgumentList '-NoProfile', '-Command', "Set-Content '$marker' 1" -Verb Open }
        $failure.FullyQualifiedErrorId | Should -BeLike 'MxcUnsupportedParameter,*'
        $failure.Exception.Message | Should -BeLike '*-Verb*$PSNativeCommandMxcPolicy*'
        $marker | Should -Not -Exist
    }

    It 'starts nothing through the built-in Start-Process called by its full name, with <Parameters>' -ForEach @(
        @{ Parameters = 'nothing else'; Extra = @{ Wait = $true } }
        @{ Parameters = 'redirection'; Extra = @{ Wait = $true; RedirectStandardOutput = 'full-name.txt' } }
    ) {
        $marker = Join-Path $work "full-$([guid]::NewGuid().ToString('n').Substring(0, 6))"
        Get-Failure {
            Microsoft.PowerShell.Management\Start-Process pwsh -ArgumentList '-NoProfile', '-Command', "Set-Content '$marker' 1" @Extra
        } | Should -Not -BeNullOrEmpty
        $marker | Should -Not -Exist
    }

    It 'leaves Start-Process -MxcPolicy to its own policy' {
        $open = Add-MxcFileRule -Policy $box.Policy -ReadOnly $secret
        $out = Join-Path $work 'start-own.txt'
        Start-Process pwsh -ArgumentList '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$reader`"", "`"$secret`"" `
            -MxcPolicy $open -Wait -RedirectStandardOutput $out
        Get-Content $out | Should -Be 'TOPSECRET'
    }

    It 'leaves Start-MxcProcess and Invoke-MxcNative to their own -MxcPolicy' {
        $open = Add-MxcFileRule -Policy $box.Policy -ReadOnly $secret
        "$(Invoke-MxcNative -MxcPolicy $open -MxcFilePath pwsh -MxcArgumentList ($run + $reader + $secret))" | Should -Be 'TOPSECRET'
        $out = Join-Path $work 'own.txt'
        Start-MxcProcess pwsh ($run + $reader + $secret) -MxcPolicy $open -Wait -RedirectStandardOutput $out
        Get-Content $out | Should -Be 'TOPSECRET'
    }
}

Describe 'The command lookup handler' {
    It 'keeps a handler that was there, and gives it back when the module is removed' {
        $script = Join-Path $TestDrive 'handler.ps1'
        Set-Content $script @'
param($Module, $Reader, $Secret, $Run)
$global:seen = 0
$mine = [EventHandler[System.Management.Automation.CommandLookupEventArgs]] { if ($args[1].CommandName -like '*pwsh*') { $global:seen++ } }
$ExecutionContext.InvokeCommand.PostCommandLookupAction = $mine
Import-Module $Module
$policy = New-MxcPolicy -Name Handler -ForPowerShell | Add-MxcFileRule -ReadWrite (Get-Location).Path
$global:PSNativeCommandMxcPolicy = $policy
"with: $(pwsh -NoProfile -ExecutionPolicy Bypass -File $Reader $Secret) seen=$($global:seen -gt 0)"
Remove-Module Microsoft.PowerShell.Mxc
$global:seen = 0
"without: $(pwsh -NoProfile -ExecutionPolicy Bypass -File $Reader $Secret) seen=$($global:seen -gt 0)"
"same: $([object]::ReferenceEquals($ExecutionContext.InvokeCommand.PostCommandLookupAction, $mine))"
'@
        $output = & $pwshExe -NoProfile -ExecutionPolicy Bypass -File $script $env:MXC_TEST_MODULE $reader $secret
        $output | Should -Be 'with: DENIED seen=True', 'without: TOPSECRET seen=True', 'same: True'
    }
}
