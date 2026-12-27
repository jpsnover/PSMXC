# The sections the model carries without modelling: lifecycle and the proxy in a merge (t/39), and
# processContainer.filesystem.enumeratePaths in a merge and in validation (t/41).
BeforeAll {
    . "$PSScriptRoot/Helpers.ps1"
    Set-TestStore (New-TestRoot store)
    $script:root = New-TestRoot sections
    $script:x = New-Folder "$root/x"
    $script:below = New-Folder "$x/below"
    $script:y = New-Folder "$root/y"

    function New-Section([string] $Name, $Value, [hashtable] $Rules = @{}) {
        $policy = New-MxcPolicy
        if ($Rules.Count) { $policy = $policy | Add-MxcFileRule @Rules }
        if ($null -ne $Value) { $policy.ExtensionJson[$Name] = ConvertTo-Json $Value -Depth 10 -Compress }
        $policy
    }
    function New-Listing([string[]] $Paths, [hashtable] $Rules = @{}) {
        New-Section processContainer ($Paths ? @{ filesystem = @{ enumeratePaths = @($Paths) } } : $null) $Rules
    }
    function Get-Listing($Policy) {
        if (-not $Policy.ExtensionJson.ContainsKey('processContainer')) { return }
        (ConvertTo-Hashtable $Policy.ExtensionJson['processContainer']).filesystem.enumeratePaths | Sort-Object
    }
    function Get-Lifecycle($Left, $Right, [string] $Mode = 'Intersect') {
        $r = (New-Section lifecycle $Left), (New-Section lifecycle $Right) | Merge-MxcPolicy -Mode $Mode
        ConvertTo-Hashtable $r.ExtensionJson['lifecycle']
    }
}

Describe 'lifecycle in a merge' {
    It 'takes a missing destroyOnExit as true' {
        (Get-Lifecycle @{ destroyOnExit = $false } $null).destroyOnExit | Should -BeTrue
        (Get-Lifecycle $null @{ destroyOnExit = $false }).destroyOnExit | Should -BeTrue
        (Get-Lifecycle @{ destroyOnExit = $false } @{ destroyOnExit = $false }).destroyOnExit | Should -BeFalse
        (Get-Lifecycle @{ destroyOnExit = $false } $null Union).destroyOnExit | Should -BeFalse
        (Get-Lifecycle @{ destroyOnExit = $true } $null Union).destroyOnExit | Should -BeTrue
    }
    It 'takes a missing preservePolicy as false' {
        (Get-Lifecycle @{ preservePolicy = $true } $null).preservePolicy | Should -BeFalse
        (Get-Lifecycle @{ preservePolicy = $true } $null Union).preservePolicy | Should -BeTrue
    }
}

Describe 'A proxy in a merge' {
    BeforeAll {
        $script:proxy = @{ networkProxy = 'http://127.0.0.1:8080' }
        function New-Proxied { New-Section runtimeConfig $proxy }
        # Both orders must give the same answer.
        function Merge-Both($A, $B, [string] $Mode = 'Intersect') { ($A, $B | Merge-MxcPolicy -Mode $Mode), ($B, $A | Merge-MxcPolicy -Mode $Mode) }
    }
    It 'survives beside a side with no limit on egress' {
        $open = New-MxcPolicy; $open.EgressDefaultAllow = $true
        foreach ($r in Merge-Both (New-Proxied) $open) {
            (ConvertTo-Hashtable $r.ExtensionJson['runtimeConfig']).networkProxy | Should -Be $proxy.networkProxy
            $r.EgressDefaultAllow | Should -BeFalse
        }
    }
    It 'leaves no way out beside a side that <Name>' -ForEach @(
        @{ Name = 'allows nothing'; Change = { } }
        @{ Name = 'allows some addresses'; Change = { $args[0].EgressAllow.Add([Microsoft.PowerShell.Mxc.MxcNetworkRule]::new('10.0.0.0/8', [NullString]::Value, $null, [NullString]::Value)) } }
        @{ Name = 'denies some addresses'; Change = { $args[0].EgressDefaultAllow = $true; $args[0].EgressDeny.Add([Microsoft.PowerShell.Mxc.MxcNetworkRule]::new('10.0.0.0/8', [NullString]::Value, $null, [NullString]::Value)) } }
    ) {
        $other = New-MxcPolicy; & $Change $other
        # The proxy side allows everything directly, so without its proxy it would be the looser side.
        $proxied = New-Proxied; $proxied.EgressDefaultAllow = $true
        foreach ($r in Merge-Both $proxied $other) {
            $r.ExtensionJson.ContainsKey('runtimeConfig') | Should -BeFalse
            $r.EgressDefaultAllow | Should -BeFalse
            $r.EgressAllow.Count | Should -Be 0
        }
    }
    It 'is kept when both sides have it, and by a union' {
        foreach ($r in (Merge-Both (New-Proxied) (New-Proxied)) + (Merge-Both (New-Proxied) (New-MxcPolicy) Union)) {
            $r.ExtensionJson.ContainsKey('runtimeConfig') | Should -BeTrue
        }
    }
    It 'is refused when the two differ' {
        $b = New-Section runtimeConfig @{ networkProxy = 'http://127.0.0.1:9' }
        foreach ($mode in 'Intersect', 'Union') {
            Assert-Refused { (New-Proxied), $b | Merge-MxcPolicy -Mode $mode } MxcMergeConflict 'runtimeConfig'
        }
    }
}

Describe 'enumeratePaths in a merge' {
    It 'intersects to what both let be listed, the deeper path winning' {
        Get-Listing ((New-Listing $x, $y), (New-Listing $below) | Merge-MxcPolicy) | Should -Be $below
        Get-Listing ((New-Listing $below), (New-Listing $x, $y) | Merge-MxcPolicy) | Should -Be $below
    }
    It 'counts a read grant on the other side as letting a folder be listed' {
        $r = (New-Listing $x, $y), (New-Listing @() @{ ReadOnly = $x }) | Merge-MxcPolicy
        Get-Listing $r | Should -Be $x
        $r.ReadOnlyPaths | Should -BeNullOrEmpty
    }
    It 'drops the section when nothing is left' {
        $r = (New-Listing $x), (New-Listing $y) | Merge-MxcPolicy
        $r.ExtensionJson.ContainsKey('processContainer') | Should -BeFalse
    }
    It 'drops what the other side denies, in <Mode>' -ForEach @(@{ Mode = 'Intersect' }, @{ Mode = 'Union' }) {
        $deny = New-Listing $x @{ Deny = $x }
        foreach ($pair in @((New-Listing $below), $deny), @($deny, (New-Listing $below))) {
            Get-Listing ($pair | Merge-MxcPolicy -Mode $Mode) | Should -Not -Contain $below
        }
    }
    It 'unions the two lists' {
        Get-Listing ((New-Listing $x), (New-Listing $y) | Merge-MxcPolicy -Mode Union) | Should -Be $x, $y
        Get-Listing ((New-Listing $x), (New-MxcPolicy) | Merge-MxcPolicy -Mode Union) | Should -Be $x
    }
}

Describe 'enumeratePaths validation' {
    BeforeAll {
        function Import-Listing($Filesystem) {
            $file = Join-Path $root 'listing.mxc.json'
            @{ version = '1.0.0'; processContainer = @{ filesystem = $Filesystem } } | ConvertTo-Json -Depth 10 | Set-Content $file
            Import-MxcPolicy $file
        }
    }
    It 'accepts absolute paths and keeps them through export' {
        $p = Import-Listing @{ enumeratePaths = @($x) }
        $p | Export-MxcPolicy -Path "$root/out.mxc.json"
        Get-Listing (Import-MxcPolicy "$root/out.mxc.json") | Should -Be $x
    }
    It 'refuses <Name>, naming the entry' -ForEach @(
        @{ Name = 'a volume root'; Path = { [IO.Path]::GetPathRoot($HOME) } }
        @{ Name = 'a relative path'; Path = { 'some/folder' } }
        @{ Name = 'a value that is not text'; Path = { 7 } }
    ) {
        $bad = & $Path
        Assert-Refused { Import-Listing @{ enumeratePaths = @($x, $bad) } } MxcInvalidPolicy 'processContainer.filesystem.enumeratePaths[1]'
    }
    It 'refuses a share of this machine (Windows)' -Skip:(-not $IsWindows) {
        Assert-Refused { Import-Listing @{ enumeratePaths = @('\\localhost\C$\Users') } } MxcInvalidPolicy 'processContainer.filesystem.enumeratePaths[0]'
    }
    It 'refuses a value that is not an array' {
        Assert-Refused { Import-Listing @{ enumeratePaths = $x } } MxcInvalidPolicy 'processContainer.filesystem'
    }
}

# Enumeration rules are recursive in the process container, and one below a deny lists the denied names.
Describe 'enumeratePaths in a container (Windows: only the process container has them)' {
    BeforeAll {
        if (-not $IsWindows) { return }
        . "$PSScriptRoot/ContainerHelpers.ps1"
        Register-TestLauncher (Join-Path $PSHOME 'pwsh.exe')
        $script:work = New-Folder "$root/work"
        Set-Content "$below/listed-name.txt" BODY-7Q
        # Errors quote the script, so it names neither the file nor what is in it.
        $script:look = "Get-ChildItem -LiteralPath '$below' -Name; Get-ChildItem -LiteralPath '$below' -File | Get-Content; 'DONE'"
        function New-Contained([string[]] $Paths, [hashtable] $Rules = @{}) {
            $policy = New-MxcPolicy -ForPowerShell | Add-MxcFileRule -ReadWrite $work
            if ($Rules.Count) { $policy = $policy | Add-MxcFileRule @Rules }
            if ($Paths) { $policy.ExtensionJson['processContainer'] = @{ filesystem = @{ enumeratePaths = @($Paths) } } | ConvertTo-Json -Depth 5 -Compress }
            $policy
        }
    }
    It 'lists names and no content, so the probe works' -Skip:(-not $IsWindows) {
        $out = Invoke-Contained (New-Contained $below) $look
        $out | Should -Match 'listed-name'
        $out | Should -Not -Match 'BODY-7Q'
    }
    It 'lists nothing after <Mode> with a policy that denies the folder above' -Skip:(-not $IsWindows) -ForEach @(@{ Mode = 'Intersect' }, @{ Mode = 'Union' }) {
        $merged = (New-Contained $below), (New-Contained @() @{ Deny = $x }) | Merge-MxcPolicy -Mode $Mode
        $out = Invoke-Contained $merged $look
        $out | Should -Match 'DONE'
        $out | Should -Not -Match 'listed-name'
    }
}

Describe 'A Windows build that cannot (Windows: the probe is the process container one)' {
    BeforeAll {
        if (-not $IsWindows) { return }
        # A stand-in for the executor's --probe answer only. It cannot launch anything.
        $fake = Join-Path $root 'probe.cmd'
        Set-Content $fake '@echo {"probes":{"baseContainerSupportsDenyPaths":false,"baseContainerSupportsIngressHostLoopbackAllow":false}}'
        $script:saved = $env:MXC_EXEC_PATH
        $env:MXC_EXEC_PATH = $fake
    }
    AfterAll { if ($IsWindows) { $env:MXC_EXEC_PATH = $saved } }
    It 'deny paths or allow host loopback reports both as not enforced' -Skip:(-not $IsWindows) {
        $p = New-MxcPolicy -Containment ProcessContainer | Add-MxcFileRule -Deny $x
        $p.HostLoopbackAllow = $true
        $gaps = @($Service.GetEnforcementGaps($p))
        ($gaps | Where-Object Field -EQ 'filesystem.deniedPaths').Reason | Should -Match 'cannot deny paths'
        ($gaps | Where-Object Field -EQ 'network.ingress.hostLoopback').Reason | Should -Match 'cannot allow host loopback'
    }
}
