# pwsh with and without -MxcPolicy (LCH-19, design D51), from a script. PwshTerminal.Tests.ps1 has the interactive shell.
BeforeAll {
    . "$PSScriptRoot/RealSetup.ps1"
    $box = New-Sandbox $TestDrive
    $work = $box.Work
    $secret = $box.Secret
    $policy = $box.Policy
    Push-Location $work
    $reader = Join-Path $work 'read.ps1'
    Set-Content $reader 'param($Path) try { Get-Content -LiteralPath $Path -ErrorAction Stop } catch { "DENIED"; exit 7 }'
    # For scripts that are written as text: the same names they have here.
    $names = "`$work = '$work'; `$secret = '$secret'; `$reader = '$reader'; `$pwshExe = '$pwshExe'; Set-Location `$work"
    function Get-Failure([scriptblock] $Attempt) {
        try { & $Attempt | Out-Null } catch { return $_ }
        throw 'Nothing was thrown.'
    }
    function New-Marker { Join-Path $work "ran-$([guid]::NewGuid().ToString('n').Substring(0, 6))" }
}
AfterAll { Pop-Location }

Describe 'pwsh without -MxcPolicy' {
    It 'does with this module what it does without it: <Name>' -ForEach @(
        @{ Name = 'arguments'; Text = 'pwsh -NoProfile -CommandWithArgs ''$args.Count; $args'' a "b c"; pwsh -NoProfile -c ''1,2 | ForEach-Object { $_ * 2 }''' }
        @{ Name = '-Command with a script block and -args'; Text = '$r = pwsh -NoProfile -Command { param($a, $b) [pscustomobject]@{ Sum = $a + $b; Kind = $a.GetType().Name } } -args 2, 3; "$($r.Sum) $($r.Kind) $($r.PSObject.TypeNames[0])"' }
        @{ Name = '-File'; Text = 'pwsh -NoProfile -ExecutionPolicy Bypass -File $reader $secret; "$LASTEXITCODE $?"' }
        @{ Name = 'standard input'; Text = '''"in " + (6*7)'' | pwsh -NoProfile -Command -' }
        @{ Name = '$LASTEXITCODE and $?'; Text = 'pwsh -NoProfile -c "exit 9"; "$LASTEXITCODE $?"; & $pwshExe -NoProfile -c "exit 0"; "$LASTEXITCODE $?"' }
        @{ Name = 'bytes when redirected'; Text = 'pwsh -NoProfile -c "[Console]::OpenStandardOutput().Write([byte[]](0,1,13,10,255,128,10), 0, 7)" > bytes.bin; [Convert]::ToHexString([IO.File]::ReadAllBytes("$work/bytes.bin"))' }
        @{ Name = 'an inner script block that names -MxcPolicy'; Text = 'pwsh -NoProfile -Command { if ($false) { pwsh -MxcPolicy x }; "outer ran" }' }
    ) {
        $here = & ([scriptblock]::Create("$names; $Text"))
        $shell = [powershell]::Create()
        try {
            $there = $shell.AddScript("$names; $Text").Invoke()
            $shell.Streams.Error | Should -BeNullOrEmpty
        } finally { $shell.Dispose() }
        "$here" | Should -Not -BeNullOrEmpty
        @($here) -join "`n" | Should -BeExactly (@($there) -join "`n")
    }
}

Describe 'pwsh -MxcPolicy' {
    It 'runs a script block contained, and takes -args and returns objects' {
        $result = pwsh -MxcPolicy $policy -NoProfile -Command {
            param($path, $n)
            [pscustomobject]@{ Read = try { Get-Content $path -ErrorAction Stop } catch { 'DENIED' }; Twice = $n * 2; Id = $PID }
        } -args $secret, 21
        $result.Read | Should -Be 'DENIED'
        $result.Twice | Should -Be 42
    }

    It 'runs contained with <Form>, and sets $LASTEXITCODE and $?' -ForEach @(
        @{ Form = '-c and text'; Call = { pwsh -MxcPolicy $policy -NoProfile -c "try { Get-Content '$secret' -ErrorAction Stop } catch { 'DENIED'; exit 7 }"; "ok=$?" } }
        @{ Form = '-File and its arguments'; Call = { pwsh -NoProfile -ExecutionPolicy Bypass -MxcPolicy $policy -File $reader $secret; "ok=$?" } }
        @{ Form = 'commands on standard input'; Call = { "try { Get-Content '$secret' -ErrorAction Stop } catch { 'DENIED'; exit 7 }" | pwsh -MxcPolicy $policy -NoProfile -Command -; "ok=$?" } }
        @{ Form = 'the path of pwsh'; Call = { & $pwshExe -MxcPolicy $policy -NoProfile -ExecutionPolicy Bypass -File $reader $secret; "ok=$?" } }
        @{ Form = 'the path of a policy file'; Call = {
                $file = Join-Path $TestDrive 'policy.json'
                Export-MxcPolicy -Policy $policy -Path $file -Force
                pwsh -MxcPolicy $file -NoProfile -ExecutionPolicy Bypass -File $reader $secret
                "ok=$?"
            } }
    ) {
        # $? is asked inside: after a script block it says how the block did.
        $output = & $Call
        "$output" | Should -Match 'DENIED'
        "$output" | Should -Not -Match 'TOPSECRET'
        $LASTEXITCODE | Should -Be 7
        @($output)[-1] | Should -Be 'ok=False'
    }

    It 'takes <Parameter> for the folder the shell starts in' -ForEach @(@{ Parameter = 'WorkingDirectory' }, @{ Parameter = 'wd' }) {
        $inner = (New-Item -ItemType Directory (Join-Path $work "in-$Parameter")).FullName
        $arguments = if ($Parameter -eq 'wd') { pwsh -MxcPolicy $policy -NoProfile -wd $inner -c '$PWD.ProviderPath' }
                     else { pwsh -MxcPolicy $policy -NoProfile -WorkingDirectory $inner -c '$PWD.ProviderPath' }
        $arguments | Should -Be $inner
    }

    It 'takes -AllowUnenforced' {
        pwsh -MxcPolicy $policy -AllowUnenforced -NoProfile -c '"ran"' | Should -Be 'ran'
    }

    It 'runs the other pwsh of an if as it is' {
        $contained = $false
        $(if ($contained) { pwsh -MxcPolicy $policy -NoProfile -c 1 } else { pwsh -NoProfile -c "Get-Content '$secret'" }) | Should -Be 'TOPSECRET'
    }

    It 'refuses the plain pwsh of a pipeline that has both, and runs neither uncontained' {
        $marker = New-Marker
        $failure = Get-Failure { pwsh -NoProfile -c "Set-Content '$marker' 1" | pwsh -MxcPolicy $policy -NoProfile -c '$input' }
        $failure.Exception.Message | Should -BeLike '*separate statements*'
        $marker | Should -Not -Exist
    }

    It 'runs nothing when -MxcPolicy is <Value>' -ForEach @(
        @{ Value = 'the name of no policy' }, @{ Value = '$null' }, @{ Value = 'a number' }
    ) {
        $bad = switch ($Value) { 'the name of no policy' { 'NoSuchPolicy' } '$null' { $null } 'a number' { 42 } }
        $marker = New-Marker
        Get-Failure { pwsh -MxcPolicy $bad -NoProfile -c "Set-Content '$marker' 1" } | Should -Not -BeNullOrEmpty
        $marker | Should -Not -Exist
    }

    It 'runs nothing when -MxcPolicy comes from a splat, which pwsh itself does not know' {
        $marker = New-Marker
        $splat = '-MxcPolicy', 'x', '-NoProfile', '-c', "Set-Content '$marker' 1"
        pwsh @splat 2>&1 | Out-Null
        $LASTEXITCODE | Should -Not -Be 0
        $marker | Should -Not -Exist
    }
}
