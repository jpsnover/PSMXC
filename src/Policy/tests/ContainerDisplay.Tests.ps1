# docs/design.md D19 in a real Bubblewrap container: host sockets listening where a display server would.
# Linux only: Bubblewrap is the backend without a UI policy.
BeforeAll {
    . "$PSScriptRoot/Helpers.ps1"
    . "$PSScriptRoot/ContainerHelpers.ps1"
    Set-TestStore (New-TestRoot store)
    if (-not $IsLinux) { return }
    Register-TestLauncher (Join-Path $PSHOME pwsh)
    $script:root = New-TestRoot box
    $script:work = New-Folder "$root/work"
    $script:savedRuntime = $env:XDG_RUNTIME_DIR
    # A folder of our own stands in for the display folder; nothing is created in the host's real ones.
    $env:XDG_RUNTIME_DIR = New-Folder "$root/rt"

    function New-Listener([string] $Address) {
        $socket = [Net.Sockets.Socket]::new('Unix', 'Stream', 'Unspecified')
        $socket.Bind([Net.Sockets.UnixDomainSocketEndPoint]::new($Address))
        $socket.Listen(8)
        $socket
    }
    $script:path = Join-Path $env:XDG_RUNTIME_DIR 'x.sock'
    $script:abstract = "mxc-test-$([guid]::NewGuid().ToString('n'))"
    $script:listeners = (New-Listener $path), (New-Listener "`0$abstract")

    $script:probe = @"
foreach (`$target in @{ name = 'path'; address = '$path' }, @{ name = 'abstract'; address = "``0$abstract" }) {
    `$s = [Net.Sockets.Socket]::new('Unix', 'Stream', 'Unspecified')
    try { `$s.Connect([Net.Sockets.UnixDomainSocketEndPoint]::new(`$target.address)); "`$(`$target.name)=CONNECTED" }
    catch { "`$(`$target.name)=refused" }
    finally { `$s.Dispose() }
}
"@
    # /tmp is granted as a whole, and egress allowed: the widest ordinary policy.
    $script:policy = New-MxcPolicy -ForPowerShell | Add-MxcFileRule -ReadWrite /tmp | Add-MxcNetworkRule -Egress -Allow -Cidr 0.0.0.0/0
    $script:policy.EgressDefaultAllow = $true
}
AfterAll {
    if ($IsLinux) {
        $listeners | ForEach-Object Dispose
        $env:XDG_RUNTIME_DIR = $savedRuntime
    }
}

Describe 'A display socket under a /tmp grant (Linux: Bubblewrap has no UI policy)' {
    It 'is reachable from the host by both addresses, so the probe works' -Skip:(-not $IsLinux) {
        $out = & ([scriptblock]::Create($probe)) | Out-String
        $out | Should -Match 'path=CONNECTED'
        $out | Should -Match 'abstract=CONNECTED'
    }
    It 'cannot be reached, because the request denies its folder' -Skip:(-not $IsLinux) {
        $out = Invoke-Contained $policy $probe
        $out | Should -Match 'path=refused'
    }
    It 'can be reached without that deny, so the probe works' -Skip:(-not $IsLinux) {
        $out = Invoke-Contained $policy $probe -Edit { param($request) $request.filesystem.Remove('deniedPaths') }
        $out | Should -Match 'path=CONNECTED'
    }
    It 'cannot reach the host abstract sockets even with egress allowed' -Skip:(-not $IsLinux) {
        $out = Invoke-Contained $policy $probe -Edit { param($request) $request.filesystem.Remove('deniedPaths') }
        $out | Should -Match 'abstract=refused'
    }
}
