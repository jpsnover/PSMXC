# -PipelineVariable behind commands in a real container, with the real module in process as the reference.
BeforeAll {
    . $PSScriptRoot/Common.ps1
    . $PSScriptRoot/AnsweringHost.ps1
    $s = New-RealSession
    $proxy = Import-TestProxy $s
    . $PSScriptRoot/Status.ps1
    Push-Location $Work    # a folder the policy grants, so that no call warns about it
}
AfterAll { Pop-Location; Remove-Module Widgets -Force -ErrorAction Ignore; $s.Dispose() }

Describe '-PipelineVariable in a real container' {
    It 'matches the module in process, unfused and fused, for <_>' -ForEach (& $PSScriptRoot/PipelineVariableCases.ps1) {
        $expected = Get-Reference $_
        foreach ($p in 'None', 'Proxies') { Get-Status $_ $p | Should -Be $expected -Because $p }
    }
    It 'works for Invoke-MxcPipeline, also when a contained command wants no more' {
        Get-Status 'Get-Widget -PipelineVariable n | Invoke-MxcPipeline { Set-Widget | Export-Widget } | ForEach-Object { "$($n.Name)>$($_.Name)" }' | Should -Be 'w1>w1 w2>w2 w3>w3 / '
        Get-Status 'Get-Widget -PipelineVariable n | Invoke-MxcPipeline { Set-Widget | Select-Object -First 1 } | ForEach-Object { "$($n.Name)>$($_.Name)" }' | Should -Be 'w1>w1 / '
    }
    It 'passes on more results for one input than the container may send unread' {
        $r = , @(1..2500) | ForEach-Object { , $_ } -PipelineVariable n | Get-Widget | ForEach-Object { $n.Count }
        $r.Count | Should -Be 2500; $r | Select-Object -Unique | Should -Be 2500
    }
    It 'answers <Name> while a later one waits for its input' -ForEach @(
        # The later command is busy when the first one asks, and only its own caller is there to answer.
        @{ Name = 'the first command'; Text = 'Get-Widget -AskAt 2 -PipelineVariable n | Update-Widget -SlowSize 1'; Asked = 'widget 2'; Count = 3 }
        # The first command has filled its output limit before it asks again.
        @{ Name = 'a command that has reached its output limit'; Text = 'Get-Widget -Count 1500 -AskAt 2, 1200 -PipelineVariable n | Update-Widget -SlowSize 1'; Asked = 'widget 2', 'widget 1200'; Count = 1500 }
    ) {
        $r = Invoke-Answering $s $proxy.Path "$Text | ForEach-Object { `"`$(`$n.Name)>`$(`$_.Name)`" }" 30
        $r.Out | Should -Be (1..$Count | ForEach-Object { "w$_>w$_" })
        $r.Asked.Count | Should -Be @($Asked).Count
        foreach ($i in 0..(@($Asked).Count - 1)) { $r.Asked[$i] | Should -BeLike "*$(@($Asked)[$i])*" }
    }
    It 'gives results while a slow command is still running when the two have separate containers' {
        # In one container the later command waits until the slow one ends or has filled its output limit (design.md, D45).
        $s2 = New-RealSession -Name Second
        try {
            $second = Import-TestProxy $s2 -Module Second -Prefix Second
            $null = Get-Widget -Count 1 | Set-SecondWidget 3>$null    # both containers are running
            $seen = [Collections.Generic.List[string]]::new()
            $r = Get-Widget -Count 5 -Delay 300 -PipelineVariable n |
                ForEach-Object { $seen.Add("in $($_.Name)"); $_ } | Set-SecondWidget 3>$null |
                ForEach-Object { $seen.Add("out $($_.Name)"); "$($n.Name)>$($_.Name)" }
            $r | Should -Be (1..5 | ForEach-Object { "w$_>w$_" })
            $seen | Should -Be (1..5 | ForEach-Object { "in w$_"; "out w$_" })
            # The order above holds in one container too. Only the time tells: the first result comes long before the last input.
            $t = [Diagnostics.Stopwatch]::StartNew()
            $at = @(Get-Widget -Count 5 -Delay 300 -PipelineVariable n | Set-SecondWidget 3>$null | ForEach-Object { $t.ElapsedMilliseconds })
            $at[-1] - $at[0] | Should -BeGreaterThan 600
        } finally { if ($second) { Remove-Module $second -Force }; $s2.Dispose() }
    }
}
