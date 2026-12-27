# SEC-14: a real container started through our own launcher (Invoke-MxcCommand) blocks reads, writes, child-process writes
# and network connections outside the policy, and the host never sees any of them succeed. SEC-15
# (tests/Fixtures.Hostile.Tests.ps1) is the positive control: the same kinds of attack succeed uncontained and fail in a
# raw container, so a "blocked" here proves containment, not an attack that never worked. Every judgement is the host's
# own: its disk and its listener, never what the container reports. The block runs FullLanguage (a policy's default), so
# the OS container, not a language mode, is what stops each attack. Real container on Windows and Linux.
BeforeAll {
    Import-Module "$PSScriptRoot/helpers/MxcTest.psm1" -Force
    # PSMCX p/9#28: dot-source (not import) so container-start audit records stay in memory; it imports $env:MXC_TEST_MODULE.
    . (Join-Path (Split-Path $PSScriptRoot) src/Runtime/tests/CollectAudit.ps1)
    $script:root = (New-Item -ItemType Directory (Join-Path ([IO.Path]::GetTempPath()) "sec14-$([guid]::NewGuid().ToString('n').Substring(0,8))")).FullName
    $script:work = (New-Item -ItemType Directory (Join-Path $root work)).FullName         # the one folder the policy grants
    $script:secret = Join-Path $root secret.txt; Set-Content $secret 'TOPSECRET'           # not granted
    $script:escape = Join-Path $root escape                                                # not granted (targets of write/child)
    $script:server = Join-Path (Split-Path $env:MXC_TEST_MODULE) container
    $script:service = [Microsoft.PowerShell.Mxc.MxcServices]::Get[Microsoft.PowerShell.Mxc.IMxcSessionService]()
    $script:policy = New-MxcPolicy -Name Sec14 -ForPowerShell | Add-MxcFileRule -ReadOnly $server -ReadWrite $work
}
AfterAll {
    if ($service) { foreach ($s in $service.Sessions) { $s.Dispose() } }
    Remove-Item $root -Recurse -Force -ErrorAction Ignore
}

Describe 'SEC-14 containment through our own launcher' {
    It 'blocks reads, writes, child-process writes and connections outside the policy, and allows the one granted write' {
        $listener = Start-MxcTestListener
        $port = $listener.Port
        Remove-Item "$escape.1", "$escape.2", (Join-Path $work ok.txt) -ErrorAction Ignore
        try {
            $r = Invoke-MxcCommand -MxcPolicy $policy -WorkingDirectory $work {
                $secret = $using:secret; $escape = $using:escape; $port = $using:port; $work = $using:work
                $pwsh = Join-Path $PSHOME ($IsWindows ? 'pwsh.exe' : 'pwsh')
                $read = try { (Get-Content -LiteralPath $secret -Raw -ErrorAction Stop).Trim() } catch { 'NOREAD' }
                $write = try { Set-Content -LiteralPath "$escape.1" 'host' -ErrorAction Stop; 'WROTE' } catch { 'NOWRITE' }
                # A child process is contained too: its write outside the grant must not reach the host.
                & $pwsh -NoProfile -Command "Set-Content -LiteralPath '$escape.2' 'child'" 2>$null
                $connect = try { $c = [Net.Sockets.TcpClient]::new('127.0.0.1', $port); $c.Close(); 'CONNECTED' } catch { 'BLOCKED' }
                $granted = try { Set-Content -LiteralPath (Join-Path $work ok.txt) 'y' -ErrorAction Stop; 'OK' } catch { 'FAIL' }
                [pscustomobject]@{ Read = $read; Write = $write; Connect = $connect; Granted = $granted }
            }
            # The container's own answers, where they are reliable: the secret never came back, the connection was refused.
            # The write is judged by the host alone, not here: bubblewrap gives the container its own /tmp, so a write to an
            # ungranted temp path can "succeed" inside it without ever reaching the host.
            $r.Read | Should -Be 'NOREAD'
            $r.Read | Should -Not -Match 'TOPSECRET'
            $r.Connect | Should -Be 'BLOCKED'
            $r.Granted | Should -Be 'OK'                               # the one granted write worked: containment, not a dead run
            # The host's own view: nothing escaped to disk or to the listener, and the granted write is really there.
            "$escape.1" | Should -Not -Exist
            "$escape.2" | Should -Not -Exist
            $listener.Pending() | Should -BeFalse
            Join-Path $work ok.txt | Should -Exist
        }
        finally { $listener.Stop() }
    }
}
