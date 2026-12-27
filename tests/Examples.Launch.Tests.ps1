# The specification's launch-cmdlet examples, run against real containers through the phase-0 Mxc-named launch cmdlets that
# stand in for the phase-1 built-in surface (D6): Start-MxcProcess for Start-Process, Start-MxcJob for Start-Job,
# Invoke-MxcCommand for Invoke-Command. $PSNativeCommandMxcPolicy and the `pwsh -MxcPolicy` switch are phase-1 engine work;
# the agent-shell case is shown here by launching pwsh itself through Start-MxcProcess (see the note on that test).
BeforeAll {
    # PSMCX p/9#28: dot-source (not import) so container-start audit records stay in memory; it imports $env:MXC_TEST_MODULE.
    . (Join-Path (Split-Path $PSScriptRoot) src/Runtime/tests/CollectAudit.ps1)
    $script:root = (New-Item -ItemType Directory (Join-Path ([IO.Path]::GetTempPath()) "mxclaunch-$([guid]::NewGuid().ToString('n').Substring(0,8))")).FullName
    $script:work = (New-Item -ItemType Directory (Join-Path $root work)).FullName
    $script:secret = Join-Path $root secret.txt; Set-Content $secret 'TOPSECRET'
    $script:policy = New-MxcPolicy -Name BuildTools -ForPowerShell | Add-MxcFileRule -ReadWrite $work
    $script:pwsh = Join-Path $PSHOME ($IsWindows ? 'pwsh.exe' : 'pwsh')
    Set-Location $work
}
AfterAll { Set-Location $PSScriptRoot; Remove-Item $root -Recurse -Force -ErrorAction Ignore }

Describe 'Example: a native tool with no network and one writable folder' {
    # Stands in for `Start-Process npm ... -MxcPolicy BuildTools -Wait`: a real child, contained, that may write only $work.
    It 'runs the tool contained: writes inside the grant, cannot read outside it, has no network' {
        Set-Content "$work/probe.ps1" @"
Set-Content '$work/built.txt' ok
Get-Content '$secret' -ErrorAction Ignore
try { `$null = [Net.Sockets.TcpClient]::new('1.1.1.1', 443); 'NET-OPEN' } catch { 'net-denied' }
"@
        Start-MxcProcess $pwsh -ArgumentList '-NoProfile', '-File', "$work/probe.ps1" -MxcPolicy $policy -Wait -RedirectStandardOutput "$work/out.txt"
        "$work/built.txt" | Should -Exist
        $out = Get-Content -Raw "$work/out.txt"
        $out | Should -Not -Match 'TOPSECRET'
        $out | Should -Match 'net-denied'
    }
    It 'preserves the exit code with -PassThru' {
        (Start-MxcProcess $pwsh '-NoProfile', '-Command', 'exit 7' -MxcPolicy $policy -Wait -PassThru).ExitCode | Should -Be 7
    }
}

Describe 'Example: a contained background job' {
    # Stands in for `Start-Job -MxcPolicy BuildTools { ... }`; Receive-Job/Wait-Job work as usual.
    It 'runs the job in a container and streams its result back' {
        $job = Start-MxcJob -MxcPolicy $policy { 2 + 2 }
        try { Receive-Job $job -Wait -AutoRemoveJob | Should -Be 4 }
        finally { $job | Remove-Job -Force -ErrorAction Ignore }
    }
}

Describe 'Example: a one-off contained block with a caller variable' {
    # Stands in for `Invoke-Command -MxcPolicy BuildTools { ... $using:pattern }`; the help NoRun example of Invoke-MxcCommand
    # is this same form, so it runs here for real (PSMCX p/9#23).
    It 'carries a $using: value into the container and returns the result' {
        $pattern = 'TODO'
        Invoke-MxcCommand -MxcPolicy $policy { $using:pattern } | Should -Be 'TODO'
    }
}

Describe 'Example: an agent shell, contained' {
    # The spec shows `pwsh -MxcPolicy <file> -NoProfile` to re-launch the whole shell contained. That switch is phase-1
    # engine work; in phase 0 the same end is reached by launching pwsh itself through Start-MxcProcess under the policy,
    # which is what this asserts. -MxcPolicy also accepts a path to MXC JSON, as the spec's switch takes a file.
    It 'contains a whole pwsh invocation given the policy as a file' {
        $file = Join-Path $root agent.mxc.json; $policy | Export-MxcPolicy $file
        Set-Content "$work/agent.ps1" "Set-Content '$work/agent-ran.txt' ok; Get-Content '$secret' -ErrorAction Ignore"
        Start-MxcProcess $pwsh -ArgumentList '-NoProfile', '-File', "$work/agent.ps1" -MxcPolicy $file -Wait -RedirectStandardOutput "$work/agent-out.txt"
        "$work/agent-ran.txt" | Should -Exist
        Get-Content -Raw "$work/agent-out.txt" | Should -Not -Match 'TOPSECRET'
    }
}
