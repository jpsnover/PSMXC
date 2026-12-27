BeforeAll {
    . "$PSScriptRoot/Helpers.ps1"
    Set-TestStore (New-TestRoot store)
    $script:root = New-TestRoot paths
    $script:linkType = $IsWindows ? 'Junction' : 'SymbolicLink'
    function New-Link([string] $Path, [string] $Target) { $null = New-Item -ItemType $linkType -Path $Path -Value $Target; $Path }
}

Describe 'A link whose target climbs with .. (Linux: Windows resolves .. in the text)' {
    BeforeAll {
        if (-not $IsLinux) { return }
        $script:tree = New-Folder "$root/climb/tree"
        $script:outside = New-Folder "$root/climb/outside/a"
        $null = New-Item -ItemType SymbolicLink "$tree/up" -Value $outside
        & ln -s up/.. "$tree/evil"
        & ln -s missing/.. "$tree/broken"
        & ln -s loop "$tree/loop"
    }
    It 'follows the link before it climbs (Linux)' -Skip:(-not $IsLinux) {
        $p = New-MxcPolicy | Add-MxcFileRule -ReadOnly "$tree/evil"
        $Service.IsPathGranted($p, "$root/climb/outside/x", $false) | Should -BeTrue
        $Service.IsPathGranted($p, "$tree/x", $false) | Should -BeFalse
    }
    It 'grants nothing through <_>, which the kernel cannot resolve either (Linux)' -Skip:(-not $IsLinux) -ForEach 'broken', 'loop' {
        $p = New-MxcPolicy | Add-MxcFileRule -ReadOnly $tree
        $Service.IsPathGranted($p, "$tree/$_", $false) | Should -BeFalse
        $Service.IsPathGranted($p, "$tree/$_", $true) | Should -BeFalse
    }
}

Describe 'A volume root through a link' {
    # The link is only told to the module: a real one, left behind, would be a way into the whole disk.
    BeforeAll {
        $script:toRoot = [IO.Path]::Combine($root, 'toroot')
        $script:disk = [IO.Path]::GetPathRoot($root)
    }
    It 'is refused as <_>, with a warning' -ForEach 'ReadOnly', 'ReadWrite', 'Deny' {
        $rule = @{ $_ = $toRoot }
        Invoke-WithPretendLink $toRoot $disk {
            { New-MxcPolicy | Add-MxcFileRule @rule -WarningVariable script:warnings -WarningAction SilentlyContinue } |
                Should -Throw '*volume root*'
        }
        "$script:warnings" | Should -Match 'volume root'
    }
    It 'is refused in a file' {
        $file = Join-Path $root 'r.mxc.json'
        @{ version = '1.0.0'; filesystem = @{ readonlyPaths = @($toRoot) } } | ConvertTo-Json | Set-Content $file
        Invoke-WithPretendLink $toRoot $disk {
            Assert-Refused { Import-MxcPolicy $file } MxcInvalidPolicy 'filesystem.readonlyPaths'
        }
    }
    It 'is not offered by Update-MxcPolicy' {
        $d = [Microsoft.PowerShell.Mxc.MxcDenial]::new($toRoot, 'file', 'read', 1, $null)
        Invoke-WithPretendLink $toRoot $disk {
            $p = $d | Update-MxcPolicy (New-MxcPolicy) -WarningVariable w -WarningAction SilentlyContinue
            $p.ReadOnlyPaths.Count | Should -Be 0
            "$w" | Should -Match 'volume root'
        }
    }
}

Describe 'Update-MxcPolicy and links' {
    It 'adds the real folder, so that changing the link later changes nothing' {
        $first = New-Folder "$root/first"; $second = New-Folder "$root/second"
        $link = New-Link "$root/innocent" $first
        $d = [Microsoft.PowerShell.Mxc.MxcDenial]::new($link, 'file', 'write', 1, $null)
        $p = $d | Update-MxcPolicy (New-MxcPolicy)
        @($p.ReadWritePaths) | Should -Be @($first)
        [IO.Directory]::Delete($link); $null = New-Link $link $second
        $Service.IsPathGranted($p, "$second/x", $false) | Should -BeFalse
    }
}

Describe 'A pattern in a file rule' {
    It 'is refused: <_>' -ForEach '*.pem', 'key?.txt' {
        $pattern = Join-Path $root $_
        { New-MxcPolicy | Add-MxcFileRule -Deny $pattern } | Should -Throw '*wildcards are not supported*'
    }
    It 'is a plain name where a file of that name exists (Linux: Windows has no such names)' -Skip:(-not $IsLinux) {
        Set-Content -LiteralPath "$root/what?" x
        (New-MxcPolicy | Add-MxcFileRule -Deny "$root/what?").DeniedPaths | Should -Be "$root/what?"
    }
}

Describe 'Names Windows cannot have (Windows)' {
    It 'refuses <_>' -Skip:(-not $IsWindows) -ForEach @(
        'C:\x\a<b', 'C:\x\a|b', 'C:\x\f.txt::$DATA', 'C:\x\a \c', 'C:\x\a...\c', 'C:\x\NUL', '\??\C:\x'
    ) {
        $path = $_
        { New-MxcPolicy | Add-MxcFileRule -ReadOnly $path } | Should -Throw '*'
        $p = New-MxcPolicy; $p.DeniedPaths.Add($path)
        { $Service.ToMxcJson($p, $null) } | Should -Throw '*filesystem.deniedPaths*'
    }
}

Describe 'A path that cannot be followed to where it leads' {
    BeforeAll {
        # Two links to each other.
        $script:loop = "$root/loop-a"
        if ($IsWindows) { & cmd /c mklink /J "$root\loop-a" "$root\loop-b" | Out-Null; & cmd /c mklink /J "$root\loop-b" "$root\loop-a" | Out-Null }
        else { & ln -s loop-b "$root/loop-a"; & ln -s loop-a "$root/loop-b" }
        function Get-Gap($Policy, $Field) { @($Service.GetEnforcementGaps($Policy) | Where-Object Field -EQ $Field) }
    }
    AfterAll { if ($IsWindows) { & cmd /c rmdir "$root\loop-a" "$root\loop-b" } }
    It 'is reported for a grant, which may lead anywhere' {
        $p = New-MxcPolicy | Add-MxcFileRule -ReadOnly $loop
        (Get-Gap $p 'filesystem.readonlyPaths').Reason | Should -Match 'cannot be followed'
    }
    It 'is reported for a deny, and for a deny beside such a grant' {
        $denied = New-MxcPolicy | Add-MxcFileRule -Deny $loop
        (Get-Gap $denied 'filesystem.deniedPaths').Reason | Should -Match 'cannot be followed'
        $beside = New-MxcPolicy | Add-MxcFileRule -ReadWrite $loop -Deny (Join-Path $root x)
        (Get-Gap $beside 'filesystem.deniedPaths').Reason | Should -Match 'grant'
    }
    It 'is not reported for a path that is merely missing' {
        $p = New-MxcPolicy | Add-MxcFileRule -ReadOnly (Join-Path $root nothing) -Deny (Join-Path $root nothing/here)
        @($Service.GetEnforcementGaps($p) | Where-Object Field -Like 'filesystem.*') | Should -BeNullOrEmpty
    }
}
