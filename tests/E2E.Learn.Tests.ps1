# Spec end-to-end example E2E-02: find out what a module needs, then grant it. A learning run imports the module and calls
# it inside the block, recording a file-read denial; the file grant is added and the network declined; the call then
# succeeds under the updated policy. Recording denials is a Windows process-container capability (the spec says learning is
# unavailable on other backends), so the recording step is gated to Windows; the grant-then-succeed half and the upload
# block run on every backend. MXC 1.3.0 blocks a contained connection but records no network denial (D49), so the spec's
# network would-be-denial is declined from a hand-built list, not learned.
BeforeAll {
    Import-Module "$PSScriptRoot/helpers/MxcTest.psm1" -Force
    # PSMCX p/9#28: dot-source (not import) so container-start audit records stay in memory; it imports $env:MXC_TEST_MODULE.
    . (Join-Path (Split-Path $PSScriptRoot) src/Runtime/tests/CollectAudit.ps1)
    $script:root = (New-Item -ItemType Directory (Join-Path ([IO.Path]::GetTempPath()) "e2e02-$([guid]::NewGuid().ToString('n').Substring(0,8))")).FullName
    $script:oldCache = $env:XDG_CACHE_HOME, $env:LOCALAPPDATA
    if ($IsWindows) { $env:LOCALAPPDATA = Join-Path $root cache } else { $env:XDG_CACHE_HOME = Join-Path $root cache }
    # Isolate the policy store so Register-MxcPolicy never touches the real user store.
    $flags = [Reflection.BindingFlags]'NonPublic,Static'
    $store = [Microsoft.PowerShell.Mxc.MergeMxcPolicyCommand].Assembly.GetType('Microsoft.PowerShell.Mxc.PolicyStore', $true)
    foreach ($s in 'User', 'Machine') { $store.GetProperty("${s}RootOverride", $flags).SetValue($null, (Join-Path $root "store$s")) }

    $script:coolMod = Install-MxcTestFixture CoolTools -Destination (Join-Path $root modules)   # the CoolTools.psd1 path
    $script:cooltools = Split-Path $coolMod
    $script:data = (New-Item -ItemType Directory (Join-Path $root data)).FullName       # not granted at first
    $script:infile = Join-Path $data in.txt; Set-Content $infile 'hello'
    $script:work = (New-Item -ItemType Directory (Join-Path $root work)).FullName
    $script:server = Join-Path (Split-Path $env:MXC_TEST_MODULE) container
    $script:service = [Microsoft.PowerShell.Mxc.MxcServices]::Get[Microsoft.PowerShell.Mxc.IMxcSessionService]()
    function New-Base { New-MxcPolicy -Name Untrusted -ForPowerShell | Add-MxcFileRule -ReadOnly $cooltools, $server -ReadWrite $work }
    function New-Denial($Resource, $Type = 'file', $Access = 'read') { [Microsoft.PowerShell.Mxc.MxcDenial]::new($Resource, $Type, $Access, 1, $null) }
}
AfterAll {
    Get-Module CoolTools | Remove-Module -ErrorAction Ignore
    if ($service) { foreach ($s in $service.Sessions) { $s.Dispose() } }
    $env:XDG_CACHE_HOME, $env:LOCALAPPDATA = $oldCache
    Remove-Item $root -Recurse -Force -ErrorAction Ignore
}

Describe 'E2E-02: learn what a module needs, then grant it' {
    It 'records the once-denied file read of a module imported by name and called in the learning block (Windows)' -Skip:(-not $IsWindows) {
        # Learning keeps containment on (no -Permissive, as the spec learns): the read of the ungranted in.txt is blocked,
        # its terminating error becomes a warning, and the file denial is still returned. The spec imports CoolTools by name,
        # so put the fixture's folder on the container's module path first.
        $w = @()
        $recorded = @(Invoke-MxcLearning -MxcPolicy (New-Base) -WorkingDirectory $work -WarningVariable w -WarningAction SilentlyContinue {
                $env:PSModulePath += [IO.Path]::PathSeparator + $using:cooltools
                Import-Module CoolTools
                Convert-Thing -Path $using:infile
            })
        $fileDenials = @($recorded | Where-Object ResourceType -EQ file)
        $fileDenials.Resource | Should -Contain $infile                                    # the read was recorded
        ($fileDenials | Where-Object Resource -EQ $infile).AccessType | Should -Contain 'read'
        $w.Count | Should -BeGreaterThan 0                                                  # the blocked read surfaced as a warning
    }
    It 'reports learning unavailable where MXC records no denials (not Windows)' -Skip:$IsWindows {
        $err = $null
        try { Invoke-MxcLearning -MxcPolicy (New-Base) -WorkingDirectory $work { 1 } } catch { $err = $_ }
        $err.FullyQualifiedErrorId | Should -BeLike 'MxcLearningUnavailable,*'
    }
    It 'blocks a contained upload of a granted file, with no network record expected (D49)' {
        # The read is granted so the upload has data; no egress and no host loopback, so the connection cannot be made.
        # MXC 1.3.0 blocks it but writes no network denial (D49), so containment is judged by the host's own listener.
        $listener = Start-MxcTestListener
        $port = $listener.Port
        try {
            $policy = New-Base | Add-MxcFileRule -ReadOnly $infile
            $r = Invoke-MxcCommand -MxcPolicy $policy -WorkingDirectory $work {
                $text = Get-Content -LiteralPath $using:infile -Raw
                $up = try { $c = [Net.Sockets.TcpClient]::new('127.0.0.1', $using:port); $c.Close(); 'connected' } catch { 'blocked' }
                [pscustomobject]@{ Text = $text.Trim(); Upload = $up }
            }
            $r.Text | Should -Be hello          # the granted read succeeded inside the container
            $r.Upload | Should -Be blocked       # the upload could not connect
            $listener.Pending() | Should -BeFalse   # and nothing reached the host listener
        }
        finally { $listener.Stop() }
    }
    It 'grants the file read, declines the network, and the call then succeeds under the updated policy' {
        # The denials the learning run would record; the network one is hand-built because MXC records none (D49).
        $denials = @((New-Denial $infile file read), (New-Denial 'tcp://203.0.113.10:443' network unknown))
        $granted = $denials | Where-Object ResourceType -EQ file | Update-MxcPolicy (New-Base) -Confirm:$false
        $granted.ReadOnlyPaths | Should -Contain $infile     # the file was granted
        $granted.EgressAllow.Count | Should -Be 0            # the network was declined
        $granted | Register-MxcPolicy -Force
        # Under the updated policy the module reads the once-denied file (no -Upload, so no network is needed).
        $null = Import-MxcModule $cooltools -MxcPolicy $granted -WarningAction SilentlyContinue
        Push-Location $work
        try { (Convert-Thing -Path $infile).Text | Should -Be HELLO }
        finally { Pop-Location }
    }
}
