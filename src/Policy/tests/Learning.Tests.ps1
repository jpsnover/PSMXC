BeforeAll {
    . "$PSScriptRoot/Helpers.ps1"
    Set-TestStore (New-TestRoot store)
    $script:root = New-TestRoot work
    function New-Denial($Resource, $Type = 'file', $Access = 'read') {
        [Microsoft.PowerShell.Mxc.MxcDenial]::new($Resource, $Type, $Access, 1, $null)
    }
}

Describe 'ReadDenials' {
    It 'reads the denial report MXC writes' {
        $json = @'
{ "denials": [
    { "resource": "C:\\data\\in.txt", "resourceType": "file", "accessType": "read", "pid": 1234, "filetime": "134000000000000000" },
    { "resource": "tcp://203.0.113.10:443", "resourceType": "network", "accessType": "unknown", "pid": 0 }
  ],
  "summary": { "exitCode": 0, "totalDenials": 2, "deniedResourcesTruncated": false } }
'@
        $d = $Service.ReadDenials($json)
        $d.Count | Should -Be 2
        $d[0].Resource | Should -Be 'C:\data\in.txt'
        $d[0].Pid | Should -Be 1234
        $d[0].Time | Should -Be ([DateTime]::FromFileTimeUtc(134000000000000000))
        $d[1].ResourceType | Should -Be network
        $d[1].Time | Should -BeNullOrEmpty
    }
    It 'refuses <Json>' -ForEach @(
        @{ Json = 'x' }, @{ Json = '{}' }, @{ Json = '[]' }, @{ Json = '{"denials":[1]}' }, @{ Json = '{"denials":[{"resource":"a"}]}' }
    ) {
        Assert-Refused { $Service.ReadDenials($Json) } MxcDenialsInvalid
    }
}

Describe 'A denial report is hostile input' {
    BeforeAll {
        function New-Report([string] $Resource = 'a', [string] $Type = 'file', [string] $Extra = '') {
            "{`"denials`":[{`"resource`":`"$Resource`",`"resourceType`":`"$Type`",`"accessType`":`"read`"$Extra}]}"
        }
        function Update-Quietly($Denials) {
            $w = @()
            $p = $Denials | Update-MxcPolicy (New-MxcPolicy) -WarningVariable w -WarningAction SilentlyContinue
            [pscustomobject]@{ Policy = $p; Warnings = @($w | ForEach-Object Message) }
        }
    }
    It 'is refused with its own error, not a crash, when it holds <Name>' -ForEach @(
        @{ Name = 'half a surrogate pair in a value'; Make = { New-Report 'C:\\a\ud800' } }
        @{ Name = 'half a surrogate pair in a key'; Make = { New-Report -Extra ',"\udc00":1' } }
        @{ Name = 'half a surrogate pair not escaped'; Make = { New-Report "a$([char]0xD800)" } }
        @{ Name = 'nesting far too deep'; Make = { '{"denials":[' + ('[' * 100000) + (']' * 100000) + ']}' } }
        @{ Name = 'a cut-off report'; Make = { (New-Report).Substring(0, 30) } }
        @{ Name = 'a second document'; Make = { (New-Report) + '{}' } }
        @{ Name = 'a number for a resource'; Make = { '{"denials":[{"resource":1,"resourceType":"file","accessType":"read"}]}' } }
        @{ Name = 'a null record'; Make = { '{"denials":[null]}' } }
    ) {
        $json = & $Make
        Assert-Refused { $Service.ReadDenials($json) } MxcDenialsInvalid
    }
    It 'reads a record whose numbers are nonsense, without them' {
        $d = $Service.ReadDenials((New-Report -Extra ',"pid":1e400,"filetime":"99999999999999999999"'))
        $d.Count | Should -Be 1
        $d[0].Pid | Should -Be 0
        $d[0].Time | Should -BeNullOrEmpty
    }
    It 'skips a record too big to be real, with a short warning, and goes on' {
        $long = (Join-Path $root x) + ('/a' * 500000)
        $r = Update-Quietly @(
            New-Denial $long
            New-Denial ('tcp://' + ('1' * 1000000) + ':443') network unknown
            New-Denial ('a' * 1000000) capability unknown
            New-Denial "$root/x" ('t' * 1000000)
            New-Denial "$root/x" file ('r' * 1000000)
            New-Denial "$root/kept")
        @($r.Policy.ReadOnlyPaths) | Should -Be @(Join-Path $root kept)
        $r.Policy.EgressAllow.Count + $r.Policy.Capabilities.Count | Should -Be 0
        $r.Warnings.Count | Should -Be 5
        ($r.Warnings | Measure-Object Length -Maximum).Maximum | Should -BeLessThan 1000
        # Just over the limit: PowerShell itself takes minutes to resolve a path the size of the one above.
        { New-MxcPolicy | Add-MxcFileRule -ReadOnly $long.Substring(0, 40000) } | Should -Throw '*longer than any path*'
    }
    It 'never runs what a record says' {
        $marker = Join-Path $root ran.txt
        $code = "`$(Set-Content '$marker' ran)"
        $d = $Service.ReadDenials((New-Report ((Join-Path $root $code) -replace '\\', '\\')))
        $d[0].Resource | Should -BeLike "*$([WildcardPattern]::Escape($code))"
        $null = Update-Quietly @($d; New-Denial $code; New-Denial $code network; New-Denial $code capability; New-Denial "$root/x" $code)
        $null = $d | Format-List | Out-String
        $marker | Should -Not -Exist
    }
    It 'keeps escapes and marks that reorder text away from the terminal' {
        $r = Update-Quietly @(
            New-Denial "$root/x" "f`e]0;title`a`e[2J"
            New-Denial "$root/x" file "read`e[31m"
            # Shown in a confirmation, this would read as another path than the one granted.
            New-Denial "$root/$([char]0x202E)txt.exe")
        $r.Policy.ReadOnlyPaths.Count | Should -Be 0
        $r.Warnings.Count | Should -Be 3
        "$($r.Warnings)" | Should -Not -Match "[`e`a$([char]0x202E)]"
    }
    It 'does not reach for a server that a record names: <Resource> (Windows: only Windows has such paths)' -Skip:(-not $IsWindows) -ForEach @(
        # An address set aside for documentation. Looking at it would take seconds and send the user's credentials.
        @{ Resource = '\\192.0.2.1\share\x' }, @{ Resource = '//192.0.2.1/share/x' }
    ) {
        $r = Update-Quietly (New-Denial $Resource)
        $r.Policy.ReadOnlyPaths.Count | Should -Be 0
        "$($r.Warnings)" | Should -Match 'not looked into'
    }
}

Describe 'Update-MxcPolicy' {
    It 'turns file denials into read-only or read-write rules' {
        $p = New-MxcPolicy
        $new = (New-Denial "$root/in.txt"), (New-Denial "$root/out.txt" file write), (New-Denial "$root/run" file execute) | Update-MxcPolicy $p
        $new.ReadOnlyPaths | Should -Be @((Join-Path $root in.txt), (Join-Path $root run))
        $new.ReadWritePaths | Should -Be @(Join-Path $root out.txt)
        $p.ReadOnlyPaths.Count | Should -Be 0
    }
    It 'upgrades a read rule to read-write and skips what is already granted' {
        $p = New-MxcPolicy | Add-MxcFileRule -ReadOnly "$root/f" -ReadWrite "$root/w"
        $new = (New-Denial "$root/f" file write), (New-Denial "$root/w/x" file write) | Update-MxcPolicy $p
        $new.ReadWritePaths | Should -Be @((Join-Path $root w), (Join-Path $root f))
        $new.ReadOnlyPaths.Count | Should -Be 0
    }
    It 'turns a network denial into exactly that rule' {
        $new = (New-Denial 'tcp://203.0.113.10:443' network unknown), (New-Denial 'udp://[2001:db8::1]:53' network unknown),
            (New-Denial 'icmp://203.0.113.11' network unknown) | Update-MxcPolicy (New-MxcPolicy)
        $new.EgressAllow.Cidr | Should -Be '203.0.113.10/32', '2001:db8::1/128', '203.0.113.11/32'
        $new.EgressAllow.Protocol | Should -Be 'tcp', 'udp', 'icmp'
        $new.EgressAllow.Port | Should -Be 443, 53, $null
    }
    It 'never proposes a grant from <Resource>' -ForEach @(
        @{ Resource = '203.0.113.10:443' }, @{ Resource = 'tcp://203.0.113.10' }, @{ Resource = 'tcp://example.com:443' },
        @{ Resource = 'http://203.0.113.10:443' }, @{ Resource = 'tcp://203.0.113.10:0' }, @{ Resource = 'tcp://203.0.113.10:99999' },
        @{ Resource = 'tcp://10:443' }, @{ Resource = '' }
    ) {
        $w = @()
        $new = New-Denial $Resource network unknown | Update-MxcPolicy (New-MxcPolicy) -WarningVariable w -WarningAction SilentlyContinue
        $new.EgressAllow.Count | Should -Be 0
        $new.EgressDefaultAllow | Should -BeFalse
        $w.Count | Should -Be 1
    }
    It 'never overrides a deny, for files or the network' {
        $p = New-MxcPolicy | Add-MxcFileRule -Deny "$root/s" | Add-MxcNetworkRule -Egress -Deny -Cidr 203.0.113.0/24
        $w = @()
        $new = (New-Denial "$root/s/key"), (New-Denial 'tcp://203.0.113.10:443' network unknown) |
            Update-MxcPolicy $p -WarningVariable w -WarningAction SilentlyContinue
        $new.ReadOnlyPaths.Count | Should -Be 0
        $new.EgressAllow.Count | Should -Be 0
        $new.DeniedPaths.Count | Should -Be 1
        $w.Count | Should -Be 2
    }
    It 'skips what a policy cannot express: <Type> <Resource>' -ForEach @(
        @{ Type = 'ui'; Resource = 'clipboard'; Access = 'read' }
        @{ Type = 'other'; Resource = 'thing'; Access = 'read' }
        @{ Type = 'file'; Resource = '\Device\HarddiskVolume3\x'; Access = 'read' }
        @{ Type = 'file'; Resource = 'relative.txt'; Access = 'read' }
        @{ Type = 'file'; Resource = '/'; Access = 'read' }
        @{ Type = 'file'; Resource = "/tmp/a`e[2J"; Access = 'read' }
        @{ Type = 'capability'; Resource = 'S-1-15-3-1024'; Access = 'unknown' }
        @{ Type = 'capability'; Resource = 'permissiveLearningMode'; Access = 'unknown' }
    ) {
        $w = @()
        $new = New-Denial $Resource $Type $Access | Update-MxcPolicy (New-MxcPolicy) -WarningVariable w -WarningAction SilentlyContinue
        $new.ReadOnlyPaths.Count + $new.ReadWritePaths.Count + $new.Capabilities.Count + $new.EgressAllow.Count | Should -Be 0
        $w.Count | Should -Be 1
        "$w" | Should -Not -Match "`e"
    }
    It 'skips an unknown file access type' {
        $new = New-Denial "$root/x" file unknown | Update-MxcPolicy (New-MxcPolicy) -WarningAction SilentlyContinue
        $new.ReadOnlyPaths.Count + $new.ReadWritePaths.Count | Should -Be 0
    }
    It 'adds a capability on the Windows process container' -Skip:(-not $IsWindows) {
        $new = New-Denial internetClient capability unknown | Update-MxcPolicy (New-MxcPolicy)
        $new.Capabilities | Should -Be @('internetClient')
    }
    It 'changes nothing with -WhatIf and still returns the policy' {
        $p = New-MxcPolicy -Name Same
        $new = (New-Denial "$root/in.txt"), (New-Denial 'tcp://203.0.113.10:443' network unknown) | Update-MxcPolicy $p -WhatIf
        $new.Name | Should -Be Same
        $new.ReadOnlyPaths.Count + $new.EgressAllow.Count | Should -Be 0
    }
    It 'asks with -Confirm and does what the answer says: <Answer>' -ForEach @(@{ Answer = 'N'; Granted = 0 }, @{ Answer = 'Y'; Granted = 1 }) {
        # A real console host answering its own prompt from standard input.
        $path = Join-Path $root c.txt
        $out = $Answer | & (Join-Path $PSHOME ($IsWindows ? 'pwsh.exe' : 'pwsh')) -NoProfile -Command "
            Import-Module '$env:MXC_TEST_MODULE'
            `$d = [Microsoft.PowerShell.Mxc.MxcDenial]::new('$path', 'file', 'read', 1, `$null)
            `$p = `$d | Update-MxcPolicy (New-MxcPolicy) -Confirm
            ""granted=`$(`$p.ReadOnlyPaths.Count)""" | Out-String
        # Without -Confirm the rule is always added, so the answer decided it. (Windows writes the prompt itself
        # straight to the console, so it is not in the captured output.)
        $out | Should -Match "granted=$Granted"
    }
    It 'refuses an invalid policy' {
        $p = New-MxcPolicy; $p.Version = '2'
        Assert-Refused { New-Denial "$root/x" | Update-MxcPolicy $p } MxcUnsupportedVersion 'version'
    }
}
