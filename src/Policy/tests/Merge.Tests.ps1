BeforeAll {
    . "$PSScriptRoot/MergeHelpers.ps1"
}

Describe 'Intersect: files' {
    It 'keeps the narrower of nested paths' {
        $r = (New-Files -ReadOnly a), (New-Files -ReadOnly a/b) | Merge-MxcPolicy
        $r.ReadOnlyPaths | Should -Be @(P a/b)
    }
    It 'gives read-only when one side is read-write and the other read-only' {
        $r = (New-Files -ReadWrite a), (New-Files -ReadOnly a) | Merge-MxcPolicy
        $r.ReadOnlyPaths | Should -Be @(P a)
        $r.ReadWritePaths.Count | Should -Be 0
    }
    It 'grants nothing for unrelated paths' {
        $r = (New-Files -ReadWrite a), (New-Files -ReadWrite ab) | Merge-MxcPolicy
        $r.ReadOnlyPaths.Count + $r.ReadWritePaths.Count | Should -Be 0
    }
    It 'keeps every deny, and a deny beats a deeper grant of the other side' {
        $r = (New-Files -ReadOnly a -Deny a/s), (New-Files -ReadOnly a/s/t -Deny z) | Merge-MxcPolicy
        $r.DeniedPaths | Should -Contain (P a/s)
        $r.DeniedPaths | Should -Contain (P z)
        $Service.IsPathGranted($r, (P a/s/t), $false) | Should -BeFalse
    }
    It 'does not follow a link out of the other side grant' {
        $mine = New-Folder (P box); $secret = New-Folder (P secret)
        $link = Join-Path $mine link
        $null = New-Item -ItemType ($IsWindows ? 'Junction' : 'SymbolicLink') -Path $link -Target $secret
        $r = (New-Files -ReadWrite box), (New-Files -ReadWrite box/link) | Merge-MxcPolicy
        $r.ReadWritePaths.Count | Should -Be 0
        $Service.IsPathGranted($r, $secret, $false) | Should -BeFalse
    }
}

Describe 'Seatbelt: a deny always wins' {
    It 'does not count a grant under a denied folder' {
        $p = New-Files -ReadOnly a, a/s/t -Deny a/s
        $p.Containment = 'seatbelt'
        $Service.IsPathGranted($p, (P a/x), $false) | Should -BeTrue
        $Service.IsPathGranted($p, (P a/s/t), $false) | Should -BeFalse
    }
    It 'drops such a grant in a merge' {
        $p = New-Files -ReadOnly a, a/s/t -Deny a/s
        $p.Containment = 'seatbelt'
        $r = $p, (New-Files -ReadOnly a) | Merge-MxcPolicy
        $r.Containment | Should -Be seatbelt
        $r.ReadOnlyPaths | Should -Be @(P a)
        $r.DeniedPaths | Should -Be @(P a/s)
    }
}

Describe 'Merge-MxcPolicy' {
    It 'folds any number of policies, by object or name, and can rename the result' {
        New-Files -ReadWrite a/b | Register-MxcPolicy -Name Narrow
        $r = Merge-MxcPolicy -Policy (New-Files -ReadWrite a), 'Narrow', (New-Files -ReadOnly a) -Name Result
        $r.Name | Should -Be Result
        $r.ReadOnlyPaths | Should -Be @(P a/b)
    }
    It 'refuses an invalid input' {
        $bad = New-MxcPolicy; $bad.ReadOnlyPaths.Add('relative')
        Assert-Refused { (New-MxcPolicy), $bad | Merge-MxcPolicy } MxcInvalidPolicy 'filesystem.readonlyPaths'
    }
}
