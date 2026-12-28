# The MicroVM backend (docs/design.md D59): what the module sends, what it refuses and what it reports. Nothing here
# starts a container; tests/MicroVm.Confinement.Tests.ps1 does.
BeforeDiscovery {
    $x64 = $IsWindows -and [Runtime.InteropServices.RuntimeInformation]::OSArchitecture -eq 'X64'
}

BeforeAll {
    . "$PSScriptRoot/Helpers.ps1"
    Set-TestStore (New-TestRoot store)
    $script:root = New-TestRoot microvm
    function New-Spec($Folder) {
        $environment = [Collections.Generic.Dictionary[string, string]]::new()
        if (-not $Folder) { $Folder = [NullString]::Value }
        [Microsoft.PowerShell.Mxc.MxcProcessSpec]::new('uname', $Folder, $environment, 60000)
    }
    function New-Vm { (New-MxcPolicy -Containment MicroVm).psobject.BaseObject }
    function Get-Request($Policy, $Spec = (New-Spec)) { ConvertTo-Json $Service.ToMxcJson($Policy, $Spec) | ConvertFrom-Json | ConvertFrom-Json }
    function Get-GuestPath([string] $Path) { '/mnt/' + $Path.Substring(0, 1).ToLowerInvariant() + $Path.Substring(2).Replace('\', '/') }
}

Describe 'A microvm policy' {
    It 'is made by New-MxcPolicy and read back' {
        $p = New-Vm
        $p.Containment | Should -Be microvm
        { $Service.GetHash($p) } | Should -Not -Throw
    }
    It 'asks for a PowerShell image and more memory with -ForPowerShell, and grants nothing for it' {
        $p = New-MxcPolicy -Containment MicroVm -ForPowerShell
        $section = $p.ExtensionJson['microvm'] | ConvertFrom-Json
        $section.image | Should -BeLike 'mcr.microsoft.com/powershell:*'
        $section.provision.memoryMib | Should -Be 1024
        $p.ReadOnlyPaths | Should -BeNullOrEmpty
    }
    It 'refuses -ForModule, which needs a session' {
        { New-MxcPolicy -Containment MicroVm -ForModule Microsoft.PowerShell.Archive } | Should -Throw -ErrorId 'MxcInvalidPolicy,*'
    }
    It 'takes an image and memory, and leaves the policy given to it alone' {
        $first = New-Vm
        $second = $first | Set-MxcMicroVmConfig -Image example.com/tools:1 -MemoryMB 512
        $section = $second.ExtensionJson['microvm'] | ConvertFrom-Json
        $section.image, $section.provision.memoryMib | Should -Be 'example.com/tools:1', 512
        $first.ExtensionJson.ContainsKey('microvm') | Should -BeFalse
    }
    It 'refuses <Name>' -ForEach @(
        @{ Name = 'no setting'; Id = 'MxcNoRule'; Call = { New-Vm | Set-MxcMicroVmConfig } }
        @{ Name = 'another backend''s policy'; Id = 'MxcInvalidPolicy'; Call = { New-MxcPolicy | Set-MxcMicroVmConfig -MemoryMB 5 } }
    ) { $Call | Should -Throw -ErrorId "$Id,*" }
    It 'is listed by Get-MxcBackend with what it enforces' {
        $backend = Get-MxcBackend -All -WarningAction SilentlyContinue | Where-Object Name -eq microvm
        $backend.FileRules, $backend.NetworkRules, $backend.Ingress, $backend.Ui | Should -Be $true, $true, $false, $false
    }
}

Describe 'What is reported for a microvm policy' {
    It 'has no UI gap, as the guest has no display' {
        @((Test-MxcPolicy (New-Vm) -WarningAction SilentlyContinue).Gaps.Field) | Should -Not -Contain 'ui.disable'
    }
    It 'reports <Field> for what has not been checked' -ForEach @(
        @{ Field = 'network.egress.allow'; Add = { param($p) $p | Add-MxcNetworkRule -Egress -Allow -Cidr 10.0.0.0/8 -Port 443 -Protocol Tcp } }
        @{ Field = 'network.egress.deny'; Add = { param($p) $p | Add-MxcNetworkRule -Egress -Deny -Cidr 2001:db8::/32 } }
    ) {
        $p = & $Add (New-Vm)
        @((Test-MxcPolicy $p -WarningAction SilentlyContinue).Gaps.Field) | Should -Contain $Field
    }
}

Describe 'What a microVM does not take (Windows x64)' -Skip:(-not $x64) {
    BeforeAll {
        $script:rw = New-Folder (Join-Path $root Work)
        $script:keep = New-Folder (Join-Path $rw Keep)
    }
    It 'refuses a read-only folder inside a read-write one, however it is spelled' {
        $p = New-Vm | Add-MxcFileRule -ReadWrite $rw -ReadOnly $keep.ToUpperInvariant()
        { $Service.ToMxcJson($p, (New-Spec)) } | Should -Throw '*filesystem.readonlyPaths*'
    }
    It 'refuses a grant on a missing path' {
        $p = New-Vm | Add-MxcFileRule -ReadOnly (Join-Path $root nothing)
        { $Service.ToMxcJson($p, (New-Spec)) } | Should -Throw '*does not exist*'
    }
    It 'refuses a working directory that no grant holds' {
        $p = New-Vm | Add-MxcFileRule -ReadWrite $keep
        { $Service.ToMxcJson($p, (New-Spec $rw)) } | Should -Throw '*process.cwd*'
    }
    It 'sends a 1.1.0-alpha request with a default image, no ui and the guest''s own environment' {
        $request = Get-Request (New-Vm | Add-MxcFileRule -ReadWrite $rw) (New-Spec $rw)
        $request.version | Should -Be '1.1.0-alpha'
        $request.containment | Should -Be microvm
        $request.microvm.image | Should -BeLike 'mcr.microsoft.com/azurelinux/*'
        $request.PSObject.Properties.Name | Should -Not -Contain ui
        $request.process.inheritDefaultEnv | Should -BeTrue
        $request.process.cwd | Should -BeExactly (Get-GuestPath $rw)
    }
}
