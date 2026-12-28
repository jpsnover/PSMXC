BeforeAll {
    . "$PSScriptRoot/Helpers.ps1"
    Set-TestStore (New-TestRoot store)
    $script:root = New-TestRoot work
    $script:repo = New-Folder "$root/repo"
    $script:volume = [IO.Path]::GetPathRoot($root)

    function Import-Json([string] $Json) {
        $file = Join-Path $root "$([guid]::NewGuid().ToString('n')).mxc.json"
        Set-Content $file $Json
        Import-MxcPolicy $file
    }
}

Describe 'Building a policy' {
    It 'builds the example from the specification in a pipeline' {
        $policy = New-MxcPolicy -Name BuildTools -Containment Process -ForPowerShell |
            Add-MxcFileRule -ReadOnly $repo |
            Add-MxcFileRule -ReadWrite "$repo/out", ([IO.Path]::GetTempPath()) |
            Add-MxcFileRule -Deny "$repo/.secrets" |
            Add-MxcNetworkRule -Egress -Allow -Cidr 140.82.112.0/20 -Protocol Tcp -Port 443 |
            Set-MxcEnvironmentRule -Deny '*TOKEN*', '*SECRET*', '*KEY*'

        $policy.GetType().FullName | Should -Be 'Microsoft.PowerShell.Mxc.MxcPolicy'
        $policy.Name | Should -Be BuildTools
        $policy.ReadWritePaths.Count | Should -Be 2
        $file = Join-Path $root 'spec.mxc.json'
        $policy | Export-MxcPolicy $file
        $j = Get-Content $file -Raw | ConvertFrom-Json -AsHashtable
        $j.version | Should -Be '1.0.0'
        $j.containment | Should -Be 'process'
        $j.network.egress.allow[0].to[0].cidr | Should -Be '140.82.112.0/20'
        $j.network.egress.allow[0].ports[0].protocol | Should -Be 'tcp'
        $j.network.egress.allow[0].ports[0].port | Should -Be 443
        $j.ui.disable | Should -BeFalse   # pwsh cannot start with UI disabled
        $j.ui.clipboard | Should -Be 'none'
        $j.Keys | Should -Not -Contain 'process'

        $result = $policy | Test-MxcPolicy -Backend ProcessContainer -WarningAction Ignore
        $result.Backend | Should -Be processcontainer
        $result.IsValid | Should -BeTrue
        $policy | Register-MxcPolicy
        (Get-MxcPolicy BuildTools).ReadWritePaths.Count | Should -Be 2
    }
    It 'writes exactly the JSON document the specification shows for it' {
        # Where the specification has C:\Program Files\PowerShell\7, the folder of the pwsh a container runs.
        $home7 = New-Folder "$root/PowerShell/7"
        Set-Content "$home7/pwsh" ''
        Register-TestLauncher "$home7/pwsh"
        $temp = [IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetTempPath())
        $file = Join-Path $root exact.mxc.json
        New-MxcPolicy -Name BuildTools -Containment Process -ForPowerShell |
            Add-MxcFileRule -ReadOnly $repo |
            Add-MxcFileRule -ReadWrite "$repo/out", $temp |
            Add-MxcFileRule -Deny "$repo/.secrets" |
            Add-MxcNetworkRule -Egress -Allow -Cidr 140.82.112.0/20 -Protocol Tcp -Port 443 |
            Set-MxcEnvironmentRule -Deny '*TOKEN*', '*SECRET*', '*KEY*' |
            Export-MxcPolicy $file

        # Two decisions override the specification: the UI stays enabled because pwsh needs it (D2), and the folder a
        # contained session loads the module's server from is granted too, when the module has one (D20).
        $server = Join-Path (Split-Path $env:MXC_TEST_MODULE) container
        $expected = @{
            version     = '1.0.0'
            containment = 'process'
            filesystem  = @{
                readonlyPaths  = @(if (Test-Path $server) { $server }; $home7; $repo)
                readwritePaths = @((Join-Path $repo out), $temp)
                deniedPaths    = @(Join-Path $repo .secrets)
            }
            network     = @{
                egress  = @{ default = 'deny'; allow = @(@{ to = @(@{ cidr = '140.82.112.0/20' }); ports = @(@{ protocol = 'tcp'; port = 443 }) }) }
                ingress = @{ default = 'deny'; hostLoopback = 'deny' }
            }
            ui          = @{ disable = $false; clipboard = 'none'; injection = $false }
        }
        # Keys in one order; lists keep theirs, so a path granted twice or in the wrong list shows.
        function Format-Canonical($Value) {
            if ($Value -is [Collections.IDictionary]) {
                '{' + (@($Value.Keys | Sort-Object | ForEach-Object { "$_=" + (Format-Canonical $Value[$_]) }) -join ';') + '}'
            }
            elseif ($Value -is [Collections.IList]) { '[' + (@($Value | ForEach-Object { Format-Canonical $_ }) -join ',') + ']' }
            else { ConvertTo-Json $Value -Compress }
        }
        $written = Get-Content $file -Raw | ConvertFrom-Json -AsHashtable
        Format-Canonical $written | Should -BeExactly (Format-Canonical $expected)
    }
    It 'does not change the policy that was piped in' {
        $p = New-MxcPolicy
        $null = $p | Add-MxcFileRule -ReadOnly $repo | Add-MxcNetworkRule -Egress -Allow -Cidr 10.0.0.0/8 |
            Set-MxcUiRule -AllowUi | Set-MxcEnvironmentRule -Allow A
        $p.ReadOnlyPaths.Count | Should -Be 0
        $p.EgressAllow.Count | Should -Be 0
        $p.UiDisable | Should -BeTrue
        @($p.Sidecar.EnvironmentAllow) | Should -Be @('*')
    }
    It 'resolves relative, provider and home paths, and ignores repeats' {
        $null = New-PSDrive -Name MxcT -PSProvider FileSystem -Root $root -Scope Global
        Push-Location $repo
        try {
            $p = New-MxcPolicy | Add-MxcFileRule -ReadOnly '.', 'MxcT:/repo', $repo -ReadWrite '../out' -Deny '~/x'
        }
        finally { Pop-Location; Remove-PSDrive MxcT -Scope Global }
        $p.ReadOnlyPaths | Should -Be @($repo)
        $p.ReadWritePaths | Should -Be @(Join-Path $root out)
        $p.DeniedPaths | Should -Be @(Join-Path (Get-PSProvider FileSystem).Home x)
    }
    It 'takes each -Containment value' -ForEach @(
        @{ Value = 'ProcessContainer'; Written = 'processcontainer' }
        @{ Value = 'IsolationSession'; Written = 'isolation_session' }
        @{ Value = 'Bubblewrap'; Written = 'bubblewrap' }
        @{ Value = 'Wslc'; Written = 'wslc' }
    ) {
        (New-MxcPolicy -Containment $Value).Containment | Should -Be $Written
    }
    It 'refuses a volume root in <Parameter>, with a warning' -ForEach @(
        @{ Parameter = 'ReadOnly'; Field = 'filesystem.readonlyPaths' }
        @{ Parameter = 'ReadWrite'; Field = 'filesystem.readwritePaths' }
        @{ Parameter = 'Deny'; Field = 'filesystem.deniedPaths' }
    ) {
        $splat = @{ $Parameter = $volume }
        Assert-Refused { New-MxcPolicy | Add-MxcFileRule @splat -WarningAction SilentlyContinue } MxcInvalidPolicy $Field
        $warnings = $(try { New-MxcPolicy | Add-MxcFileRule @splat } catch { }) 3>&1
        "$warnings" | Should -BeLike '*volume root*'
    }
    It 'refuses a non-file-system path and a missing rule' {
        Assert-Refused { New-MxcPolicy | Add-MxcFileRule -ReadOnly 'Env:/PATH' } MxcInvalidPolicy 'filesystem.readonlyPaths'
        Assert-Refused { New-MxcPolicy | Add-MxcFileRule } MxcNoRule
        Assert-Refused { New-MxcPolicy | Set-MxcEnvironmentRule } MxcNoRule
    }
}

Describe 'Network, UI and environment rules' {
    It 'adds egress rules for each CIDR and port' {
        $p = New-MxcPolicy | Add-MxcNetworkRule -Egress -Allow -Cidr 10.0.0.0/8, 2001:db8::/32 -Port 80, 443 -Protocol Tcp |
            Add-MxcNetworkRule -Egress -Deny -Cidr 10.1.0.0/16 -Protocol Any
        $p.EgressAllow.Count | Should -Be 4
        $p.EgressDeny[0].Protocol | Should -BeNullOrEmpty
        $p.EgressDeny[0].Port | Should -BeNullOrEmpty
    }
    It 'resolves a host name at build time and records it outside the MXC document' {
        $p = New-MxcPolicy | Add-MxcNetworkRule -Egress -Allow -HostName localhost -Port 8080
        $p.EgressAllow.Cidr | Should -Contain '127.0.0.1/32'
        $p.EgressAllow[0].HostName | Should -Be localhost
        $file = Join-Path $root 'host.mxc.json'
        $p | Export-MxcPolicy $file -Force
        Get-Content $file -Raw | Should -Not -Match localhost
        Get-Content "$root/host.mxc.ps.json" -Raw | Should -Match localhost
        (Import-MxcPolicy $file).EgressAllow[0].HostName | Should -Be localhost
    }
    It 'sets ingress defaults and host loopback' {
        (New-MxcPolicy | Add-MxcNetworkRule -Ingress -Allow).IngressDefaultAllow | Should -BeTrue
        $p = New-MxcPolicy | Add-MxcNetworkRule -Ingress -Allow -HostLoopback
        $p.HostLoopbackAllow | Should -BeTrue
        $p.IngressDefaultAllow | Should -BeFalse
    }
    It 'refuses <Name>' -ForEach @(
        @{ Name = 'a prefix that is too long'; Splat = @{ Cidr = '10.0.0.0/33' }; Field = 'network.egress.allow' }
        @{ Name = 'host bits'; Splat = @{ Cidr = '10.1.2.3/8' }; Field = 'cidr' }
        @{ Name = 'a bare address'; Splat = @{ Cidr = '10.1.2.3' }; Field = 'cidr' }
        @{ Name = 'an octal-looking address'; Splat = @{ Cidr = '010.0.0.0/8' }; Field = 'cidr' }
        @{ Name = 'a host name as CIDR'; Splat = @{ Cidr = 'example.com/8' }; Field = 'cidr' }
        @{ Name = 'port 0'; Splat = @{ Cidr = '10.0.0.0/8'; Port = 0 }; Field = 'port' }
        @{ Name = 'port 65536'; Splat = @{ Cidr = '10.0.0.0/8'; Port = 65536 }; Field = 'port' }
        @{ Name = 'an ICMP port'; Splat = @{ Cidr = '10.0.0.0/8'; Port = 1; Protocol = 'Icmp' }; Field = 'port' }
        @{ Name = 'no destination'; Splat = @{ Port = 443 }; Field = 'network.egress.allow' }
    ) {
        Assert-Refused { New-MxcPolicy | Add-MxcNetworkRule -Egress -Allow @Splat } MxcInvalidPolicy $Field
    }
    It 'refuses ambiguous direction, action, or an ingress CIDR' {
        Assert-Refused { New-MxcPolicy | Add-MxcNetworkRule -Allow -Cidr 10.0.0.0/8 } MxcInvalidPolicy 'network'
        Assert-Refused { New-MxcPolicy | Add-MxcNetworkRule -Egress -Cidr 10.0.0.0/8 } MxcInvalidPolicy 'network'
        Assert-Refused { New-MxcPolicy | Add-MxcNetworkRule -Ingress -Allow -Cidr 10.0.0.0/8 } MxcInvalidPolicy 'network.ingress'
        Assert-Refused { New-MxcPolicy | Add-MxcNetworkRule -Egress -Allow -HostLoopback } MxcInvalidPolicy 'network.egress'
        Assert-Refused { New-MxcPolicy | Add-MxcNetworkRule -Egress -Allow -HostName 'no.such.host.invalid' } MxcHostNotResolved
    }
    It 'changes only the UI settings it is given' {
        $p = New-MxcPolicy | Set-MxcUiRule -Clipboard Read
        $p.Clipboard | Should -Be Read
        $p.UiDisable | Should -BeTrue
        $q = $p | Set-MxcUiRule -AllowUi -AllowInjection
        $q.UiDisable | Should -BeFalse
        $q.UiInjection | Should -BeTrue
        $q.Clipboard | Should -Be Read
        ($q | Set-MxcUiRule -AllowUi:$false).UiDisable | Should -BeTrue
    }
}

Describe 'Export and import' {
    BeforeAll {
        $script:p = New-MxcPolicy -Name Round |
            Add-MxcFileRule -ReadOnly $repo -ReadWrite "$repo/out" -Deny "$repo/.s" |
            Add-MxcNetworkRule -Egress -Allow -Cidr 10.0.0.0/8 -Port 443 |
            Add-MxcNetworkRule -Egress -Deny -Cidr ::/0 |
            Set-MxcUiRule -Clipboard Write |
            Set-MxcEnvironmentRule -Allow 'A*' -Deny 'B*'
        $p.Sidecar.LanguageMode = 'ConstrainedLanguage'
        $p.Sidecar.StateSync = 'Bidirectional'
        $p.Sidecar.FusionPreference = 'None'
        $p.Sidecar.EnvironmentBackflow.Add('PATH')
        $p.Capabilities.Add('internetClient')
        $p.ExtensionJson['processContainer'] = '{"leastPrivilege":true}'
        $p.ExtensionJson['lifecycle'] = '{"destroyOnExit":true}'
        $p.ExtensionJson['telemetry'] = '{"enabled":false}'
        $p.ExtensionJson['_comment'] = '"keep me"'
        $script:file = Join-Path $root 'round.mxc.json'
        $p | Export-MxcPolicy $file
        $script:back = Import-MxcPolicy $file
    }
    It 'writes the MXC document and the sidecar as two files' {
        $file | Should -Exist
        "$root/round.mxc.ps.json" | Should -Exist
    }
    It 'keeps the sidecar and the name out of the MXC document' {
        $text = Get-Content $file -Raw
        foreach ($word in 'powershell', 'languageMode', 'environment', 'stateSync', 'fusion', 'Round', 'A\*') { $text | Should -Not -Match $word }
    }
    It 'round-trips everything, including sections this module does not model' {
        $back.Name | Should -Be Round
        $Service.GetHash($back) | Should -Be $Service.GetHash($p)
        $back.Sidecar.LanguageMode | Should -Be ConstrainedLanguage
        $back.Sidecar.FusionPreference | Should -Be None
        $back.Capabilities | Should -Be @('internetClient')
        $back.ExtensionJson.Keys | Should -Contain lifecycle
        $back.ExtensionJson['processContainer'] | Should -BeLike '*leastPrivilege*'
        $again = Join-Path $root 'again.mxc.json'
        $back | Export-MxcPolicy $again
        Get-Content $again -Raw | Should -Be (Get-Content $file -Raw)
        (Get-Content "$root/again.mxc.ps.json" -Raw) | Should -Be (Get-Content "$root/round.mxc.ps.json" -Raw)
    }
    It 'will not overwrite without -Force, honours -WhatIf, and can write into a folder' {
        Assert-Refused { $p | Export-MxcPolicy $file } MxcPolicyExists
        $p | Export-MxcPolicy $file -Force
        $p | Export-MxcPolicy "$root/whatif.mxc.json" -WhatIf
        "$root/whatif.mxc.json" | Should -Not -Exist
        $folder = New-Folder "$root/folder"
        $p | Export-MxcPolicy $folder -PassThru | ForEach-Object Name | Should -Be 'Round.mxc.json', 'Round.mxc.ps.json'
    }
    It 'imports by wildcard without reading sidecars as policies, and defaults the sidecar' {
        $folder = New-Folder "$root/many"
        $p | Export-MxcPolicy "$folder/a.mxc.json"
        Set-Content "$folder/b.mxc.json" '{ "version": "1.0.0" }'
        $all = @(Import-MxcPolicy "$folder/*.json")
        $all.Count | Should -Be 2
        $all[1].Name | Should -Be b
        $all[1].Sidecar.EnvironmentDeny | Should -Contain '*TOKEN*'
        $all[1].Containment | Should -Be process
    }
    It 'reads except as the blocks that remain, and omitted destinations as every address' {
        $p = Import-Json '{"version":"1.0.0","network":{"egress":{"allow":[{"to":[{"cidr":"10.0.0.0/8","except":["10.128.0.0/9"]}]},{"ports":[{"protocol":"any","port":53}]}]}}}'
        $p.EgressAllow.Cidr | Should -Be '10.0.0.0/9', '0.0.0.0/0', '::/0'
        $p.EgressAllow[1].Port | Should -Be 53
        $p.EgressAllow[1].Protocol | Should -BeNullOrEmpty
    }
    It 'refuses <Name>, naming <Field>' -ForEach @(
        @{ Name = 'a missing version'; Json = '{}'; Field = 'version'; Id = 'MxcUnsupportedVersion' }
        @{ Name = 'an unknown version'; Json = '{"version":"9.0.0"}'; Field = 'version'; Id = 'MxcUnsupportedVersion' }
        @{ Name = 'the alpha version'; Json = '{"version":"1.1.0-alpha"}'; Field = 'version'; Id = 'MxcUnsupportedVersion' }
        @{ Name = 'an unknown section'; Json = '{"version":"1.0.0","registry":{}}'; Field = 'registry' }
        @{ Name = 'retired allowedHosts'; Json = '{"version":"1.0.0","network":{"allowedHosts":["a"]}}'; Field = 'network.allowedHosts' }
        @{ Name = 'a retired default'; Json = '{"version":"1.0.0","network":{"defaultPolicy":"block"}}'; Field = 'network.defaultPolicy' }
        @{ Name = 'a bad containment'; Json = '{"version":"1.0.0","containment":"jail"}'; Field = 'containment' }
        @{ Name = 'an upper-case containment'; Json = '{"version":"1.0.0","containment":"Process"}'; Field = 'containment' }
        @{ Name = 'a later containment'; Json = '{"version":"1.0.0","containment":"hyperlight"}'; Field = 'containment' }
        @{ Name = 'a relative path'; Json = '{"version":"1.0.0","filesystem":{"readonlyPaths":["src"]}}'; Field = 'filesystem.readonlyPaths' }
        @{ Name = 'a relative denied path'; Json = '{"version":"1.0.0","filesystem":{"deniedPaths":["../x"]}}'; Field = 'filesystem.deniedPaths' }
        @{ Name = 'a bad network default'; Json = '{"version":"1.0.0","network":{"egress":{"default":"block"}}}'; Field = 'network.egress.default' }
        @{ Name = 'a bad protocol'; Json = '{"version":"1.0.0","network":{"egress":{"allow":[{"ports":[{"protocol":"sctp"}]}]}}}'; Field = 'protocol' }
        @{ Name = 'a bad port'; Json = '{"version":"1.0.0","network":{"egress":{"allow":[{"ports":[{"port":70000}]}]}}}'; Field = 'port' }
        @{ Name = 'a port range'; Json = '{"version":"1.0.0","network":{"egress":{"allow":[{"ports":[{"port":1,"endPort":9}]}]}}}'; Field = 'endPort' }
        @{ Name = 'a bad CIDR'; Json = '{"version":"1.0.0","network":{"egress":{"deny":[{"to":[{"cidr":"1.2.3.4/40"}]}]}}}'; Field = 'cidr' }
        @{ Name = 'an empty destination list'; Json = '{"version":"1.0.0","network":{"egress":{"allow":[{"to":[]}]}}}'; Field = 'to' }
        @{ Name = 'an except outside its CIDR'; Json = '{"version":"1.0.0","network":{"egress":{"allow":[{"to":[{"cidr":"10.0.0.0/8","except":["11.0.0.0/8"]}]}]}}}'; Field = 'except' }
        @{ Name = 'a bad clipboard'; Json = '{"version":"1.0.0","ui":{"clipboard":"some"}}'; Field = 'ui.clipboard' }
        @{ Name = 'a numeric clipboard'; Json = '{"version":"1.0.0","ui":{"clipboard":"3"}}'; Field = 'ui.clipboard' }
        @{ Name = 'a non-boolean ui.disable'; Json = '{"version":"1.0.0","ui":{"disable":"no"}}'; Field = 'ui.disable' }
        @{ Name = 'a repeated key'; Json = '{"version":"1.0.0","ui":{"disable":true,"disable":false}}'; Field = 'disable' }
        @{ Name = 'permissive denial capture'; Json = '{"version":"1.0.0","processContainer":{"captureDenials":{"mode":"allow"}}}'; Field = 'processContainer.captureDenials.mode' }
        @{ Name = 'a learning-mode capability'; Json = '{"version":"1.0.0","processContainer":{"capabilities":["permissiveLearningMode"]}}'; Field = 'processContainer.capabilities' }
        @{ Name = 'broken JSON'; Json = '{'; Field = 'policy' }
    ) {
        Assert-Refused { Import-Json $Json } ($Id ?? 'MxcInvalidPolicy') $Field
    }
    It 'refuses a volume root, and <Name> in a file' -ForEach @(
        @{ Name = '..'; Make = { "$repo/../x" } }
        @{ Name = 'a root'; Make = { $volume } }
    ) {
        $json = @{ version = '1.0.0'; filesystem = @{ readwritePaths = @(& $Make) } } | ConvertTo-Json -Depth 4
        Assert-Refused { Import-Json $json } MxcInvalidPolicy 'filesystem.readwritePaths'
    }
    It 'refuses the slash root on every OS' {
        Assert-Refused { Import-Json '{"version":"1.0.0","filesystem":{"readonlyPaths":["/"]}}' } MxcInvalidPolicy 'filesystem.readonlyPaths'
    }
    It 'refuses a bad sidecar value: <Field>' -ForEach @(
        @{ Json = '{"languageMode":"Loose"}'; Field = 'powershell.languageMode' }
        @{ Json = '{"languageMode":"0"}'; Field = 'powershell.languageMode' }
        @{ Json = '{"stateSync":"Both"}'; Field = 'powershell.stateSync' }
        @{ Json = '{"surprise":1}'; Field = 'powershell.surprise' }
        @{ Json = '{"environment":{"block":[]}}'; Field = 'powershell.environment.block' }
    ) {
        Set-Content "$root/side.mxc.json" '{"version":"1.0.0"}'
        Set-Content "$root/side.mxc.ps.json" $Json
        Assert-Refused { Import-MxcPolicy "$root/side.mxc.json" } MxcInvalidPolicy $Field
    }
    It 'cannot add a network rule through sidecar host names' {
        Set-Content "$root/side.mxc.json" '{"version":"1.0.0"}'
        Set-Content "$root/side.mxc.ps.json" '{"hostNames":[{"list":"allow","cidr":"1.2.3.4/32","hostName":"x"}]}'
        (Import-MxcPolicy "$root/side.mxc.json").EgressAllow.Count | Should -Be 0
    }
    It 'reports a missing file' {
        Assert-Refused { Import-MxcPolicy "$root/none.mxc.json" } MxcPolicyNotFound
    }
}
