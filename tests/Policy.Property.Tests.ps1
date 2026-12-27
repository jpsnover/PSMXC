# Policies generated at random, checked against real containers: what a container can reach must be what IsPathGranted
# says, and a merge must never reach more than its inputs allow. Set MXC_TEST_SEED to repeat a run,
# and WSLENV=MXC_TEST_SEED as well for it to reach the Linux run.
BeforeDiscovery {
    $seed = $env:MXC_TEST_SEED ? [int]$env:MXC_TEST_SEED : [Random]::Shared.Next(1, 1000000)
    $cases = foreach ($link in $false, $true) { foreach ($i in 0..4) { @{ Link = $link; Seed = $seed + $i; Kind = $link ? 'with links' : 'without links' } } }
    $networkSeed = @(@{ Seed = $seed })
}
BeforeAll {
    Import-Module "$PSScriptRoot/helpers/MxcTest.psm1" -Force
    Import-Module $env:MXC_TEST_MODULE
    $service = [Microsoft.PowerShell.Mxc.MxcServices]::Get[Microsoft.PowerShell.Mxc.IMxcPolicyService]()
    $work = (New-Item -ItemType Directory (Join-Path $TestDrive work)).FullName
    $trees = @{ $false = New-MxcTestTree (Join-Path $TestDrive plain); $true = New-MxcTestTree (Join-Path $TestDrive linked) -Link }

    # Every link in the tree leads to a folder of the tree, which the unique text in it identifies.
    $realOf = @{}
    foreach ($path in @($trees[$true].Links) + $trees[$true].Below) {
        $probe = Join-Path $path "$([guid]::NewGuid().ToString('n')).id"; [IO.File]::WriteAllText($probe, '')
        $realOf[$path] = $trees[$true].Folders | Where-Object { Test-Path -LiteralPath (Join-Path $_ (Split-Path $probe -Leaf)) } | Select-Object -First 1
        Remove-Item -LiteralPath $probe
    }

    function New-RandomPolicy([Random] $Random, $Tree) {
        $policy = New-MxcPolicy | Set-MxcUiRule -AllowUi | Add-MxcFileRule -ReadWrite $work
        # Links are few, so they are drawn twice as often.
        $pool = @($Tree.Folders) + $Tree.Links + $Tree.Links + $Tree.Below
        foreach ($kind in 'ReadOnlyPaths', 'ReadWritePaths', 'DeniedPaths') {
            for ($i = $Random.Next(1, 4); $i -gt 0; $i--) { $policy.$kind.Add($pool[$Random.Next($pool.Count)]) }
        }
        $policy
    }
    # Two digits, read and write: '10' can read only.
    function Get-Said($Policy, $Folder) { "$([int]$service.IsPathGranted($Policy, (Join-Path $Folder f.txt), $false))$([int]$service.IsPathGranted($Policy, (Join-Path $Folder new.txt), $true))" }
    function Get-Least($A, $B) { "$([Math]::Min([int]"$($A[0])", [int]"$($B[0])"))$([Math]::Min([int]"$($A[1])", [int]"$($B[1])"))" }
    # Follows a path one name at a time, as the kernel does: the real folder, and where each link on the way really lies.
    function Get-Walk([string] $Path) {
        $root = $trees[$true].Root; $real = $root; $links = [Collections.Generic.List[string]]::new()
        $todo = [Collections.Generic.Stack[string]]::new()
        $push = { param($text) $names = @($text -split '[\\/]' -ne ''); [array]::Reverse($names); foreach ($n in $names) { $todo.Push($n) } }
        if (-not $Path.StartsWith("$root$([IO.Path]::DirectorySeparatorChar)")) { return [pscustomobject]@{ Real = $Path; Links = $links } }
        & $push $Path.Substring($root.Length)
        while ($todo.Count) {
            $name = $todo.Pop()
            if ($name -eq '..') { $real = Split-Path $real; continue }
            $next = Join-Path $real $name; $target = [IO.DirectoryInfo]::new($next).LinkTarget
            if (-not $target) { $real = $next; continue }
            $links.Add($next)
            if ([IO.Path]::IsPathRooted($target)) { $real = $root; $target = $target.Substring($root.Length) }
            & $push $target
        }
        [pscustomobject]@{ Real = $real; Links = $links }
    }
    # D41: the links the rules go through that lie below a folder the policy makes writable. One is enough for a refusal.
    function Get-WritableLink($Policy) {
        $root = $trees[$true].Root
        foreach ($rule in @($Policy.ReadOnlyPaths) + $Policy.ReadWritePaths + $Policy.DeniedPaths) {
            foreach ($link in (Get-Walk $rule).Links) {
                for ($up = Split-Path $link; $up.Length -gt $root.Length; $up = Split-Path $up) { if ((Get-Said $Policy $up)[1] -eq '1') { $link; break } }
            }
        }
    }
    function Get-RealPolicy($Policy) {
        $copy = New-MxcPolicy | Set-MxcUiRule -AllowUi
        foreach ($kind in 'ReadOnlyPaths', 'ReadWritePaths', 'DeniedPaths') { foreach ($p in $Policy.$kind) { $copy.$kind.Add((Get-Walk $p).Real) } }
        $copy
    }
    function Get-Refusal($Policy) {
        try { $null = $service.ToMxcJson($Policy, $null) } catch { return $_.Exception.GetBaseException().ErrorId }
    }
    function Get-Text($Policy) { "ro[$($Policy.ReadOnlyPaths -join ' ')] rw[$($Policy.ReadWritePaths -join ' ')] deny[$($Policy.DeniedPaths -join ' ')]" }
}

Describe 'Generated file rules in real containers' {
    It 'reach what IsPathGranted says, and a merge reaches no more than its inputs allow (<Kind>, seed <Seed>)' -ForEach $cases {
        $tree = $trees[$Link]; $random = [Random]::new($Seed); $linked = @($tree.Links) + $tree.Below; $folders = @($tree.Folders) + $linked
        $left = New-RandomPolicy $random $tree; $right = New-RandomPolicy $random $tree
        $all = [ordered]@{ left = $left; Intersect = ($left, $right | Merge-MxcPolicy); Union = ($left, $right | Merge-MxcPolicy -Mode Union) }
        $wrong = foreach ($name in @($all.Keys)) {
            # A rule through a link the container could change must be refused, and no other (D41). The same policy with the
            # real paths written, as the error advises, must then hold in a container.
            $changeable = @(if ($Link) { Get-WritableLink $all[$name] }); $refusal = Get-Refusal $all[$name]
            if ("$refusal" -ne ($changeable ? 'MxcRuleThroughWritableLink' : '')) { "${name}: refusal '$refusal' but the links it could change are [$($changeable -join ' ')] in $(Get-Text $all[$name])" }
            if ($refusal) { $all[$name] = Get-RealPolicy $all[$name] }
            foreach ($a in Get-MxcTestAccess $all[$name] $folders -Work $work) {
                $real = "$([int]$a.Read)$([int]$a.Write)"
                # However the container spells a folder, the rules for the real one are the limit: a link must not lead round a deny.
                $folder = $a.Folder -in $linked ? $realOf[$a.Folder] : $a.Folder
                $said = Get-Said $all[$name] $folder; $l = Get-Said $left $folder; $r = Get-Said $right $folder
                # On Linux a container may lack the link itself, so it can reach less by that name. For reading, IsPathGranted
                # must know that; for writing it answers for the real folder.
                if ($a.Folder -in $linked -and (Get-Said $all[$name] $a.Folder)[0] -ne $real[0]) { "${name}: $($a.Folder) container=$real IsPathGranted=$(Get-Said $all[$name] $a.Folder) by the link's name in $(Get-Text $all[$name])" }
                $less = $IsLinux -and $a.Folder -in $linked -and (Get-Least $real $said) -eq $real
                if ($real -ne $said -and -not $less) { "${name}: $($a.Folder) container=$real IsPathGranted=$said in $(Get-Text $all[$name])" }
                if ($name -eq 'Intersect' -and $said -ne (Get-Least $l $r)) { "Intersect: $($a.Folder) merged=$said left=$l right=$r from $(Get-Text $left) and $(Get-Text $right)" }
                if ($name -eq 'Intersect' -and (Get-Least $real (Get-Least $l $r)) -ne $real) { "Intersect reaches too much: $($a.Folder) container=$real left=$l right=$r" }
            }
        }
        $wrong | Should -BeNullOrEmpty
    }
}

Describe 'Generated network rules' {
    It 'merge to what both allow, or what either allows and neither denies (seed <Seed>)' -ForEach $networkSeed {
        $random = [Random]::new($Seed)
        $blocks = '10.0.0.0/8', '10.1.0.0/16', '10.1.2.0/24', '10.1.2.3/32', '10.2.0.0/16', '0.0.0.0/0', '192.0.2.0/24'
        $inside = @{ '10.9.9.9' = 0, 5; '10.1.9.9' = 0, 1, 5; '10.1.2.9' = 0, 1, 2, 5; '10.1.2.3' = 0, 1, 2, 3, 5; '10.2.0.1' = 0, 4, 5; '192.0.2.7' = 5, 6; '8.8.8.8' = , 5 }
        $new = {
            $p = [Microsoft.PowerShell.Mxc.MxcPolicy]::new(); $p.EgressDefaultAllow = $random.Next(4) -eq 0
            foreach ($list in $p.EgressAllow, $p.EgressDeny) {
                for ($i = $random.Next(0, 4); $i -gt 0; $i--) {
                    $protocol = @($null, 'tcp', 'udp', 'icmp', 'any')[$random.Next(5)]
                    $port = $protocol -eq 'icmp' ? $null : @($null, 80, 443)[$random.Next(3)]
                    $list.Add([Microsoft.PowerShell.Mxc.MxcNetworkRule]::new($blocks[$random.Next($blocks.Count)], $protocol ?? [NullString]::Value, $port, [NullString]::Value))
                }
            }
            $p
        }
        # An independent reading of the rules. Merged blocks are always among the ones above.
        $hits = { param($rules, $ip, $protocol, $port) foreach ($r in $rules) {
            if ($blocks.IndexOf($r.Cidr) -in $inside[$ip] -and ($r.Protocol -in $null, '', 'any', $protocol) -and ($null -eq $r.Port -or $r.Port -eq $port)) { return $true } }; $false }
        $reach = { param($p, $ip, $protocol, $port) -not (& $hits $p.EgressDeny $ip $protocol $port) -and ($p.EgressDefaultAllow -or (& $hits $p.EgressAllow $ip $protocol $port)) }
        $wrong = foreach ($n in 1..60) {
            $a = & $new; $b = & $new
            $both = $a, $b | Merge-MxcPolicy; $either = $a, $b | Merge-MxcPolicy -Mode Union
            foreach ($ip in $inside.Keys) { foreach ($q in @('tcp', 80), @('tcp', 443), @('udp', 443), @('tcp', 22), @('icmp', $null)) {
                $x = & $reach $a $ip @q; $y = & $reach $b $ip @q
                if ((& $reach $both $ip @q) -ne ($x -and $y)) { "Intersect $n $ip $q" }
                $denied = (& $hits $a.EgressDeny $ip @q) -or (& $hits $b.EgressDeny $ip @q)
                if ((& $reach $either $ip @q) -ne (($x -or $y) -and -not $denied)) { "Union $n $ip $q" }
            } }
        }
        $wrong | Select-Object -First 5 | Should -BeNullOrEmpty
    }
}
