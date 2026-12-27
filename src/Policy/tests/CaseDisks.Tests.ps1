# docs/design.md D42: on Linux a disk may ignore case, and MXC applies a rule to one spelling only. Windows drives in
# WSL are such disks; the temporary folder there is not.
BeforeDiscovery { $isWsl = $IsLinux -and [bool]$env:WSL_DISTRO_NAME -and (Test-Path /mnt/c/Windows) }
BeforeAll {
    . "$PSScriptRoot/Helpers.ps1"
    $script:store = New-TestRoot store
    Set-TestStore $store
    $script:root = New-TestRoot case-disks
    function Get-Gaps($Policy) { @($Service.GetEnforcementGaps($Policy) | Where-Object Reason -Like '*ignores case*') }
}

Describe 'A disk that tells case apart (Linux: Windows and macOS compare paths as they are)' {
    BeforeAll {
        if (-not $IsLinux) { return }
        foreach ($d in 'work/cfg/store', 'work/2024', 'empty') { $null = New-Folder "$root/$d" }
        # Two names that differ only in case, which only such a disk can hold.
        $null = New-Folder "$root/both/data"; $null = New-Folder "$root/both/DATA"
    }
    It 'has no gap for <Name> (Linux)' -Skip:(-not $IsLinux) -ForEach @(
        @{ Name = 'a deny'; Deny = 'work/cfg/store' }
        @{ Name = 'a deny on a name that is not there yet'; Deny = 'work/cfg/later/deeper' }
        @{ Name = 'a deny in an empty folder'; Deny = 'empty/later' }
        @{ Name = 'a deny below a name with no letters'; Deny = 'work/2024/x' }
        @{ Name = 'a deny beside a name that differs in case'; Deny = 'both/data' }
    ) {
        Get-Gaps (New-MxcPolicy | Add-MxcFileRule -ReadWrite "$root/work" -Deny "$root/$Deny") | Should -BeNullOrEmpty
    }
    It 'still counts another case as the same folder for a trusted one (Linux)' -Skip:(-not $IsLinux) {
        $p = New-MxcPolicy | Add-MxcFileRule -ReadWrite "$($store.ToUpperInvariant())"
        $Service.FindWritableHostFolder($p).Name | Should -BeLike '*policy store'
    }
}

Describe 'A disk that ignores case (Linux: Windows drives in WSL)' {
    BeforeAll {
        if (-not ($IsLinux -and $env:WSL_DISTRO_NAME)) { return }
        $temp = (& /mnt/c/Windows/System32/cmd.exe /d /c 'echo %TEMP%' 2>$null | Select-Object -Last 1).Trim()
        $script:disk = New-Folder (Join-Path (& wslpath -u $temp) "mxc-case-$([guid]::NewGuid().ToString('n'))")
        foreach ($d in 'cfg/store', 'empty') { $null = New-Folder "$disk/$d" }
        Set-Content "$disk/cfg/store/s.txt" x
    }
    AfterAll { if ($disk) { Remove-Item -LiteralPath $disk -Recurse -Force } }

    It 'reports a deny as not enforced (WSL)' -Skip:(-not $isWsl) {
        $gap = Get-Gaps (New-MxcPolicy | Add-MxcFileRule -ReadOnly "$disk/cfg" -Deny "$disk/cfg/store")
        $gap.Field | Should -Be 'filesystem.deniedPaths'
    }
    It 'reports a deny on a name not there yet, in an empty folder too (WSL)' -Skip:(-not $isWsl) {
        Get-Gaps (New-MxcPolicy | Add-MxcFileRule -Deny "$disk/empty/later") | Should -HaveCount 1
    }
    It 'reports a read-only rule inside a read-write grant, however the grant is spelled (WSL)' -Skip:(-not $isWsl) {
        $gap = Get-Gaps (New-MxcPolicy | Add-MxcFileRule -ReadWrite "$disk/CFG" -ReadOnly "$disk/cfg/store")
        $gap.Field | Should -Be 'filesystem.readonlyPaths'
    }
    It 'has no gap for grants with nothing to get around (WSL)' -Skip:(-not $isWsl) {
        Get-Gaps (New-MxcPolicy | Add-MxcFileRule -ReadWrite "$disk/cfg" -ReadOnly "$disk/empty") | Should -BeNullOrEmpty
    }
    It 'does not say a denied folder is granted by its other spelling (WSL)' -Skip:(-not $isWsl) {
        $p = New-MxcPolicy | Add-MxcFileRule -ReadOnly "$disk/cfg" -Deny "$disk/cfg/store"
        $Service.IsPathGranted($p, "$disk/cfg/s.txt", $false) | Should -BeTrue
        $Service.IsPathGranted($p, "$disk/cfg/STORE/s.txt", $false) | Should -BeFalse
    }
    It 'does not say a read-only folder can be written by its other spelling, or read where only it is granted (WSL)' -Skip:(-not $isWsl) {
        $p = New-MxcPolicy | Add-MxcFileRule -ReadWrite "$disk/cfg" -ReadOnly "$disk/cfg/store"
        $Service.IsPathGranted($p, "$disk/cfg/STORE/s.txt", $true) | Should -BeFalse
        $Service.IsPathGranted((New-MxcPolicy | Add-MxcFileRule -ReadOnly "$disk/cfg"), "$disk/CFG/store/s.txt", $false) | Should -BeFalse
    }
}
