# IsPathGranted against real Bubblewrap containers, over the ways links, grants and denies can lie (t/46).
BeforeAll {
    . "$PSScriptRoot/Helpers.ps1"
    . "$PSScriptRoot/ContainerHelpers.ps1"
    if (-not $IsLinux) { return }
    $script:root = New-TestRoot shapes
    $script:work = New-Folder "$root/work"
    $script:o = "$root/o"; $script:l = "$root/links"
    # Every real folder holds a file 'f', so that 'there' and 'readable' are the same question.
    foreach ($d in 'a/c/e', 'x/sub', 'x/deep', 'y', 'z/sub', 'w', 'out') { Set-Content "$(New-Folder "$o/$d")/f" x }
    Set-Content "$o/a/c/f" x; Set-Content "$o/x/f" x
    $null = New-Folder $l
    & ln -s "$o/a/c" "$l/plain"
    & ln -s "$o/a/c" "$l/first"
    & ln -s first/e "$l/via"               # a link through a link
    & ln -s "$o/x" "$l/L"
    & ln -s "$l/L" "$l/LL"                 # a link to a link
    & ln -s "$l/first/e" "$o/out/via2"     # in a folder, leading through a link outside it
    & ln -s "$o/z" "$o/x/M"                # a link inside a link's target
    & ln -s ../x/deep "$o/w/rel"

    $script:paths = @(
        "$l/via", "$l/first", "$l/first/e", "$l/plain", "$l/plain/e", "$l/L", "$l/L/sub", "$l/L/M/sub", "$l/LL", "$l/LL/sub"
        "$o/a/c", "$o/a/c/e", "$o/x", "$o/x/sub", "$o/x/M/sub", "$o/z/sub", "$o/y", "$o/out/via2", "$o/w/rel", "$o/x/deep"
    ) | ForEach-Object { "$_/f" }
    $script:probe = ($paths | ForEach-Object { "'$_=' + (Test-Path -LiteralPath '$_')" }) -join "`n"
}

Describe 'IsPathGranted agrees with the container (Linux)' {
    It '<Name> (Linux)' -Skip:(-not $IsLinux) -ForEach @(
        @{ Name = 'a grant of a link through a link'; Rules = { @{ ReadOnly = "$l/via" } } }
        @{ Name = 'a link granted and denied, with the real folder below granted'; Rules = { @{ ReadOnly = "$o/a/c/e"; ReadWrite = "$l/plain"; Deny = "$l/plain" } } }
        @{ Name = 'a link that a deny on its target cancels'; Rules = { @{ ReadOnly = "$o/a/c/e"; ReadWrite = "$l/plain"; Deny = "$o/a/c" } } }
        @{ Name = 'a grant below a link'; Rules = { @{ ReadOnly = "$l/L/sub", "$o/y", "$o/x" } } }
        @{ Name = 'a grant through two links'; Rules = { @{ ReadOnly = "$l/L/M/sub" } } }
        @{ Name = 'a grant through two links, inside a denied folder'; Rules = { @{ ReadOnly = "$l/L/M/sub"; Deny = "$o/x" } } }
        @{ Name = 'a grant below a link to a link'; Rules = { @{ ReadOnly = "$l/LL/sub", "$l/L/sub" } } }
        @{ Name = 'a grant of a link to a link, with a deny below'; Rules = { @{ ReadOnly = "$l/LL"; Deny = "$o/x/sub" } } }
        @{ Name = 'a grant written through a link to its folder'; Rules = { @{ ReadOnly = "$l/first/e" } } }
        @{ Name = 'a link in a granted folder, also granted'; Rules = { @{ ReadOnly = "$o/out", "$o/out/via2" } } }
        @{ Name = 'a link in a granted folder whose way is not there'; Rules = { @{ ReadOnly = "$o/out", "$o/a/c/e" } } }
        @{ Name = 'the folder of the links'; Rules = { @{ ReadOnly = $l, "$o/a" } } }
        @{ Name = 'a denied link inside a granted folder'; Rules = { @{ ReadOnly = $l, "$o/a/c/e"; Deny = "$l/plain" } } }
        @{ Name = 'a relative link between granted folders'; Rules = { @{ ReadOnly = "$o/w", "$o/w/rel" } } }
    ) {
        $splat = & $Rules
        $policy = New-MxcPolicy -ForPowerShell | Add-MxcFileRule -ReadWrite $work | Add-MxcFileRule @splat
        $seen = Invoke-Contained $policy $probe
        $wrong = foreach ($path in $paths) {
            if ($seen -notmatch "(?m)^$([regex]::Escape($path))=(True|False)") { "$path was not probed"; continue }
            $there = $Matches[1] -eq 'True'
            if ($Service.IsPathGranted($policy, $path, $false) -ne $there) { "$($path.Replace($root, '')): the container says $there" }
        }
        $wrong | Should -BeNullOrEmpty
    }
}
