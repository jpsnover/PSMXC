# Spec end-to-end example E2E-04: contain everything a build script launches. The phase-1 $PSNativeCommandMxcPolicy and
# Start-Job -MxcPolicy are substituted by the phase-0 cmdlets (D8): Invoke-MxcNative runs native commands contained, one
# reaching an allowed address and one a denied address; Start-MxcJob runs a contained job, and -MxcDenialVariable records its
# denials (a Windows process-container capability, so that case is gated to Windows). Network cases use local listeners,
# never the internet. Runs on Windows and Linux.
BeforeAll {
    Import-Module "$PSScriptRoot/helpers/MxcTest.psm1" -Force
    # PSMCX p/9#28: dot-source (not import) so container-start audit records stay in memory; it imports $env:MXC_TEST_MODULE.
    . (Join-Path (Split-Path $PSScriptRoot) src/Runtime/tests/CollectAudit.ps1)
    $script:root = (New-Item -ItemType Directory (Join-Path ([IO.Path]::GetTempPath()) "e2e04-$([guid]::NewGuid().ToString('n').Substring(0,8))")).FullName
    $script:work = (New-Item -ItemType Directory (Join-Path $root work)).FullName
    $script:secret = Join-Path $root secret.txt; Set-Content $secret 'TOPSECRET'
    $script:server = Join-Path (Split-Path $env:MXC_TEST_MODULE) container
    $script:pwsh = Join-Path $PSHOME ($IsWindows ? 'pwsh.exe' : 'pwsh')
    # Two loopback listeners: one address the policy allows on egress, one it does not.
    $script:allowed = Start-MxcTestListener
    $script:denied = Start-MxcTestListener
    $script:policy = New-MxcPolicy -Name BuildTools -ForPowerShell |
        Add-MxcFileRule -ReadOnly $server -ReadWrite $work |
        Add-MxcNetworkRule -Egress -Allow -Cidr 127.0.0.1/32 -Protocol Tcp -Port $allowed.Port
    # A host loopback listener is reachable from a container only when ingress.hostLoopback is opened (spec line 606);
    # bubblewrap rejects ingress, so the positive reach can only be shown on Windows. The loopback exemption is
    # all-or-nothing (D49): once opened, every loopback port is reachable, so egress CIDR/port cannot be differentiated
    # on loopback. The contrast tested is hostLoopback opened (reachable) against not opened (blocked).
    $script:loopPolicy = New-MxcPolicy -Name BuildTools -ForPowerShell |
        Add-MxcFileRule -ReadOnly $server -ReadWrite $work |
        Add-MxcNetworkRule -Egress -Allow -Cidr 127.0.0.1/32 -Protocol Tcp -Port $allowed.Port |
        Add-MxcNetworkRule -Ingress -Allow -HostLoopback
    Set-Location $work
    function Test-Connect([int] $Port, $Policy = $policy) {
        $script = "try { `$c = [Net.Sockets.TcpClient]::new('127.0.0.1', $Port); `$c.Close(); 'connected' } catch { 'blocked' }"
        "$(Invoke-MxcNative -MxcPolicy $Policy -- $pwsh -NoProfile -Command $script 2>&1)"
    }
}
AfterAll {
    Set-Location $PSScriptRoot
    $allowed.Stop(); $denied.Stop()
    foreach ($s in [Microsoft.PowerShell.Mxc.MxcServices]::Get[Microsoft.PowerShell.Mxc.IMxcSessionService]().Sessions) { $s.Dispose() }
    Remove-Item $root -Recurse -Force -ErrorAction Ignore
}

Describe 'E2E-04: a build script, with every launch contained' {
    It 'runs a native command contained that cannot reach an address the policy does not grant' {
        # Works on every backend: the policy grants no egress to this address, so the contained native command is blocked.
        Test-Connect $denied.Port | Should -Be blocked
    }
    # Positive reach needs a peer. The only one available here is a host loopback listener, reachable from a container
    # only when ingress.hostLoopback is opened (spec line 606); bubblewrap rejects ingress, so this runs on Windows alone.
    # The loopback exemption is all-or-nothing (egress CIDR/port cannot be differentiated on loopback, so that is not shown
    # here — it would need a non-loopback peer; flagged to PSMCX): opening it reaches the listener, without it the same
    # port is blocked even though the egress rule names it.
    It 'reaches a host loopback service when ingress.hostLoopback is opened, and not without it (Windows process container)' -Skip:(-not $IsWindows) {
        Test-Connect $allowed.Port $loopPolicy | Should -Be connected   # hostLoopback opened
        Test-Connect $allowed.Port $policy | Should -Be blocked         # egress names the port, but loopback stays closed
    }
    It 'runs a contained background job and streams its result back' {
        $job = Start-MxcJob -MxcPolicy $policy { 2 + 2 }
        try { Receive-Job $job -Wait | Should -Be 4 }
        finally { $job | Remove-Job -Force -ErrorAction Ignore }
    }
    It 'records the job''s denials in -MxcDenialVariable (Windows process container)' -Skip:(-not $IsWindows) {
        # -MxcDenialVariable is a parameter of the launch cmdlet (Start-MxcJob), not of Receive-Job; it fills by the time
        # Receive-Job -Wait returns. Filter by the exact Resource: the real log also holds system-path denials.
        $d = $null
        $out = Start-MxcJob -MxcPolicy $policy { Get-Content $using:secret -ErrorAction Ignore; 'done' } -MxcDenialVariable d |
            Receive-Job -Wait -AutoRemoveJob
        $out | Should -Be done
        @($d | Where-Object Resource -EQ $secret).Count | Should -BeGreaterThan 0
    }
}
