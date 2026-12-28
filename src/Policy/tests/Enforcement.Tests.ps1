BeforeAll {
    . "$PSScriptRoot/Helpers.ps1"
    Set-TestStore (New-TestRoot store)
    $script:root = New-TestRoot work
    function Get-Gaps($Policy, $Backend) { @(($Policy | Test-MxcPolicy -Backend $Backend).Gaps | ForEach-Object Field) }
    function New-Everything {
        $p = New-MxcPolicy | Add-MxcFileRule -Deny (Join-Path $root d) |
            Add-MxcNetworkRule -Egress -Allow -Cidr 10.0.0.0/8 -Port 443 |
            Add-MxcNetworkRule -Egress -Deny -Cidr 10.1.0.0/16 |
            Add-MxcNetworkRule -Ingress -Allow | Add-MxcNetworkRule -Ingress -Allow -HostLoopback
        $p.Capabilities.Add('internetClient')
        $p
    }
    $script:native = $IsWindows ? 'ProcessContainer' : $IsMacOS ? 'Seatbelt' : 'Bubblewrap'
}

Describe 'Test-MxcPolicy: what each backend will not enforce' {
    It 'lists the Linux gaps of Bubblewrap' {
        $gaps = Get-Gaps (New-Everything) Bubblewrap
        $gaps | Should -Contain 'network.ingress.default'
        $gaps | Should -Contain 'network.ingress.hostLoopback'
        $gaps | Should -Contain 'processContainer.capabilities'
    }
    It 'lists the macOS gaps of Seatbelt' {
        $gaps = Get-Gaps (New-Everything) Seatbelt
        foreach ($field in 'network.egress.allow', 'network.egress.deny', 'network.ingress.default', 'network.ingress.hostLoopback', 'processContainer.capabilities') {
            $gaps | Should -Contain $field
        }
        $gaps | Should -Not -Contain 'ui.clipboard'
    }
    It 'says Seatbelt loses a grant under a denied folder, and no other process backend does' {
        $p = New-MxcPolicy | Add-MxcFileRule -Deny (Join-Path $root d) -ReadOnly (Join-Path $root d e) -ReadWrite (Join-Path $root d f)
        $gaps = Get-Gaps $p Seatbelt
        $gaps | Should -Contain 'filesystem.readonlyPaths'
        $gaps | Should -Contain 'filesystem.readwritePaths'
        Get-Gaps $p ProcessContainer | Should -Not -Contain 'filesystem.readonlyPaths'
        Get-Gaps $p Bubblewrap | Should -Not -Contain 'filesystem.readonlyPaths'
    }
    It 'says a session container cannot restrict the network or the UI' {
        $gaps = Get-Gaps (New-MxcPolicy) IsolationSession
        foreach ($field in 'network.egress.default', 'network.ingress.default', 'network.ingress.hostLoopback', 'ui.disable', 'ui.clipboard', 'ui.injection') {
            $gaps | Should -Contain $field
        }
    }
    It 'reports UI and network gaps for <Backend>' -ForEach @(
        # WSL containers enforce TCP rules; the allow rule here names no protocol.
        @{ Backend = 'Wslc'; Network = 'network.egress.allow' }
        @{ Backend = 'Lxc'; Network = 'network.egress' }
    ) {
        $gaps = Get-Gaps (New-Everything) $Backend
        $gaps | Should -Contain $Network
        $gaps | Should -Contain 'ui.clipboard'
    }
    It 'reports a section that belongs to another backend' {
        $p = New-MxcPolicy; $p.ExtensionJson['seatbelt'] = '{"nestedPty":true}'
        Get-Gaps $p ProcessContainer | Should -Contain 'seatbelt'
    }
    It 'reports every backend with All, one result each' {
        $results = @(New-MxcPolicy -Name N | Test-MxcPolicy -Backend All)
        $results.Backend | Should -Be 'processcontainer', 'bubblewrap', 'seatbelt', 'lxc', 'isolation_session', 'wslc', 'microvm'
        $results[0].Name | Should -Be N
    }
}

Describe 'Test-MxcPolicy with the real executor' {
    It 'accepts a good policy for this OS with no gaps' {
        $p = New-MxcPolicy | Add-MxcFileRule -ReadOnly $root | Add-MxcNetworkRule -Egress -Allow -Cidr 10.0.0.0/8 -Port 443
        $r = $p | Test-MxcPolicy
        $r.Backend | Should -Be $native.ToLowerInvariant()
        $r.CheckedByMxc | Should -BeTrue
        $r.MxcCheck | Should -Match '^Checked by MXC'
        $r.Error | Should -BeNullOrEmpty
        $r.IsValid | Should -BeTrue
        $r.Gaps | Should -BeNullOrEmpty
        $r.IsEnforced | Should -BeTrue
    }
    It 'returns what the executor refuses' {
        # Only the executor knows this field is unknown.
        $p = New-MxcPolicy; $p.ExtensionJson['lifecycle'] = '{"surprise":true}'
        $r = $p | Test-MxcPolicy
        $r.IsValid | Should -BeFalse
        $r.Error | Should -Match 'surprise'
        $r.CheckedByMxc | Should -BeTrue
    }
    It 'warns that Bubblewrap cannot start with a grant on a missing path (Linux)' -Skip:(-not $IsLinux) {
        (New-MxcPolicy | Add-MxcFileRule -ReadOnly (Join-Path $root nothere) | Test-MxcPolicy).Warnings | Should -BeLike '*does not exist*'
    }
    It 'agrees with the executor that Bubblewrap refuses ingress (Linux)' -Skip:(-not $IsLinux) {
        $r = New-MxcPolicy | Add-MxcNetworkRule -Ingress -Allow | Test-MxcPolicy
        $r.IsValid | Should -BeFalse
        $r.Error | Should -Match 'ingress'
        $r.Gaps.Field | Should -Contain 'network.ingress.default'
    }
    It 'reports a containment this OS does not have (Windows)' -Skip:(-not $IsWindows) {
        $r = New-MxcPolicy -Containment Bubblewrap | Test-MxcPolicy
        $r.CheckedByMxc | Should -BeFalse
        (Get-Gaps (New-MxcPolicy -Containment Bubblewrap) Bubblewrap) | Should -BeNullOrEmpty
        @($Service.GetEnforcementGaps((New-MxcPolicy -Containment Bubblewrap)).Field) | Should -Contain 'containment'
    }
    It 'returns a malformed policy as an invalid result naming the field' {
        $p = New-MxcPolicy; $p.ReadOnlyPaths.Add('relative')
        $r = $p | Test-MxcPolicy
        $r.IsValid | Should -BeFalse
        $r.ErrorField | Should -BeLike 'filesystem.readonlyPaths*'
    }
    It 'errors on a name that does not exist' {
        Assert-Refused { Test-MxcPolicy NoSuchPolicy } MxcPolicyNotFound
    }
    It 'warns about a grant inside a denied path and a writable policy store' {
        $null = New-Folder (Join-Path $root d e)
        $p = New-MxcPolicy | Add-MxcFileRule -Deny (Join-Path $root d) -ReadOnly (Join-Path $root d e) -ReadWrite (Split-Path $root)
        $r = $p | Test-MxcPolicy
        $r.Warnings | Should -HaveCount 5    # also a rename warning for each rule, and both stores
        ($r.Warnings -join ' ') | Should -Match 'more specific rule wins'
        ($r.Warnings -join ' ') | Should -Match 'policy store'
    }
}

Describe 'Without the MXC executor (the module does not ship it)' {
    BeforeAll {
        $script:saved = $env:MXC_EXEC_PATH
        $env:MXC_EXEC_PATH = $null
    }
    AfterAll { $env:MXC_EXEC_PATH = $saved }

    It 'still runs our checks and says plainly that MXC has not checked' {
        $w = @()
        $r = New-MxcPolicy | Add-MxcFileRule -ReadOnly $root | Test-MxcPolicy -WarningVariable w -WarningAction SilentlyContinue
        $r.CheckedByMxc | Should -BeFalse
        $r.MxcCheck | Should -Match 'Not checked by MXC.*not found'
        "$w" | Should -Match 'Not checked by MXC'
        $r.IsValid | Should -BeTrue
        $r.Gaps | Should -BeNullOrEmpty
    }
    It 'still reports gaps and refuses a malformed policy' {
        $p = New-MxcPolicy -Containment Bubblewrap | Add-MxcNetworkRule -Ingress -Allow
        ($p | Test-MxcPolicy -Backend Bubblewrap -WarningAction SilentlyContinue).Gaps.Field | Should -Contain 'network.ingress.default'
        $bad = New-MxcPolicy; $bad.ReadOnlyPaths.Add('relative')
        ($bad | Test-MxcPolicy).IsValid | Should -BeFalse
    }
    It 'warns once for all the backends it could not check' {
        $w = @()
        $null = New-MxcPolicy | Test-MxcPolicy -Backend All -WarningVariable w -WarningAction SilentlyContinue
        @($w | Where-Object { "$_" -match 'was not found' }).Count | Should -Be 1
    }
    It 'lists the default backend as not probed' {
        $w = @()
        $list = @(Get-MxcBackend -WarningVariable w -WarningAction SilentlyContinue)
        "$w" | Should -Match 'not found'
        $list.Name | Should -Be $native.ToLowerInvariant()
        $list[0].Available | Should -BeNullOrEmpty
    }
}

Describe 'Get-MxcBackend' {
    It 'lists what this machine has, with the default marked' {
        $list = @(Get-MxcBackend)
        $default = $list | Where-Object IsDefault
        $default.Name | Should -Be $native.ToLowerInvariant()
        $default.Available | Should -BeTrue
        $default.FileRules | Should -BeTrue
        $list.Available | Should -Not -Contain $false
    }
    It 'lists the others with -All' {
        @(Get-MxcBackend -All).Name | Should -Be 'processcontainer', 'bubblewrap', 'seatbelt', 'lxc', 'isolation_session', 'wslc', 'microvm'
    }
}

Describe 'Environment for each platform' {
    It 'supplies PATH and HOME on macOS and Linux, SYSTEMROOT and LOCALAPPDATA on Windows' {
        $type = [Microsoft.PowerShell.Mxc.MergeMxcPolicyCommand].Assembly.GetType('Microsoft.PowerShell.Mxc.MxcPolicyService')
        $method = $type.GetMethods([Reflection.BindingFlags]'NonPublic,Static') | Where-Object Name -eq FilterEnvironment
        $platform = $type.Assembly.GetType('Microsoft.PowerShell.Mxc.MxcPlatform')
        foreach ($case in @(@('MacOS', 'HOME', 'PATH'), @('Linux', 'HOME', 'PATH'), @('Windows', 'LOCALAPPDATA', 'SYSTEMROOT'))) {
            $empty = [Collections.Generic.Dictionary[string, string]]::new()
            $r = $method.Invoke($null, @((New-MxcPolicy).psobject.BaseObject, $empty, [Enum]::Parse($platform, $case[0]), [Func[string, string]] { param($n) "host-$n" }))
            @($r.Keys | Sort-Object) | Should -Be $case[1..2]
        }
    }
}
