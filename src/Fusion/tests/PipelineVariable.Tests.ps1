# -PipelineVariable behind contained commands, with the real module in process as the reference.
BeforeAll {
    . $PSScriptRoot/Common.ps1
    $s = [TestSession]::new('BuildTools', $WidgetsPath); $s.Options.EndpointLanguageMode = 'FullLanguage'
    $null = Import-TestProxy $s
    . $PSScriptRoot/Status.ps1
}
AfterAll { Remove-Module Widgets -Force -ErrorAction Ignore; $s.Dispose() }

Describe '-PipelineVariable' {
    It 'matches the module in process, unfused and fused, for <_>' -ForEach (& $PSScriptRoot/PipelineVariableCases.ps1) {
        $expected = Get-Reference $_
        foreach ($p in 'None', 'Proxies', 'ProxiesAndPureFilters') { Get-Status $_ $p | Should -Be $expected -Because $p }
    }
    It 'works for Invoke-MxcPipeline, also when a contained command wants no more' {
        Get-Status 'Get-Widget -PipelineVariable n | Invoke-MxcPipeline { Set-Widget | Export-Widget } | ForEach-Object { "$($n.Name)>$($_.Name)" }' | Should -Be 'w1>w1 w2>w2 w3>w3 / '
        Get-Status 'Get-Widget -PipelineVariable n | Invoke-MxcPipeline { Set-Widget | Select-Object -First 1 } | ForEach-Object { "$($n.Name)>$($_.Name)" }' | Should -Be 'w1>w1 / '
    }
    It 'is still followed by a fused run' {
        $s.Reset(); $PSMxcFusionPreference = 'Proxies'
        Get-Widget -PipelineVariable n | Set-Widget | Export-Widget | ForEach-Object { $n.Name } | Should -Be w1, w2, w3
        $s.Sent | Should -Be 'Get-Widget', 'Set-Widget|Export-Widget'
        $s.Marked | Should -Be $false, $true
    }
    It 'runs a host call that arrives while it waits' {
        $s.Reset(); $script:called = 0
        $s.Inject = [Microsoft.PowerShell.Mxc.MxcRecord]::new('HostCall', [Action] { $script:called++ })
        1..2 | ForEach-Object { $_ } -PipelineVariable n | Get-Widget | ForEach-Object { "$n>$($_.Name)" } | Should -Be '1>1', '2>2'
        $script:called | Should -Be 1
    }
}

Describe 'Waiting for each input' {
    BeforeAll { Set-Alias uw Update-Widget; $two = @{ Count = 2 }; function Use-Args { Get-Widget @args | Set-Widget } }
    BeforeEach { $s.Reset() }
    # Waiting costs a round trip for each object, so that only a pipeline that needs it may do it.
    It 'is not done for <_>' -ForEach @(
        { Get-Widget | Set-Widget }
        { Get-Widget | uw }
        { Get-Widget @two | Set-Widget }
        { Use-Args -Count 2 }
        { 1..2 | Get-Widget | Set-Widget -PipelineVariable n | ForEach-Object { $n } }
        { Get-Widget | Invoke-MxcPipeline { Set-Widget } }
        { 1..2 | Get-Widget }
    ) {
        foreach ($PSMxcFusionPreference in 'None', 'Proxies') { $null = & $_ }
        $s.Marked | Should -Not -Contain $true
        $s.Marked.Count | Should -BeGreaterThan 0
    }
    It 'is done for <_>' -ForEach @(
        { Get-Widget -PipelineVariable n | Set-Widget }
        { Get-Widget -pv n | uw }
        { Use-Args -PipelineVariable n }
        { 1..2 | Where-Object { $_ } -PipelineV n | Get-Widget }
        { 1..2 | ForEach-Object { $_ } -PipelineVariable n | Invoke-MxcPipeline { Get-Widget } }
    ) {
        foreach ($PSMxcFusionPreference in 'None', 'Proxies') { $null = & $_ }
        $s.Marked | Should -Contain $true
    }
}
