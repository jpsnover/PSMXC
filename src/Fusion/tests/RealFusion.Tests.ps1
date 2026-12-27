# Fused runs against a real container. Trace-MxcFusion says whether a pipeline is fused; the results must not depend on it.
BeforeAll {
    . $PSScriptRoot/Common.ps1
    $s = [SpySession]::new((New-RealSession))
    $null = Import-TestProxy $s
    function Get-Result([string] $Text, [string] $PSMxcFusionPreference) {
        $Error.Clear(); $own = $null; $limit = 1
        $r = . { try { . ([scriptblock]::Create($Text)) } catch { "caught $_" } } 2>&1 | ForEach-Object { if ($_ -is [string] -or $_ -is [ValueType]) { "$_" } elseif ($_ -is [Management.Automation.ErrorRecord]) { "error $_" } else { "$($_.Name)/$($_.Size)/$($_.Color)/$($_.Log)" } }
        ($r -join ' ') + ' | ' + (($Error | ForEach-Object { "$_" } | Sort-Object) -join ',')
    }
}
AfterAll { Remove-Module Widgets -Force -ErrorAction Ignore; $s.Dispose() }

Describe 'Fused runs in a real container' {
    It 'sends one invocation for a run, and one for each command when unfused' {
        $s.Sent.Clear(); (Get-Result '(Get-Widget -Count 1 | Update-Widget | Set-Widget).Size' None) | Should -Be '11 | '
        @($s.Sent) | Should -Be 'Get-Widget', 'Update-Widget', 'Set-Widget'
        $s.Sent.Clear(); (Get-Result '(Get-Widget -Count 1 | Update-Widget | Set-Widget).Size' Proxies) | Should -Be '11 | '
        @($s.Sent) | Should -Be 'Get-Widget|Update-Widget|Set-Widget'
        $s.Sent.Clear(); (Get-Result '(Get-Widget -Count 1 | Where-Object { $_.Size -lt 5 } | Set-Widget).Size' ProxiesAndPureFilters) | Should -Be '1 | '
        @($s.Sent) | Should -Be 'Get-Widget|Where-Object|Set-Widget'
    }
    It 'gives the results of the unfused run for <_>' -ForEach @(
        '(Get-Widget | Set-Widget -Color Blue | Export-Widget -Path x).Name'
        '(Get-Widget | Where-Object Size -GT 1 | Set-Widget).Name'
        '(Get-Widget | Where-Object { $_.Size -gt $limit } | Set-Widget).Name'
        '(Get-Widget | Set-Widget | Sort-Object Size -Descending | Set-Widget | Export-Widget).Name'
        '(Get-Widget | Select-Object -First 2 | Set-Widget).Name'
        '(Get-Widget -Endless | Select-Object -First 2 | Set-Widget).Name'
        '(Get-Widget -Endless | Set-Widget | Select-Object -First 2).Name'
        '("a", "bb" | Get-Widget | Set-Widget).Name'
        '(@() | Get-Widget | Set-Widget).Name'
        '(Get-Widget | Find-Widget -Filter { param($w) $w.Size -gt $limit } | Set-Widget).Name'
        '(Get-Widget -FailAt 2 | Set-Widget).Name'
        '(Get-Widget -FailAt 2 -ErrorAction SilentlyContinue | Set-Widget -ErrorVariable own).Name; "own=$own"'
        '(Get-Widget | Update-Widget -FailSize 1, 3 -ErrorAction SilentlyContinue -ErrorVariable own).Name; "own=$own"'
        '(Get-Widget -Count 1500 | Set-Widget | Get-WidgetNumber | Measure-Object -Sum).Sum'
    ) {
        $expected = Get-Result $_ None
        foreach ($p in 'Proxies', 'ProxiesAndPureFilters') { Get-Result $_ $p | Should -Be $expected }
        $expected | Should -Not -Match '^ \| $|CommandNotFound|not recognized|MXC'    # two equal failures prove nothing
    }
    It 'ends the statement when an earlier stage terminates' {
        # Unfused, w1 may still be on its way through Set-Widget when Stop-Widget fails, and is then lost.
        foreach ($p in 'None', 'Proxies') { Get-Result 'Get-Widget -Count 1 | Stop-Widget -How Terminate | Set-Widget | ForEach-Object Name; "after"' $p | Should -Match '^(w1 )?caught terminated \| terminated$' }
    }
    It 'is planned as a fused run by Trace-MxcFusion' {
        $PSMxcFusionPreference = 'ProxiesAndPureFilters'
        "$(Trace-MxcFusion { Get-Widget | Where-Object Size -GT 1 | Set-Widget } | Out-String)" | Should -Match 'run of 3|Fused'
    }
    It 'lets a call run while another pipeline of the session is open' {
        $PSMxcFusionPreference = 'Proxies'
        $r = Get-Widget -Count 1200 | Get-WidgetNumber | ForEach-Object { if ($_ % 200 -eq 0) { (Get-Widget -Count 1 | Set-Widget).Name } }
        $r | Should -Be w1, w1, w1, w1, w1, w1
    }
}

Describe 'Invoke-MxcPipeline in a real container' {
    It 'runs every stage there' {
        $r = Invoke-MxcPipeline { Get-Widget | Where-Object { $_.Size -gt 1 } | Sort-Object Size -Descending | Update-Widget }
        $r.Name | Should -Be w3, w2; $r[0].Log | Should -Be 'updateTrue;'
    }
    It 'takes input, stops early, and stays usable' {
        ('a', 'bb' | Invoke-MxcPipeline { Get-Widget | Set-Widget }).Name | Should -Be a, bb
        (Invoke-MxcPipeline { Get-Widget -Endless | Set-Widget } | Select-Object -First 2).Count | Should -Be 2
        (Invoke-MxcPipeline { Get-Widget -Count 1 }).Name | Should -Be w1
    }
    It 'records silent errors' {
        $r = Invoke-MxcPipeline { Get-Widget -FailAt 1, 2 } -ErrorAction SilentlyContinue -ErrorVariable e
        $r.Count | Should -Be 3; "$e" | Should -Be 'widget 1 is broken widget 2 is broken'
    }
}
