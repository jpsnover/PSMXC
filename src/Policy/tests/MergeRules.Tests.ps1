BeforeAll {
    . "$PSScriptRoot/MergeHelpers.ps1"
}

Describe 'Intersect: network, UI, sidecar and other sections' {
    It 'keeps the overlap of CIDR, protocol and port' {
        $a = New-Net -Allow @(@('10.0.0.0/8', 'tcp', $null), @('192.168.0.0/16', $null, 443))
        $b = New-Net -Allow @(@('10.1.0.0/16', $null, 80), @('192.168.1.0/24', 'udp', $null), @('172.16.0.0/12', $null, $null))
        $r = $a, $b | Merge-MxcPolicy
        Rules $r.EgressAllow | Should -Be @('10.1.0.0/16 tcp 80', '192.168.1.0/24 udp 443')
    }
    It 'gives nothing for disjoint protocols, ports, families or an ICMP port' -ForEach @(
        @{ A = @('10.0.0.0/8', 'tcp', $null); B = @('10.0.0.0/8', 'udp', $null) }
        @{ A = @('10.0.0.0/8', $null, 80); B = @('10.0.0.0/8', $null, 443) }
        @{ A = @('0.0.0.0/0', $null, $null); B = @('::/0', $null, $null) }
        @{ A = @('10.0.0.0/8', 'icmp', $null); B = @('10.0.0.0/8', $null, 443) }
    ) {
        ((New-Net -Allow (, $A)), (New-Net -Allow (, $B)) | Merge-MxcPolicy).EgressAllow.Count | Should -Be 0
    }
    It 'handles a default of allow on <Name>' -ForEach @(
        @{ Name = 'one side'; Left = $true; Right = $false; Default = $false; Allow = @('2.0.0.0/8') }
        @{ Name = 'both sides'; Left = $true; Right = $true; Default = $true; Allow = @() }
        @{ Name = 'neither side'; Left = $false; Right = $false; Default = $false; Allow = @() }
    ) {
        $a = New-Net -DefaultAllow:$Left -Deny (, @('9.0.0.0/8', $null, $null))
        $b = New-Net -DefaultAllow:$Right -Allow (, @('2.0.0.0/8', $null, $null)) -Deny (, @('8.0.0.0/8', $null, $null))
        $r = $a, $b | Merge-MxcPolicy
        $r.EgressDefaultAllow | Should -Be $Default
        @($r.EgressAllow.Cidr) | Should -Be $Allow
        Rules $r.EgressDeny | Should -Be @('8.0.0.0/8', '9.0.0.0/8')
    }
    It 'takes the stricter value of every switch' {
        $a = New-MxcPolicy | Set-MxcUiRule -AllowUi -AllowInjection -Clipboard All |
            Add-MxcNetworkRule -Ingress -Allow | Add-MxcNetworkRule -Ingress -Allow -HostLoopback
        $b = New-MxcPolicy | Set-MxcUiRule -Clipboard Read
        $r = $a, $b | Merge-MxcPolicy
        $r.UiDisable | Should -BeTrue
        $r.UiInjection | Should -BeFalse
        $r.Clipboard | Should -Be Read
        $r.IngressDefaultAllow | Should -BeFalse
        $r.HostLoopbackAllow | Should -BeFalse
        ((New-MxcPolicy | Set-MxcUiRule -Clipboard Write), $b | Merge-MxcPolicy).Clipboard | Should -Be None
    }
    It 'intersects the sidecar' {
        $a = New-MxcPolicy | Set-MxcEnvironmentRule -Allow 'APP_*', 'PATH', '*_HOME' -Deny 'A' -Replace
        $b = New-MxcPolicy | Set-MxcEnvironmentRule -Allow 'APP_DEBUG*', 'PATH', 'X*' -Deny 'B' -Replace
        $a.Sidecar.StateSync = 'Bidirectional'
        $a.Sidecar.LanguageMode = 'FullLanguage'; $b.Sidecar.LanguageMode = 'ConstrainedLanguage'
        $b.Sidecar.EndpointLanguageMode = 'ConstrainedLanguage'
        $a.Sidecar.EnvironmentBackflow.Add('PATH')
        $a.Sidecar.FusionPreference = 'ProxiesAndPureFilters'
        $r = $a, $b | Merge-MxcPolicy
        @($r.Sidecar.EnvironmentAllow | Sort-Object) | Should -Be 'APP_DEBUG*', 'PATH'
        $r.Sidecar.EnvironmentDeny | Should -Be 'A', 'B'
        $r.Sidecar.StateSync | Should -Be HostToContainer
        $r.Sidecar.LanguageMode | Should -Be ConstrainedLanguage
        $r.Sidecar.EndpointLanguageMode | Should -Be NoLanguage
        $r.Sidecar.EnvironmentBackflow.Count | Should -Be 0
        $r.Sidecar.FusionPreference | Should -BeNullOrEmpty
    }
    It 'intersects capabilities and drops allowances that only one side gives' {
        $a = New-MxcPolicy; $a.Capabilities.Add('internetClient'); $a.Capabilities.Add('documentsLibrary')
        $a.ExtensionJson['processContainer'] = '{"ui":{"desktopSystemControl":true},"leastPrivilege":false}'
        $a.ExtensionJson['seatbelt'] = '{"keychainAccess":true}'
        $a.ExtensionJson['fallback'] = '{"allowDaclMutation":true}'
        $a.ExtensionJson['runtimeConfig'] = '{"networkProxy":"http://127.0.0.1:8080"}'
        $b = New-MxcPolicy; $b.Capabilities.Add('INTERNETCLIENT')
        $b.ExtensionJson['processContainer'] = '{"leastPrivilege":true}'
        $r = $a, $b | Merge-MxcPolicy
        $r.Capabilities | Should -Be @('internetClient')
        $pc = ConvertTo-Hashtable $r.ExtensionJson['processContainer']
        $pc.leastPrivilege | Should -BeTrue
        $pc.ui.desktopSystemControl | Should -BeFalse
        (ConvertTo-Hashtable $r.ExtensionJson['seatbelt']).keychainAccess | Should -BeFalse
        (ConvertTo-Hashtable $r.ExtensionJson['fallback']).allowDaclMutation | Should -BeFalse
        $r.ExtensionJson.Keys | Should -Not -Contain runtimeConfig
    }
    It 'refuses what it cannot combine, naming the field' {
        Assert-Refused { (New-MxcPolicy -Containment Bubblewrap), (New-MxcPolicy -Containment Lxc) | Merge-MxcPolicy } MxcMergeConflict 'containment'
        $a = New-MxcPolicy; $a.ExtensionJson['seatbelt'] = '{"profileOverride":"x"}'
        $b = New-MxcPolicy; $b.ExtensionJson['seatbelt'] = '{"profileOverride":"y"}'
        Assert-Refused { $a, $b | Merge-MxcPolicy } MxcMergeConflict 'seatbelt.profileOverride'
    }
    It 'resolves the process intent to the named backend' {
        ((New-MxcPolicy), (New-MxcPolicy -Containment Bubblewrap) | Merge-MxcPolicy).Containment | Should -Be bubblewrap
    }
}

Describe 'Union' {
    It 'adds grants, read-write winning, and never drops a deny' {
        $r = (New-Files -ReadOnly a -Deny s), (New-Files -ReadWrite a, s/t) | Merge-MxcPolicy -Mode Union
        $r.ReadWritePaths | Should -Contain (P a)
        $r.DeniedPaths | Should -Contain (P s)
        $Service.IsPathGranted($r, (P s/t), $false) | Should -BeFalse
    }
    It 'adds network, UI and sidecar allowances but keeps denies' {
        $a = New-Net -Allow (, @('1.0.0.0/8', 'tcp', 1)) -Deny (, @('9.0.0.0/8', $null, $null))
        $b = New-Net -DefaultAllow -Allow (, @('2.0.0.0/8', $null, $null))
        $b.UiDisable = $false; $b.Clipboard = 'Write'; $a.Clipboard = 'Read'
        $a.Sidecar.LanguageMode = 'ConstrainedLanguage'
        $r = $a, $b | Merge-MxcPolicy -Mode Union
        $r.EgressDefaultAllow | Should -BeTrue
        $r.EgressAllow.Count | Should -Be 2
        $r.EgressDeny.Count | Should -Be 1
        $r.UiDisable | Should -BeFalse
        $r.Clipboard | Should -Be All
        $r.Sidecar.LanguageMode | Should -Be FullLanguage
        $r.Sidecar.EnvironmentDeny | Should -Contain '*TOKEN*'
    }
}
