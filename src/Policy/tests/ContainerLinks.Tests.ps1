# IsPathGranted against a real Bubblewrap container: it must not promise a path the container does not have.
BeforeAll {
    . "$PSScriptRoot/Helpers.ps1"
    . "$PSScriptRoot/ContainerHelpers.ps1"
    if (-not $IsLinux) { return }
    $script:root = New-TestRoot links
    $script:work = New-Folder "$root/work"
    foreach ($d in 'real/sub', 'other', 'hidden', 'p/q') { Set-Content "$(New-Folder "$root/$d")/f.txt" x }
    Set-Content "$root/real/f.txt" x
    & ln -s "$root/real" "$root/granted-link"       # a grant written as a link
    & ln -s "$root/other" "$root/hidden/shortcut"   # a link in a folder that is not granted
    & ln -s "$root/p" "$root/plink"                 # a link above a granted folder
    & ln -s "$root/other" "$root/real/inner"        # inside a grant, to another grant
    & ln -s "$root/hidden" "$root/real/out"         # inside a grant, to an ungranted folder
    $script:policy = New-MxcPolicy -ForPowerShell |
        Add-MxcFileRule -ReadWrite $work -ReadOnly "$root/granted-link", "$root/other", "$root/plink/q"
    $script:paths = 'granted-link/f.txt', 'granted-link/sub/f.txt', 'granted-link/inner/f.txt', 'plink/q/f.txt', 'other/f.txt',
        'hidden/shortcut/f.txt', 'granted-link/out/shortcut/f.txt', 'hidden/f.txt'
    $probe = ($paths | ForEach-Object { "'$_=' + (Test-Path -LiteralPath '$root/$_')" }) -join "`n"
    $script:seen = Invoke-Contained $policy $probe
}

Describe 'IsPathGranted for reading, against the container (Linux)' {
    It 'agrees for <_> (Linux)' -Skip:(-not $IsLinux) -ForEach @(
        'granted-link/f.txt', 'granted-link/sub/f.txt', 'granted-link/inner/f.txt', 'plink/q/f.txt', 'other/f.txt',
        'hidden/shortcut/f.txt', 'granted-link/out/shortcut/f.txt', 'hidden/f.txt'
    ) {
        $seen | Should -Match "(?m)^$([regex]::Escape($_))=(True|False)"
        $there = $seen -match "(?m)^$([regex]::Escape($_))=True"
        $Service.IsPathGranted($policy, "$root/$_", $false) | Should -Be $there
    }
    It 'still says a writable folder is writable through a link the container lacks (Linux)' -Skip:(-not $IsLinux) {
        $p = New-MxcPolicy | Add-MxcFileRule -ReadWrite "$root/other"
        $Service.IsPathGranted($p, "$root/hidden/shortcut/new", $true) | Should -BeTrue
        $Service.IsPathGranted($p, "$root/hidden/shortcut/new", $false) | Should -BeFalse
    }
}

Describe 'A merge keeps the link names both sides had (Linux)' {
    BeforeAll {
        if (-not $IsLinux) { return }
        Set-Content "$(New-Folder "$root/real/kept")/f.txt" x
        $script:mine = New-MxcPolicy -ForPowerShell | Add-MxcFileRule -ReadWrite $work -ReadOnly "$root/granted-link", "$root/real" -Deny "$root/real/sub"
        $script:theirs = New-MxcPolicy -ForPowerShell | Add-MxcFileRule -ReadWrite $work -ReadOnly "$root/granted-link/kept", "$root/granted-link/sub"
        $script:merged = $mine, $theirs | Merge-MxcPolicy
        $probe = ('real/kept', 'granted-link/kept', 'granted-link/sub', 'granted-link' |
            ForEach-Object { "'$_=' + (Test-Path -LiteralPath '$root/$_/f.txt')" }) -join "`n"
        $script:seen = Invoke-Contained $merged $probe
    }
    It 'reaches <Path>: <There> (Linux)' -Skip:(-not $IsLinux) -ForEach @(
        @{ Path = 'real/kept'; There = $true }
        @{ Path = 'granted-link/kept'; There = $true }
        @{ Path = 'granted-link/sub'; There = $false }    # one side denies it
        @{ Path = 'granted-link'; There = $false }        # one side grants only folders below it
    ) {
        $seen | Should -Match "(?m)^$Path=$There"
        $Service.IsPathGranted($merged, "$root/$Path/f.txt", $false) | Should -Be $There
    }
    It 'drops a link that one side does not have (Linux)' -Skip:(-not $IsLinux) {
        $physical = New-MxcPolicy | Add-MxcFileRule -ReadOnly "$root/real"
        $r = $mine, $physical | Merge-MxcPolicy
        $r.ReadOnlyPaths | Where-Object { $_ -like "*granted-link*" } | Should -BeNullOrEmpty
        ($mine, $physical | Merge-MxcPolicy -Mode Union).ReadOnlyPaths | Should -Contain "$root/granted-link"
    }
}
