# Without -MxcPolicy the module's Start-Process, Start-Job, Invoke-Command, New-PSSession and Enter-PSSession are the
# built-in ones. Each is compared with the built-in of the PowerShell that runs the test.
BeforeDiscovery {
    $commands = @(
        @{ Name = 'Start-Process'; Original = 'Microsoft.PowerShell.Management\Start-Process' }
        @{ Name = 'Start-Job'; Original = 'Microsoft.PowerShell.Core\Start-Job' }
        @{ Name = 'Invoke-Command'; Original = 'Microsoft.PowerShell.Core\Invoke-Command' }
        @{ Name = 'New-PSSession'; Original = 'Microsoft.PowerShell.Core\New-PSSession' }
        @{ Name = 'Enter-PSSession'; Original = 'Microsoft.PowerShell.Core\Enter-PSSession' }
    )
}

BeforeAll {
    . "$PSScriptRoot/RealSetup.ps1"
    $quotedModule = $env:MXC_TEST_MODULE.Replace("'", "''")

    # One line for each thing a caller can see of a parameter.
    function Get-Shape($Command) {
        $metadata = [Management.Automation.CommandMetadata]::new($Command)
        "command: default=$($metadata.DefaultParameterSetName) shouldProcess=$($metadata.SupportsShouldProcess) impact=$($metadata.ConfirmImpact) remoting=$($metadata.RemotingCapability)"
        foreach ($p in $Command.Parameters.Values | Sort-Object Name) {
            if ($p.Name -eq 'MxcPolicy') { continue }
            $validation = @($p.Attributes | Where-Object { $_ -is [Management.Automation.ValidateArgumentsAttribute] -or $_ -is [Management.Automation.ArgumentTransformationAttribute] } |
                ForEach-Object { $_.GetType().Name } | Sort-Object)
            "$($p.Name): type=$($p.ParameterType.FullName) aliases=$(@($p.Aliases | Sort-Object) -join ',') validation=$($validation -join ',')"
            foreach ($set in $p.ParameterSets.GetEnumerator() | Sort-Object Key) {
                $a = $set.Value
                "$($p.Name) in $($set.Key): mandatory=$($a.IsMandatory) position=$($a.Position) pipeline=$($a.ValueFromPipeline) byName=$($a.ValueFromPipelineByPropertyName) rest=$($a.ValueFromRemainingArguments)"
            }
        }
    }

    # Runs a script in a runspace of its own, where the module is imported, with CMD replaced by the command's name,
    # and says what a caller saw: output, errors and $?.
    function Invoke-As([string] $CommandName, [string] $Script) {
        $shell = [powershell]::Create()
        try {
            $null = $shell.AddScript("Import-Module '$quotedModule'").Invoke()
            $shell.Commands.Clear()
            $text = $Script.Replace('CMD', $CommandName)
            $null = $shell.AddScript(@"
`$seen = [Collections.Generic.List[string]]::new()
try {
    . { $text
        `$ok = `$? } *>&1 | ForEach-Object { `$seen.Add("`$(`$_.GetType().Name): `$(if (`$_ -is [Management.Automation.ErrorRecord]) { `$_.FullyQualifiedErrorId + ' ' }))`$_") }
}
catch { `$seen.Add("threw `$(`$_.FullyQualifiedErrorId): `$(`$_.Exception.Message)") }
`$seen
"@)
            $result = @($shell.Invoke())
            $result += @($shell.Streams.Error | ForEach-Object { "stream error $($_.FullyQualifiedErrorId)" })
            # A proxy's errors name the class that wrote them, which is not the built-in's.
            $result -replace 'Microsoft\.PowerShell\.Mxc\.\w+ProxyCommand', 'BUILTIN' -replace 'Microsoft\.PowerShell\.Commands\.\w+Command', 'BUILTIN'
        }
        finally { $shell.Dispose() }
    }
}

Describe '<Name> without -MxcPolicy' -ForEach $commands {
    BeforeAll {
        $proxy = Get-Command "Microsoft.PowerShell.Mxc\$Name"
        $builtIn = Get-Command $Original
    }
    It 'is what the name finds' {
        (Get-Command $Name).ModuleName | Should -Be 'Microsoft.PowerShell.Mxc'
    }
    It 'has the built-in''s parameters, parameter sets, positions and aliases, and -MxcPolicy' {
        @(Get-Shape $proxy) -join "`n" | Should -BeExactly (@(Get-Shape $builtIn) -join "`n")
        $proxy.Parameters.Keys | Should -Contain MxcPolicy
    }
}

Describe 'On PowerShell 7.4, the oldest the module supports' {
    It 'has the built-ins'' parameters, parameter sets, positions and aliases, and -MxcPolicy' {
        $file = Join-Path $TestDrive 'shape74.ps1'
        Set-Content $file @"
Import-Module '$quotedModule'
function Get-Shape { ${function:Get-Shape} }
"version `$(`$PSVersionTable.PSVersion.Major).`$(`$PSVersionTable.PSVersion.Minor)"
foreach (`$original in 'Microsoft.PowerShell.Management\Start-Process', 'Microsoft.PowerShell.Core\Start-Job',
        'Microsoft.PowerShell.Core\Invoke-Command', 'Microsoft.PowerShell.Core\New-PSSession', 'Microsoft.PowerShell.Core\Enter-PSSession') {
    `$name = `$original.Split('\')[1]
    `$ours = Get-Command "Microsoft.PowerShell.Mxc\`$name"
    `$differences = @(Compare-Object @(Get-Shape (Get-Command `$original)) @(Get-Shape `$ours) -CaseSensitive)
    "`$name differences=`$(`$differences.Count) policy=`$(`$ours.Parameters.ContainsKey('MxcPolicy')) `$(`$differences.InputObject -join '; ')"
}
"@
        # The PSModulePath of this PowerShell would give the child modules it cannot load.
        $paths = $env:PSModulePath; $env:PSModulePath = ''
        try { $out = & $env:MXC_TEST_PWSH74 -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $file 2>&1 }
        finally { $env:PSModulePath = $paths }
        $out | Should -Be (@('version 7.4') + @('Start-Process', 'Start-Job', 'Invoke-Command', 'New-PSSession', 'Enter-PSSession' |
                ForEach-Object { "$_ differences=0 policy=True " }))
    }
}

Describe 'The module''s commands are found whenever it was imported' {
    It 'wins over Start-Process when the built-in''s module was not loaded yet' {
        $out = & $pwshExe -NoProfile -NonInteractive -Command @"
Import-Module '$quotedModule'
`$null = Get-Location; Set-Location .
(Get-Command Start-Process).ModuleName
"@
        $out | Should -Be 'Microsoft.PowerShell.Mxc'
    }
    It 'leaves the built-ins when the module is removed' {
        $out = & $pwshExe -NoProfile -NonInteractive -Command @"
Import-Module '$quotedModule'
Remove-Module Microsoft.PowerShell.Mxc
(Get-Command Start-Process, Start-Job, Invoke-Command, New-PSSession, Enter-PSSession).ModuleName -join ','
"@
        $out | Should -Be 'Microsoft.PowerShell.Management,Microsoft.PowerShell.Core,Microsoft.PowerShell.Core,Microsoft.PowerShell.Core,Microsoft.PowerShell.Core'
    }
}

Describe 'Invoke-Command without -MxcPolicy behaves as the built-in' {
    It '<Name>' -ForEach @(
        @{ Name = 'output'; Script = "CMD { 1; 'two'; , @(3, 4) }" }
        @{ Name = 'sees the caller''s variables'; Script = "`$x = 5; CMD { `$x }" }
        @{ Name = 'runs in a child scope'; Script = "CMD { `$y = 2 }; `"[`$y]`"" }
        @{ Name = '-NoNewScope runs in the caller''s scope'; Script = "CMD -NoNewScope { `$y = 3 }; `"[`$y]`"" }
        @{ Name = 'from a function'; Script = "function f { `$z = 1; CMD { `$z++; `$z }; `$z }; f" }
        @{ Name = 'a module''s function sees the module''s variables'; Script = "`$m = New-Module { `$secret = 'of the module'; function f { CMD { `$secret } } }; f" }
        @{ Name = 'pipeline input'; Script = "1, 2, 3 | CMD { `$input | ForEach-Object { `$_ * 2 } }" }
        @{ Name = 'pipeline input to a process block, as it arrives'; Script = "1, 2 | ForEach-Object { Write-Host `"gave `$_`"; `$_ } | CMD { process { Write-Host `"got `$_`" } }" }
        @{ Name = 'no pipeline input at all'; Script = "@() | CMD { `"`$(@(`$input).Count)`" }" }
        @{ Name = '-ArgumentList'; Script = "CMD -ArgumentList 1, 2 { `"`$args`" }" }
        @{ Name = '-InputObject'; Script = "CMD -InputObject 5 { `$input }" }
        @{ Name = '-OutVariable'; Script = "`$null = CMD { 'a'; 'b' } -OutVariable ov; `"`$(`$ov.Count)`"" }
        @{ Name = '-OutVariable appending'; Script = "`$ov = [Collections.ArrayList]@('x'); CMD { 'a' } -OutVariable +ov; `"`$(`$ov -join ',')`"" }
        @{ Name = '-ErrorVariable appending'; Script = "`$ev = [Collections.ArrayList]@('x'); CMD { Write-Error e } -ErrorVariable +ev -ErrorAction SilentlyContinue; `"`$(`$ev.Count)`"" }
        @{ Name = '-WarningVariable appending'; Script = "`$wv = [Collections.ArrayList]@('x'); CMD { Write-Warning w } -WarningVariable +wv 3>`$null; `"`$(`$wv.Count)`"" }
        @{ Name = '-InformationVariable appending'; Script = "`$iv = [Collections.ArrayList]@('x'); CMD { Write-Information i } -InformationVariable +iv; `"`$(`$iv.Count)`"" }
        @{ Name = '-ErrorVariable of an enclosing function'; Script = "function f { [CmdletBinding()] param() CMD { Write-Error e } }; f -ErrorVariable fv -ErrorAction SilentlyContinue; `"`$(`$fv.Count)`"" }
        @{ Name = '-ErrorVariable and -ErrorAction'; Script = "CMD { Write-Error boom } -ErrorVariable ev -ErrorAction SilentlyContinue; `"`$? `$(`$ev.Count) `$(`$ev[0])`"" }
        @{ Name = '-WarningVariable'; Script = "CMD { Write-Warning w } -WarningVariable wv; `"`$(`$wv.Count)`"" }
        @{ Name = '-InformationVariable'; Script = "CMD { Write-Information i } -InformationVariable iv; `"`$(`$iv.Count)`"" }
        @{ Name = '-PipelineVariable'; Script = "CMD { 1; 2 } -PipelineVariable pv | ForEach-Object { `"`$pv`" }" }
        @{ Name = '-OutBuffer'; Script = "CMD { 1; 2; 3 } -OutBuffer 2 | ForEach-Object { `"`$_`" }" }
        @{ Name = '$? after an error'; Script = "CMD { Write-Error e }; `"`$?`"" }
        @{ Name = '$? after success'; Script = "CMD { 1 }; `"`$?`"" }
        @{ Name = 'a terminating error'; Script = "CMD { throw 'x' }" }
        @{ Name = '-ErrorAction Stop'; Script = "CMD { Write-Error s } -ErrorAction Stop" }
        @{ Name = 'stopping the pipeline early'; Script = "CMD { 1..5 } | Select-Object -First 2; 'after'" }
        @{ Name = 'a script block that is no literal'; Script = "`$sb = [scriptblock]::Create('`$x'); `$x = 'made'; CMD `$sb" }
        @{ Name = 'a parameter set error'; Script = "CMD { 1 } -ComputerName a -FilePath b" }
    ) {
        @(Invoke-As Invoke-Command $Script) -join "`n" |
            Should -BeExactly (@(Invoke-As Microsoft.PowerShell.Core\Invoke-Command $Script) -join "`n")
    }
}

Describe 'A terminating error through a command that was passed on' {
    # PowerShell adds one entry for each command an exception passes through, so there is one more than with the
    # built-in alone. The error itself is the same.
    It 'is in -ErrorVariable' {
        $script = "try { CMD { throw 't' } -ErrorVariable tv } catch { }; `"`$(@(`$tv | ForEach-Object { `"`$_`" } | Sort-Object -Unique) -join ',')`""
        @(Invoke-As Invoke-Command $script) | Should -Be (Invoke-As Microsoft.PowerShell.Core\Invoke-Command $script)
    }
}

Describe 'Start-Job without -MxcPolicy behaves as the built-in' {
    It '<Name>' -ForEach @(
        @{ Name = '$using:'; Script = "`$v = 7; CMD { `"job `$using:v`" } | Receive-Job -Wait -AutoRemoveJob" }
        @{ Name = '-Name and -ArgumentList'; Script = "`$j = CMD -Name n1 -ArgumentList 3 { `$args[0] }; `$j.Name; `$j.PSJobTypeName; `$j | Receive-Job -Wait -AutoRemoveJob" }
        @{ Name = 'pipeline input'; Script = "1, 2 | CMD { `$input | ForEach-Object { `$_ } } | Receive-Job -Wait -AutoRemoveJob" }
        @{ Name = '-InitializationScript'; Script = "CMD -InitializationScript { `$i = 'init' } { `$i } | Receive-Job -Wait -AutoRemoveJob" }
    ) {
        @(Invoke-As Start-Job $Script) -join "`n" |
            Should -BeExactly (@(Invoke-As Microsoft.PowerShell.Core\Start-Job $Script) -join "`n")
    }
}

Describe 'Start-Process without -MxcPolicy behaves as the built-in' {
    It '<Name>' -ForEach @(
        @{ Name = '-PassThru, -Wait and the exit code'; Script = "`$p = CMD (Get-Process -Id `$PID).Path -ArgumentList '-NoProfile', '-Command', 'exit 3' -Wait -PassThru; `"`$(`$p.GetType().Name) `$(`$p.ExitCode)`"" }
        @{ Name = 'redirected output'; Script = "`$f = [IO.Path]::GetTempFileName(); try { CMD (Get-Process -Id `$PID).Path -ArgumentList '-NoProfile', '-Command', '42' -Wait -RedirectStandardOutput `$f; Get-Content `$f } finally { Remove-Item `$f }" }
        @{ Name = 'a program that does not exist'; Script = "CMD no-such-program-$([guid]::NewGuid().ToString('n'))" }
        @{ Name = '-WhatIf'; Script = "CMD (Get-Process -Id `$PID).Path -WhatIf; `"`$?`"" }
        @{ Name = '-Verb, whose name begins -Verbose'; Script = "CMD no-such-file.txt -Verb open -WhatIf; `"`$?`"" }
    ) {
        @(Invoke-As Start-Process $Script) -join "`n" |
            Should -BeExactly (@(Invoke-As Microsoft.PowerShell.Management\Start-Process $Script) -join "`n")
    }
}

Describe 'New-PSSession and Enter-PSSession without -MxcPolicy behave as the built-ins' {
    It '<Command> <Name>' -ForEach @(
        @{ Command = 'Enter-PSSession'; Name = 'for a session that does not exist'; Script = 'CMD -Id 9999' }
        @{ Command = 'Enter-PSSession'; Name = 'for a name that does not exist'; Script = 'CMD -Name no-such-session' }
        @{ Command = 'New-PSSession'; Name = 'for a container that does not exist'; Script = "CMD -ContainerId ('0' * 12)" }
    ) {
        @(Invoke-As $Command $Script) -join "`n" |
            Should -BeExactly (@(Invoke-As "Microsoft.PowerShell.Core\$Command" $Script) -join "`n")
    }
}

Describe 'Stopping a command that was passed on' {
    It 'stops Invoke-Command without -MxcPolicy at once' {
        $shell = [powershell]::Create()
        try {
            $null = $shell.AddScript("Import-Module '$quotedModule'").Invoke()
            $shell.Commands.Clear()
            $run = $shell.AddScript('Invoke-Command { Start-Sleep 60 }').BeginInvoke()
            Start-Sleep 1
            $watch = [Diagnostics.Stopwatch]::StartNew()
            $shell.Stop()
            $watch.Elapsed.TotalSeconds | Should -BeLessThan 15
            $run.IsCompleted | Should -BeTrue
        }
        finally { $shell.Dispose() }
    }
}
