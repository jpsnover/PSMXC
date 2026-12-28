# MXC has names for backends that schema 1.0.0 does not take and this module does not model. A policy can still be
# given one by setting the property, so every way to use a policy has to refuse it: none of its rules would be enforced.
BeforeDiscovery {
    $names = 'hyperlight', 'vm', 'windows_sandbox', 'HyperLight'
}

BeforeAll {
    . "$PSScriptRoot/Helpers.ps1"
    . "$PSScriptRoot/../../Runtime/tests/CollectAudit.ps1"
    Set-TestStore (New-TestRoot store)
    $script:root = New-TestRoot later
    $script:folder = New-Folder "$root/folder"

    # File, network and UI rules that an unmodelled backend would ignore.
    function New-LaterPolicy([string] $Containment) {
        $p = New-MxcPolicy -Name Later | Add-MxcFileRule -ReadWrite $folder -Deny "$folder/secret" |
            Add-MxcNetworkRule -Egress -Deny -Cidr 203.0.113.0/24
        $p.Containment = $Containment
        $p
    }
    function New-Spec {
        $environment = [Collections.Generic.Dictionary[string, string]]::new()
        $filtered = $Service.FilterEnvironment((New-MxcPolicy), $environment)
        foreach ($k in $filtered.Keys) { $environment[$k] = $filtered[$k] }
        [Microsoft.PowerShell.Mxc.MxcProcessSpec]::new(($IsWindows ? 'cmd.exe /c exit 0' : '/bin/true'), [NullString]::Value, $environment, 60000)
    }
}

Describe 'A policy with containment <_>' -ForEach $names {
    BeforeAll {
        $containment = $_
        $policy = New-LaterPolicy $containment
    }
    It 'is refused by name by <Call>' -ForEach @(
        @{ Call = 'ToMxcJson'; Run = { $Service.ToMxcJson($args[0], (New-Spec)) } }
        @{ Call = 'GetEnforcementGaps'; Run = { $Service.GetEnforcementGaps($args[0]) } }
        @{ Call = 'GetHash'; Run = { $Service.GetHash($args[0]) } }
        @{ Call = 'Resolve'; Run = { $Service.Resolve($args[0], $null) } }
        @{ Call = 'Intersect'; Run = { $Service.Intersect($args[0], (New-MxcPolicy)) } }
        @{ Call = 'Merge-MxcPolicy'; Run = { Merge-MxcPolicy $args[0], (New-MxcPolicy) } }
        @{ Call = 'Update-MxcPolicy'; Run = { [Microsoft.PowerShell.Mxc.MxcDenial]::new("$root/x", 'file', 'read', 1, $null) | Update-MxcPolicy $args[0] } }
        @{ Call = 'Register-MxcPolicy'; Run = { $args[0] | Register-MxcPolicy -Name Later } }
        @{ Call = 'Export-MxcPolicy'; Run = { $args[0] | Export-MxcPolicy (Join-Path $root "out.mxc.json") } }
        @{ Call = 'New-MxcSession'; Run = { New-MxcSession -MxcPolicy $args[0] } }
        @{ Call = 'New-MxcSession -AllowUnenforced'; Run = { New-MxcSession -MxcPolicy $args[0] -AllowUnenforced } }
    ) {
        Assert-Refused { & $Run $policy } MxcInvalidPolicy 'containment'
        $Error[0].Exception.Message | Should -Match ([regex]::Escape($containment))
    }
    It 'is not started by the launcher, with AllowUnenforced <_>' -ForEach $false, $true {
        $request = [Microsoft.PowerShell.Mxc.MxcLaunchRequest]::new($policy, (New-Spec))
        $request.AllowUnenforced = $_
        $launcher = [Microsoft.PowerShell.Mxc.MxcServices]::Get[Microsoft.PowerShell.Mxc.IMxcLauncher]()
        Assert-Refused { $launcher.Start($request) } MxcInvalidPolicy 'containment'
        $auditRecords.Count | Should -Be 0
    }
    It 'fails Test-MxcPolicy, which claims nothing about it' {
        $result = Test-MxcPolicy $policy -WarningAction SilentlyContinue
        $result.IsValid | Should -BeFalse
        $result.CheckedByMxc | Should -BeFalse
        $result.ErrorField | Should -Be containment
        $result.Error | Should -Match ([regex]::Escape($containment))
    }
    It 'is refused when read from a file' {
        $file = Join-Path $root in.mxc.json
        Set-Content $file "{`"version`":`"1.0.0`",`"containment`":`"$containment`"}"
        Assert-Refused { Import-MxcPolicy $file } MxcInvalidPolicy 'containment'
    }
    It 'cannot be asked of New-MxcPolicy, and leaves nothing written' {
        { New-MxcPolicy -Containment $containment } | Should -Throw '*ValidateSet*'
        Join-Path $root out.mxc.json | Should -Not -Exist
        @(Get-MxcPolicy -Name Later -ErrorAction SilentlyContinue) | Should -BeNullOrEmpty
    }
}

Describe 'The backends MXC names later' {
    It 'are not listed as backends' {
        @(Get-MxcBackend -All).Name | Where-Object { $_ -match 'vm|hyperlight|sandbox' -and $_ -ne 'microvm' } | Should -BeNullOrEmpty
    }
    It 'are refused by MXC itself in a 1.0.0 request, behind this module (<_>)' -ForEach 'microvm', 'hyperlight' {
        $request = ConvertTo-Hashtable $Service.ToMxcJson((New-MxcPolicy), (New-Spec))
        $request.containment = $_
        $file = Join-Path $root request.json
        Set-Content $file ($request | ConvertTo-Json -Depth 10)
        $out = & $env:MXC_EXEC_PATH --config $file --dry-run 2>&1 | Out-String
        $LASTEXITCODE | Should -Not -Be 0
        $out | Should -Match "unknown variant .$_"
    }
}
