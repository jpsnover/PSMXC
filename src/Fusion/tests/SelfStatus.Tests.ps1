# $? when the container reports its own. The real module, run in process, is the reference.
BeforeAll {
    . $PSScriptRoot/Common.ps1
    $s = [TestSession]::new('BuildTools', $WidgetsPath); $s.Options.EndpointLanguageMode = 'FullLanguage'
    $null = Import-TestProxy $s
    . $PSScriptRoot/Status.ps1
}
AfterAll { Remove-Module Widgets -Force -ErrorAction Ignore; $s.Dispose() }

Describe 'Status reported by the container' {
    It 'matches the module in process, unfused and fused, for <_>' -ForEach (& $PSScriptRoot/StatusCases.ps1) {
        $expected = Get-Reference $_
        Get-Status $_ | Should -Be $expected
        Get-Status $_ Proxies | Should -Be $expected
    }
    It 'is false without any error record' {
        foreach ($p in 'None', 'Proxies') { Get-Status '$null = Get-Widget; $?; $null = Get-Widget | Set-Widget; $?' $p False | Should -Be 'False False / ' }
        Get-Status '$null = Invoke-MxcPipeline { Get-Widget }; $?' None False | Should -Be 'False / '
    }
    It 'counts any error when the container cannot tell' {
        Get-Status '$null = Get-Widget -FailAt 1; $?' None Unknown | Should -Be 'widget 1 is broken False / widget 1 is broken'
        Get-Status '$null = Invoke-MxcPipeline { Get-Widget -FailAt 1 }; $?' None Unknown | Should -Be 'widget 1 is broken False / widget 1 is broken'
        Get-Status '$null = Get-Widget; $?' None Unknown | Should -Be 'True / '
    }
    # Known differences from in process: these stay false.
    It 'stays false when a later command stops the pipeline before the container has reported' {
        Get-Status '$null = Get-Widget -FailAt 1 | Select-Object -First 1; $?' None | Should -Be 'widget 1 is broken False / widget 1 is broken'
        Get-Status '$null = Get-Widget -FailAt 1 | Set-Widget | Select-Object -First 1; $?' Proxies | Should -Be 'widget 1 is broken False / widget 1 is broken'
    }
    It 'stays false with a bound -ErrorAction Continue, fused or not' {
        foreach ($p in 'None', 'Proxies') { Get-Status '$null = Get-Widget -FailAt 1 -ErrorAction Continue; $?' $p | Should -Match 'False / widget 1 is broken$' }
    }
    It 'records every silent error, and is false, after an early stop of <_>' -ForEach @(
        '$null = Get-Widget -FailAt 1 -ErrorAction SilentlyContinue -ErrorVariable own | Select-Object -First 1; $?; "own=$own"'
        '$null = Get-Widget -FailAt 1, 2 -ErrorAction SilentlyContinue -ErrorVariable own | Select-Object -First 1; $?; "own=$own"'
        '$null = Get-Widget -FailAt 1, 2 -ErrorAction SilentlyContinue -ErrorVariable own | Select-Object -First 2; $?; "own=$own"'
        '$null = Get-Widget -Count 1 | Update-Widget -FailSize 1 -ErrorAction SilentlyContinue -ErrorVariable own | Select-Object -First 1; $?; "own=$own"'
    ) {
        $expected = Get-Reference $_
        foreach ($p in 'None', 'Proxies') { Get-Status $_ $p | Should -Be ($expected -replace '^True', 'False') }
    }
    It 'records a silent error of an earlier command after an early stop' {
        $text = '$null = Get-Widget -FailAt 1 -ErrorAction SilentlyContinue | Set-Widget | Select-Object -First 1; $?'
        Get-Status $text Proxies | Should -Be 'False / widget 1 is broken'
        Get-Status $text None | Should -Match '^(True|False) / widget 1 is broken$'    # by then the first call may have completed
    }
    It 'keeps the order of errors from two stages of a fused run' {
        $text = '$null = Get-Widget -FailAt 2 | Update-Widget -FailSize 1, 3 -ErrorAction SilentlyContinue -ErrorVariable own; $?; "own=$own"'
        $expected = Get-Reference $text
        Get-Status $text Proxies | Should -Be $expected
        # Two separate calls: only the order within each is fixed.
        ((Get-Status $text None) -split '[/,] ?' | Sort-Object) | Should -Be ($expected -split '[/,] ?' | Sort-Object)
    }
    It 'may record a silent error after one of a later command, unfused' {
        # The first call keeps its latest error until it completes, and the slow filter makes that late.
        $text = '$null = Get-Widget -FailAt 1 -ErrorAction SilentlyContinue | ForEach-Object { Start-Sleep -Milliseconds 100; $_ } | Update-Widget -FailSize 1; $?'
        Get-Reference $text | Should -Be 'cannot update w1 True / cannot update w1,widget 1 is broken'
        Get-Status $text None | Should -Be 'cannot update w1 True / widget 1 is broken,cannot update w1'
        $text = $text -replace 'ForEach-Object .*? \| '
        Get-Status $text Proxies | Should -Be (Get-Reference $text)    # a fused run has one stream of records
    }
    It 'counts a silent error when the container cannot tell' {
        foreach ($p in 'None', 'Proxies') {
            Get-Status '$null = Get-Widget -FailAt 1 -ErrorAction SilentlyContinue; $?' $p Unknown | Should -Be 'False / widget 1 is broken'
            Get-Status '$null = Get-Widget | Update-Widget -FailSize 1, 2 -ErrorAction SilentlyContinue; $?' $p Unknown | Should -Be 'False / cannot update w2,cannot update w1'
        }
    }
}

Describe 'Status of Invoke-MxcPipeline' {
    It 'is <Is> for <Text>' -ForEach @(
        @{ Text = '$null = Invoke-MxcPipeline { Get-Widget -FailAt 1 | Set-Widget }; $?'; Is = 'widget 1 is broken True / widget 1 is broken' }
        @{ Text = '$null = Invoke-MxcPipeline { Get-Widget | Update-Widget -HardFailSize 2 }; $?'; Is = 'hard w2 False / hard w2' }
        @{ Text = '$null = Invoke-MxcPipeline { Get-Widget -FailAt 1 } -ErrorVariable own; $?; "own=$own"'; Is = 'widget 1 is broken True own=widget 1 is broken / widget 1 is broken' }
        @{ Text = '$null = Outer { Invoke-MxcPipeline { Get-Widget -FailAt 1 } } -ErrorVariable own; "own=$own"'; Is = 'widget 1 is broken own=widget 1 is broken / widget 1 is broken' }
        @{ Text = '$null = Invoke-MxcPipeline { Get-Widget -FailAt 1 } | Select-Object -First 1; $?'; Is = 'widget 1 is broken False / widget 1 is broken' }
        @{ Text = '$null = Invoke-MxcPipeline { Get-Widget -FailAt 1 } -ErrorAction SilentlyContinue; $?'; Is = 'True / widget 1 is broken' }
        @{ Text = '$null = Invoke-MxcPipeline { Get-Widget | Update-Widget -FailSize 1, 2 } -ErrorAction SilentlyContinue -ErrorVariable own; $?; "own=$own"'; Is = 'True own=cannot update w1 cannot update w2 / cannot update w2,cannot update w1' }
        @{ Text = '$null = Invoke-MxcPipeline { Get-Widget | Update-Widget -HardFailSize 2 } -ErrorAction SilentlyContinue -ErrorVariable own; $?; "own=$own"'; Is = 'False own=hard w2 / hard w2' }
        @{ Text = '$null = Invoke-MxcPipeline { Get-Widget -FailAt 1 } -ErrorAction SilentlyContinue -ErrorVariable own | Select-Object -First 1; $?; "own=$own"'; Is = 'False own=widget 1 is broken / widget 1 is broken' }
    ) { Get-Status $Text | Should -Be $Is }
    It 'leaves the caller''s $ErrorActionPreference as it was' {
        $s.Status = 'False'
        & { $null = Invoke-MxcPipeline { Get-Widget }; Get-Variable ErrorActionPreference -Scope Local -ErrorAction Ignore } | Should -BeNullOrEmpty
        & { $ErrorActionPreference = 'SilentlyContinue'; $null = Invoke-MxcPipeline { Get-Widget }; $ErrorActionPreference } | Should -Be SilentlyContinue
    }
}
