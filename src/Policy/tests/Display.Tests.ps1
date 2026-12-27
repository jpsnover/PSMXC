# docs/design.md D19: what the request denies and what is reported. ContainerDisplay.Tests.ps1 proves the effect.
BeforeAll {
    . "$PSScriptRoot/Helpers.ps1"
    Set-TestStore (New-TestRoot store)
    $script:root = New-TestRoot d
    $script:display = New-Folder "$root/runtime"
    $script:savedRuntime = $env:XDG_RUNTIME_DIR
    $env:XDG_RUNTIME_DIR = $display

    function Get-Denied($Policy) {
        @((ConvertTo-Hashtable $Service.ToMxcJson($Policy, $null)).filesystem.deniedPaths)
    }
    function Get-UiGaps($Policy) { @($Service.GetEnforcementGaps($Policy).Field | Where-Object { $_ -like 'ui.*' }) }
}
AfterAll { $env:XDG_RUNTIME_DIR = $savedRuntime }

Describe 'A display socket folder under a broad grant (Linux)' {
    It 'is denied in the request, with no gap (Linux: Bubblewrap has no UI policy)' -Skip:(-not $IsLinux) {
        $p = New-MxcPolicy | Add-MxcFileRule -ReadWrite $root
        Get-Denied $p | Should -Contain $display
        Get-UiGaps $p | Should -BeNullOrEmpty
        $p.DeniedPaths.Count | Should -Be 0
    }
    It 'is not part of the hash or the exported policy (Linux)' -Skip:(-not $IsLinux) {
        $p = New-MxcPolicy | Add-MxcFileRule -ReadOnly $root
        $with = $Service.GetHash($p)
        $env:XDG_RUNTIME_DIR = $null
        try { $Service.GetHash($p) | Should -Be $with } finally { $env:XDG_RUNTIME_DIR = $display }
        $p | Export-MxcPolicy "$root/p.mxc.json"
        Get-Content "$root/p.mxc.json" -Raw | Should -Not -Match 'deniedPaths'
    }
    It 'stays reachable when the policy restricts no UI field (Linux)' -Skip:(-not $IsLinux) {
        $p = New-MxcPolicy | Add-MxcFileRule -ReadWrite $root | Set-MxcUiRule -AllowUi -AllowInjection -Clipboard All
        Get-Denied $p | Should -Not -Contain $display
        Get-UiGaps $p | Should -BeNullOrEmpty
    }
    It 'is left alone when the policy does not cover it or already denies it (Linux)' -Skip:(-not $IsLinux) {
        Get-Denied (New-MxcPolicy | Add-MxcFileRule -ReadOnly (New-Folder "$root/other")) | Should -Not -Contain $display
        $p = New-MxcPolicy | Add-MxcFileRule -ReadOnly $root -Deny $display
        @(Get-Denied $p | Where-Object { $_ -eq $display }).Count | Should -Be 1
        Get-UiGaps $p | Should -BeNullOrEmpty
    }
    It 'is reported, not denied, when the policy grants <Name> by name (Linux)' -Skip:(-not $IsLinux) -ForEach @(
        @{ Name = 'the folder'; Sub = '' }
        @{ Name = 'a path inside it'; Sub = 'bus' }
    ) {
        $target = $Sub ? (Join-Path $display $Sub) : $display
        $p = New-MxcPolicy | Add-MxcFileRule -ReadWrite $root -ReadOnly $target
        Get-UiGaps $p | Should -Be 'ui.disable', 'ui.clipboard', 'ui.injection'
        Get-Denied $p | Should -Not -Contain $display
    }
    It 'adds nothing on Windows or macOS (they enforce ui)' -Skip:$IsLinux {
        $p = New-MxcPolicy | Add-MxcFileRule -ReadWrite $root
        (ConvertTo-Hashtable $Service.ToMxcJson($p, $null)).filesystem.Keys | Should -Not -Contain 'deniedPaths'
        Get-UiGaps $p | Should -BeNullOrEmpty
    }
}
