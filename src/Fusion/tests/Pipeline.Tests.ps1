BeforeAll {
    . $PSScriptRoot/Common.ps1
    $PSMxcFusionPreference = 'None'
    $s = [TestSession]::new('BuildTools', $WidgetsPath); $s.Options.EndpointLanguageMode = 'FullLanguage'
    $null = Import-TestProxy $s
    $other = [TestSession]::new('Other', $WidgetsPath); $null = Import-TestProxy $other -Module OtherWidgets -Prefix Other
}
AfterAll { Remove-Module Widgets, OtherWidgets -Force -ErrorAction Ignore; $s, $other | ForEach-Object Dispose }

Describe 'Invoke-MxcPipeline' {
    BeforeEach { $s.Reset(); $other.Reset(); $Error.Clear() }

    It 'runs the spec''s example as one pipeline, whatever the preference' {
        $min = 1
        $r = Invoke-MxcPipeline -Module Widgets { Get-Widget | Where-Object Size -gt $using:min | Set-Widget -Color Red }
        $s.Sent | Should -Be 'Get-Widget|Where-Object|Set-Widget'
        $r.Name | Should -Be w2, w3; $r.Color | Should -Be Red, Red
        $s.Crossings | Should -Be 2
    }
    It 'finds the session from the block when -Module is left out' { (Invoke-MxcPipeline { Get-Widget -Count 1 }).Name | Should -Be w1 }
    It 'evaluates arguments once, in the caller''s scope' {
        $script:calls = 0; function Next { $script:calls++; 7 }; $word = 'Blue'
        $r = Invoke-MxcPipeline { Get-Widget -Count 1 | Update-Widget -Size (Next) | Set-Widget -Color $word-ish }
        $r.Size, $r.Color, $calls | Should -Be 7, 'Blue-ish', 1
    }
    It 'sends a script block with the variables it reads' {
        $min = 2; $secret = 'hunter2'
        (Invoke-MxcPipeline { Get-Widget | Where-Object { $_.Size -ge $min -and $_.Size -ge $using:min } }).Count | Should -Be 2
        $v = $s.Stages[0][1].Parameters[0].Value; $v.Variables.Keys | Should -Be min; $v.Text | Should -Not -BeLike '*using*'
    }
    It 'takes pipeline input, or an expression that starts the block' {
        ('a', 'bb' | Invoke-MxcPipeline { Get-Widget | Set-Widget }).Name | Should -Be a, bb
        (Invoke-MxcPipeline { 'c', 'dd' | Get-Widget }).Name | Should -Be c, dd
    }
    It 'resolves aliases and runs built-in commands' {
        Invoke-MxcPipeline { Get-Widget -Count 2 | % { $_.Name } | ConvertTo-Json -Compress } | Should -Be '["w1","w2"]'
    }
    It 'resolves path arguments in the host' {
        Push-Location $TestDrive
        try { Invoke-MxcPipeline { Resolve-Widget -Path ./a } | Should -Be (Join-Path (Get-Location).ProviderPath a) } finally { Pop-Location }
    }
    It 'stops early, and writes errors to its own stream' {
        (Invoke-MxcPipeline { Get-Widget -Endless } | Select-Object -First 1).Name | Should -Be w1
        $null = Invoke-MxcPipeline { Get-Widget -FailAt 1 | Set-Widget } -ErrorVariable e -ErrorAction SilentlyContinue
        $e.Count | Should -Be 1
        { Invoke-MxcPipeline { Get-Widget | Stop-Widget } } | Should -Throw thrown
    }
    It 'refuses <Name> with <Id>, and sends nothing' -ForEach @(
        @{ Name = 'two statements'; Id = 'MxcPipelineNotSupported'; Block = { Get-Widget; Get-Widget } }
        @{ Name = 'an assignment'; Id = 'MxcPipelineNotSupported'; Block = { $x = Get-Widget } }
        @{ Name = 'a redirection'; Id = 'MxcPipelineNotSupported'; Block = { Get-Widget 2>&1 } }
        @{ Name = 'splatting'; Id = 'MxcPipelineNotSupported'; Block = { Get-Widget @a } }
        @{ Name = '-OutVariable'; Id = 'MxcPipelineNotSupported'; Block = { Get-Widget -OutVariable x } }
        @{ Name = 'a host function'; Id = 'MxcCommandNotContained'; Block = { Get-Widget | HostOnly } }
        @{ Name = 'an unknown command'; Id = 'MxcCommandNotContained'; Block = { Get-Widget | No-Such } }
        @{ Name = 'two sessions'; Id = 'MxcPipelineSessions'; Block = { Get-Widget | Set-OtherWidget } }
        @{ Name = 'no contained command'; Id = 'MxcModuleNotContained'; Block = { Get-Date } }
        @{ Name = 'an unknown parameter'; Id = 'MxcPipelineBinding'; Block = { Get-Widget -Nope 1 } }
        @{ Name = 'a script block to a NoLanguage endpoint'; Id = 'MxcScriptBlockNotAllowed'; Block = { Get-OtherWidget | Where-Object { $true } } }
    ) {
        function HostOnly { process { $_ } }
        { Invoke-MxcPipeline $Block } | Should -Throw -ErrorId "$Id,*"
        $s.Sent.Count + $other.Sent.Count | Should -Be 0
    }
    It 'refuses -Module for a module that is not contained' { { Invoke-MxcPipeline -Module Pester { Get-Widget } } | Should -Throw -ErrorId 'MxcModuleNotContained,*' }
}

Describe 'Trace-MxcFusion' {
    BeforeEach { $s.Reset() }

    It 'matches the spec''s table, with a run of one reported as such' {
        $PSMxcFusionPreference = 'Proxies'
        $t = Trace-MxcFusion { Get-Widget | Where-Object Size -gt 5 | Set-Widget -Color Red }
        $t.Stage | Should -Be 1, 2, 3
        $t.Command | Should -Be Get-Widget, Where-Object, Set-Widget
        $t.Session | Should -Be BuildTools, '-', BuildTools
        $t.Decision | Should -Be 'Not fused: run of 1', 'Not fused: $PSMxcFusionPreference is ''Proxies''', 'Not fused: run of 1'
        ($t | Out-String).Trim() | Should -Match '^Stage\s+Command\s+Session\s+Decision'
        $s.Sent.Count | Should -Be 0
    }
    It 'shows the session, the decision and what would be sent, without evaluating it' {
        $PSMxcFusionPreference = 'ProxiesAndPureFilters'; $min = 5; $script:ran = $false; function Boom { $script:ran = $true }
        $t = Trace-MxcFusion { Get-Widget | Where-Object { $_.Size -gt $min } | Set-Widget -Color (Boom) }
        $t.Decision | Should -Be 'Fused (run 1)', 'Fused (run 1)', 'Fused (run 1)'
        $t.Session | Should -Be BuildTools, BuildTools, BuildTools
        (Trace-MxcFusion { Get-Widget | Set-OtherWidget }).Session | Should -Be BuildTools, Other
        $t[1].Sent.Values | Should -BeLike '*$_.Size -gt $min*'
        $t[1].Captured['min'] | Should -Be 5
        $t[2].Sent['Color'] | Should -Be '(Boom)'
        $ran | Should -BeFalse
    }
    It 'numbers the runs of several pipelines and explains the rest' {
        $PSMxcFusionPreference = 'Proxies'
        $t = Trace-MxcFusion { Get-Widget | Set-Widget | Sort-Object | Set-Widget | Export-Widget; 1 | Get-Widget }
        $t.Run | Should -Be 1, 1, $null, 2, 2, $null, $null
        $t[5].Decision | Should -Be 'Not fused: an expression runs in the host'
    }
    It 'agrees with what the proxies then do' -ForEach @(
        { Get-Widget | Set-Widget | Export-Widget }, { Get-Widget | Set-Widget -ov x1 | Export-Widget }, { 1, 2 | Get-Widget | Set-Widget }, { Get-Widget | Select-Object -First 1 | Set-Widget }
    ) {
        $PSMxcFusionPreference = 'ProxiesAndPureFilters'
        $planned = @(Trace-MxcFusion $_ | Where-Object Run | Group-Object Run | ForEach-Object { $_.Group.Command -join '|' })
        $null = & $_
        @($s.Sent -like '*|*') | Should -Be $planned
    }
}
