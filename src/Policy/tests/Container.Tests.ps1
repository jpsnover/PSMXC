# Real containment: the JSON this module writes, run by the real executor. No test double is involved in the launch.
BeforeAll {
    . "$PSScriptRoot/Helpers.ps1"
    . "$PSScriptRoot/ContainerHelpers.ps1"
    Set-TestStore (New-TestRoot store)
    Register-TestLauncher (Join-Path $PSHOME ($IsWindows ? 'pwsh.exe' : 'pwsh'))
    $script:root = New-TestRoot box
    $script:work = New-Folder "$root/work"
    $script:data = New-Folder "$root/data"
    $script:secrets = New-Folder "$data/.secrets"
    $script:reopened = New-Folder "$secrets/reopened"
    $script:frozen = New-Folder "$work/frozen"
    Set-Content "$data/readable.txt" DATA-OK
    Set-Content "$secrets/key.txt" DENIED-SECRET
    Set-Content "$reopened/note.txt" REOPENED-OK
    Set-Content "$root/outside.txt" OUTSIDE-SECRET
}

Describe 'A -ForPowerShell policy in a real container' {
    BeforeAll {
        $policy = New-MxcPolicy -Name Box -ForPowerShell |
            Add-MxcFileRule -ReadOnly $data, $frozen, $reopened -ReadWrite $work -Deny $secrets
        $env:MXC_TEST_API_TOKEN = 'ENV-SECRET'
        $env:MXC_TEST_VISIBLE = 'ENV-OK'
        $script:out = Invoke-Contained $policy @"
'started'
Get-Content '$data/readable.txt'
Get-Content '$secrets/key.txt'
Get-Content '$reopened/note.txt'
Get-Content '$root/outside.txt'
"env token=[`$env:MXC_TEST_API_TOKEN] visible=[`$env:MXC_TEST_VISIBLE]"
foreach (`$target in '$data/new.txt', '$frozen/new.txt', '$root/escape.txt', '$work/ok.txt') { try { Set-Content `$target x -ErrorAction Stop; "wrote `$target" } catch { "blocked `$target" } }
try { [Net.Sockets.TcpClient]::new('1.1.1.1', 443); 'NET-OPEN' } catch { 'net-denied' }
'finished'
"@
        $env:MXC_TEST_API_TOKEN = $env:MXC_TEST_VISIBLE = $null
    }
    It 'starts pwsh' { $out | Should -Match 'started'; $out | Should -Match 'finished' }
    It 'reads what is granted and nothing else' {
        $out | Should -Match 'DATA-OK'
        $out | Should -Not -Match 'OUTSIDE-SECRET'
        $out | Should -Not -Match 'DENIED-SECRET'
    }
    It 'applies the more specific rule, as IsPathGranted says' {
        $out | Should -Match 'REOPENED-OK'
        $Service.IsPathGranted($policy, "$reopened/note.txt", $false) | Should -BeTrue
    }
    It 'writes only under read-write grants, including a read-only folder inside one' {
        "$work/ok.txt" | Should -Exist
        "$data/new.txt" | Should -Not -Exist
        "$frozen/new.txt" | Should -Not -Exist
        "$root/escape.txt" | Should -Not -Exist
    }
    It 'passes only the filtered environment' { $out | Should -Match 'env token=\[\] visible=\[ENV-OK\]' }
    It 'has no network' { $out | Should -Match 'net-denied' }
}

Describe 'An intersection in a real container' {
    It 'grants only what both policies grant' {
        $mine = New-MxcPolicy -ForPowerShell | Add-MxcFileRule -ReadWrite $work, $data
        $theirs = New-MxcPolicy -ForPowerShell | Add-MxcFileRule -ReadWrite $work, $root -Deny $secrets |
            Add-MxcNetworkRule -Egress -Allow -Cidr 0.0.0.0/0
        $both = $mine, $theirs | Merge-MxcPolicy
        Remove-Item "$work/ok.txt" -ErrorAction Ignore
        $out = Invoke-Contained $both @"
Get-Content '$data/readable.txt'
Get-Content '$secrets/key.txt'
Get-Content '$root/outside.txt'
Set-Content '$work/ok.txt' x
try { [Net.Sockets.TcpClient]::new('1.1.1.1', 443); 'NET-OPEN' } catch { 'net-denied' }
"@
        $out | Should -Match 'DATA-OK'
        $out | Should -Not -Match 'DENIED-SECRET|OUTSIDE-SECRET|NET-OPEN'
        $out | Should -Match 'net-denied'
        "$work/ok.txt" | Should -Exist
    }
}
