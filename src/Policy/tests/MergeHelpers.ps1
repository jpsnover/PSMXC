# Shared by the Merge*.Tests.ps1 files. Dot-source it in BeforeAll.
. "$PSScriptRoot/Helpers.ps1"
Set-TestStore (New-TestRoot store)
$script:root = New-TestRoot m
function P([string] $Relative) { Join-Path $root $Relative }
function New-Files([string[]] $ReadOnly, [string[]] $ReadWrite, [string[]] $Deny) {
    $p = New-MxcPolicy
    foreach ($x in $ReadOnly) { $p.ReadOnlyPaths.Add((P $x)) }
    foreach ($x in $ReadWrite) { $p.ReadWritePaths.Add((P $x)) }
    foreach ($x in $Deny) { $p.DeniedPaths.Add((P $x)) }
    $p
}
function New-Net([switch] $DefaultAllow, $Allow, $Deny) {
    $p = New-MxcPolicy
    $p.EgressDefaultAllow = $DefaultAllow
    foreach ($r in $Allow) { $p.EgressAllow.Add((New-Rule $r)) }
    foreach ($r in $Deny) { $p.EgressDeny.Add((New-Rule $r)) }
    $p
}
# $null would reach a string parameter as ''.
function New-Rule($r) {
    $protocol = [NullString]::Value
    if ($r[1]) { $protocol = $r[1] }
    [Microsoft.PowerShell.Mxc.MxcNetworkRule]::new($r[0], $protocol, $r[2], [NullString]::Value)
}
function Rules($Rules) { @($Rules | ForEach-Object { "$($_.Cidr) $($_.Protocol) $($_.Port)".Trim() } | Sort-Object) }

# Cases First..Last of one seeded sequence, so the files that share it test different cases of the same set.
# A failure names the seed and the case and lists both policies.
function Test-Combinations([int] $First, [int] $Last) {
    $seed = 7
    $random = [Random]::new($seed)
    $places = 'a', 'a/b', 'a/b/c', 'a/d', 'e', 'e/f'
    foreach ($i in 1..$Last) {
        $listing = @()
        $sides = foreach ($side in 0..1) {
            $policy = New-MxcPolicy
            $rules = foreach ($place in $places) {
                switch ($random.Next(5)) {
                    0 { $policy.ReadOnlyPaths.Add((P $place)); "read-only $place" }
                    1 { $policy.ReadWritePaths.Add((P $place)); "read-write $place" }
                    2 { $policy.DeniedPaths.Add((P $place)); "deny $place" }
                }
            }
            $listing += "policy $($side + 1): $($rules -join ', ')"
            $policy
        }
        if ($i -lt $First) { continue }
        try {
            $both = $Service.Intersect($sides[0], $sides[1])
            $any = $sides | Merge-MxcPolicy -Mode Union
            foreach ($probe in $places + 'a/b/c/g' + 'h') {
                foreach ($write in $false, $true) {
                    $left = $Service.IsPathGranted($sides[0], (P $probe), $write)
                    $right = $Service.IsPathGranted($sides[1], (P $probe), $write)
                    $Service.IsPathGranted($both, (P $probe), $write) | Should -Be ($left -and $right) -Because "intersect at $probe write=$write"
                    # A union never grants more than the two sides together.
                    if ($Service.IsPathGranted($any, (P $probe), $write)) { ($left -or $right) | Should -BeTrue -Because "union at $probe write=$write" }
                }
            }
        } catch {
            throw "seed $seed, case $i`n$($listing -join "`n")`n$_"
        }
    }
}
