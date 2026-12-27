# Windows only: an 8.3 short name and a subst drive are other names for a folder. A merge must see through them, or it
# keeps one side's grant below the other side's deny (t/43).
BeforeAll {
    . "$PSScriptRoot/Helpers.ps1"
    Set-TestStore (New-TestRoot store)
    $script:short = $null; $script:drive = $null
    if (-not $IsWindows) { return }
    $script:root = New-TestRoot alias
    $script:long = New-Folder "$root/a/long name dir"
    $script:below = New-Folder "$long/sub"
    $name = Split-Path (New-Object -ComObject Scripting.FileSystemObject).GetFolder($long).ShortPath -Leaf
    # 8.3 names can be turned off for a volume.
    if ($name -ne 'long name dir') { $script:short = "$root\a\$name" }
    foreach ($letter in [char[]](79..70)) {
        if (Test-Path "$($letter):\") { continue }
        & subst "$($letter):" "$root\a" | Out-Null
        if ($LASTEXITCODE -eq 0) { $script:drive = "$($letter):"; break }
    }
}
AfterAll { if ($drive) { & subst $drive /d | Out-Null } }

Describe 'A deny written another way (Windows)' {
    BeforeAll {
        function Assert-Dropped([string] $Deny) {
            $mine = New-MxcPolicy | Add-MxcFileRule -ReadOnly "$root/a" -Deny $Deny
            foreach ($grant in $long, $below) {
                $theirs = New-MxcPolicy | Add-MxcFileRule -ReadOnly "$root/a", $grant
                foreach ($mode in 'Intersect', 'Union') {
                    $r = $mine, $theirs | Merge-MxcPolicy -Mode $mode
                    $r.ReadOnlyPaths | Should -Not -Contain $grant
                    $Service.IsPathGranted($r, "$below\f.txt", $false) | Should -BeFalse
                }
            }
        }
    }
    It 'holds through a merge as an 8.3 name (Windows)' -Skip:(-not $IsWindows) {
        if (-not $short) { Set-ItResult -Skipped -Because 'this volume has no 8.3 names'; return }
        Assert-Dropped $short
    }
    It 'holds through a merge as a subst drive (Windows)' -Skip:(-not $IsWindows) {
        Assert-Dropped "$drive\long name dir"
    }
}
