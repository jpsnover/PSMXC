# Windows only: a share is a second name for a folder, and the process container applies file rules by name.
BeforeAll {
    . "$PSScriptRoot/Helpers.ps1"
    Set-TestStore (New-TestRoot store)
    if (-not $IsWindows) { return }
    $script:root = New-TestRoot shares
    $script:local = New-Folder "$root/data"
    $script:tail = 'C$\mxc-share-test'
    # Nothing resolves .invalid, so no test waits for a server.
    $script:elsewhere = '\\fileserver.invalid\team\data'
    function Get-OwnAddress {
        [Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces() |
            ForEach-Object { $_.GetIPProperties().UnicastAddresses } | ForEach-Object Address
    }
}

Describe 'A share of this machine (Windows)' {
    It 'is refused in <List> by <Name>' -Skip:(-not $IsWindows) -ForEach @(
        foreach ($list in 'ReadOnly', 'ReadWrite', 'Deny') {
            foreach ($case in @(
                @{ Name = 'localhost'; Server = { 'localhost' } }
                @{ Name = 'a loopback address'; Server = { '127.0.0.1' } }
                @{ Name = 'a short loopback address'; Server = { '127.1' } }
                @{ Name = 'the IPv6 loopback'; Server = { '0--1.ipv6-literal.net' } }
                @{ Name = 'WebDAV on localhost'; Server = { 'localhost@80' } }
                @{ Name = 'its computer name'; Server = { [Environment]::MachineName.ToLowerInvariant() } }
                @{ Name = 'a full name'; Server = { [Net.Dns]::GetHostName() + '.example.test' } }
                @{ Name = 'its own link-local IPv6 address'; Server = {
                    $a = Get-OwnAddress | Where-Object IsIPv6LinkLocal | Select-Object -First 1
                    $a ? ("$a".Split('%')[0].Replace(':', '-') + '.ipv6-literal.net') : 'no-address.invalid' } }
                @{ Name = 'its own address'; Server = {
                    $a = Get-OwnAddress | Where-Object { $_.AddressFamily -eq 'InterNetwork' -and "$_" -notlike '127.*' } | Select-Object -First 1
                    $a ? "$a" : 'no-address.invalid' } }
            )) { @{ List = $list; Name = $case.Name; Server = $case.Server } }
        }
    ) {
        $rule = @{ $List = "\\$(& $Server)\$tail" }
        { New-MxcPolicy | Add-MxcFileRule @rule } | Should -Throw '*reaches this machine*'
    }
    It 'is refused with forward slashes, and in a file' -Skip:(-not $IsWindows) {
        { New-MxcPolicy | Add-MxcFileRule -Deny "//localhost/$($tail.Replace('\', '/'))" } | Should -Throw '*reaches this machine*'
        $file = Join-Path $root 's.mxc.json'
        @{ version = '1.0.0'; filesystem = @{ readonlyPaths = @("\\localhost\$tail") } } | ConvertTo-Json | Set-Content $file
        Assert-Refused { Import-MxcPolicy $file } MxcInvalidPolicy 'filesystem.readonlyPaths'
    }
}

Describe 'A share that may be another machine (Windows)' {
    BeforeAll {
        function Get-ShareGaps($Policy) {
            if (-not $IsWindows) { return }
            @($Service.GetEnforcementGaps($Policy) | Where-Object { $_.Field -eq 'filesystem.deniedPaths' })
        }
    }
    It 'reports a deny on it as not enforced' -Skip:(-not $IsWindows) {
        $p = New-MxcPolicy | Add-MxcFileRule -Deny "$elsewhere\secret"
        (Get-ShareGaps $p).Reason | Should -Match 'network share'
        ($p | Test-MxcPolicy -WarningAction Ignore).IsEnforced | Should -BeFalse
    }
    It 'reports a local deny as not enforced beside a grant on it' -Skip:(-not $IsWindows) {
        $p = New-MxcPolicy | Add-MxcFileRule -ReadOnly $elsewhere -Deny $local
        (Get-ShareGaps $p).Reason | Should -Match 'not known to hold'
    }
    It 'reports nothing for a grant on it with no deny' -Skip:(-not $IsWindows) {
        Get-ShareGaps (New-MxcPolicy | Add-MxcFileRule -ReadWrite $elsewhere) | Should -BeNullOrEmpty
    }
}

Describe 'A mapped drive (Windows)' {
    BeforeAll {
        $script:drive = $null
        if (-not $IsWindows) { return }
        # Another test file may take a letter at the same moment, so try several.
        foreach ($letter in [char[]](90..80)) {
            if (Test-Path "$($letter):\") { continue }
            $null = & net use "$($letter):" "\\localhost\$($local.Replace(':', '$'))" /persistent:no 2>&1
            if ($LASTEXITCODE -eq 0) { $script:drive = "$($letter):"; break }
        }
    }
    AfterAll { if ($drive) { $null = & net use $drive /delete /y 2>&1 } }
    It 'to this machine is refused like the share (Windows; needs access to its administrative share)' -Skip:(-not $IsWindows) {
        if (-not $drive) { Set-ItResult -Skipped -Because 'the administrative share could not be mapped'; return }
        { New-MxcPolicy | Add-MxcFileRule -ReadOnly "$drive\" } | Should -Throw '*volume root*'
        Set-Content "$local/in.txt" x
        { New-MxcPolicy | Add-MxcFileRule -ReadOnly "$drive\in.txt" } | Should -Throw '*reaches this machine*'
    }
}

Describe 'A read-only rule beside a read-write grant on a share (Windows)' {
    It 'is warned about, and is not a gap' -Skip:(-not $IsWindows) {
        $p = New-MxcPolicy | Add-MxcFileRule -ReadWrite $elsewhere -ReadOnly $local
        $r = $p | Test-MxcPolicy -WarningAction Ignore
        "$($r.Warnings)" | Should -Match 'read-only rule does not hold'
        @($r.Gaps | Where-Object Field -Like 'filesystem.*') | Should -BeNullOrEmpty
    }
    It 'is warned about for the trusted folders, with no read-only rule' -Skip:(-not $IsWindows) {
        $warnings = "$((New-MxcPolicy | Add-MxcFileRule -ReadWrite $elsewhere | Test-MxcPolicy -WarningAction Ignore).Warnings)"
        $warnings | Should -Match 'folders this shell trusts'
        $warnings | Should -Not -Match 'read-only rule'
    }
    It 'is not warned about for a read-only grant on a share' -Skip:(-not $IsWindows) {
        $r = New-MxcPolicy | Add-MxcFileRule -ReadOnly $elsewhere | Test-MxcPolicy -WarningAction Ignore
        "$($r.Warnings)" | Should -Not -Match 'network share'
    }
}
