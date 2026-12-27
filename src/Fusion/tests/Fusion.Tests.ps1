BeforeAll {
    . $PSScriptRoot/Common.ps1
    $PSMxcFusionPreference = 'Proxies'
    $s = [TestSession]::new('BuildTools', $WidgetsPath); $s.Options.EndpointLanguageMode = 'ConstrainedLanguage'
    $null = Import-TestProxy $s -NoFusion Invoke-WidgetCallback
    $other = [TestSession]::new('Other', $WidgetsPath)
    $null = Import-TestProxy $other -Module OtherWidgets -Prefix Other
    $closed = [TestSession]::new('Closed', $WidgetsPath)
    $null = Import-TestProxy $closed -Module ClosedWidgets -Prefix Closed
}
AfterAll { Remove-Module Widgets, OtherWidgets, ClosedWidgets -Force -ErrorAction Ignore; $s, $other, $closed | ForEach-Object Dispose }

Describe 'Fused runs' {
    BeforeEach { $s.Reset(); $other.Reset(); $closed.Reset(); $Error.Clear() }

    It 'sends consecutive proxies as one pipeline, and only the last output crosses' {
        $r = Get-Widget -Count 7 | Update-Widget -Size 5 | Export-Widget
        $s.Sent | Should -Be 'Get-Widget|Update-Widget|Export-Widget'
        $s.Crossings | Should -Be 7
        $r.Count | Should -Be 7
        $r[0].Log | Should -Be 'updateTrue;export:;'    # Update-Widget received the live object
    }
    It 'gives 5N crossings without fusion and N with it' {
        & { $PSMxcFusionPreference = 'None'; $null = Get-Widget -Count 9 | Update-Widget | Export-Widget }
        $s.Crossings | Should -Be 45; $s.Reset()
        $null = Get-Widget -Count 9 | Update-Widget | Export-Widget
        $s.Crossings | Should -Be 9
    }
    It 'fuses a pipeline written over several lines' {
        $null = Get-Widget |
            Update-Widget |
            Export-Widget
        $s.Sent | Should -Be 'Get-Widget|Update-Widget|Export-Widget'
    }
    It 'feeds upstream input to the first stage' {
        $r = 'a', 'bb' | Get-Widget | Set-Widget
        $s.Sent | Should -Be 'Get-Widget|Set-Widget'
        $s.Crossings | Should -Be 4
        $r.Name | Should -Be a, bb
    }
    It 'makes two runs of four proxies around a host command' {
        $r = Get-Widget | Update-Widget | Sort-Object Size -Descending | Set-Widget | Export-Widget
        $s.Sent | Should -Be 'Get-Widget|Update-Widget', 'Set-Widget|Export-Widget'
        $r.Size | Should -Be 13, 12, 11
    }
    It 'fuses in an assignment, a condition, a subexpression and a function' {
        if ((Get-Widget | Set-Widget).Count -eq 3) { $null = "$(Get-Widget | Set-Widget)" }
        function f { Get-Widget | Set-Widget }; $null = f
        $s.Sent | Should -Be (@('Get-Widget|Set-Widget') * 3)
    }
    It 'streams results while input is still arriving' {
        $seen = [Collections.Generic.List[string]]::new()
        1..40 | ForEach-Object { $seen.Add("in$_"); Start-Sleep -Milliseconds 10; $_ } | Get-Widget | Set-Widget | ForEach-Object { $seen.Add("out$($_.Name)") }
        $s.Sent | Should -Be 'Get-Widget|Set-Widget'
        $seen.IndexOf('out1') | Should -BeLessThan $seen.IndexOf('in40')
    }
    It 'stops the fused pipeline when Select-Object has enough' {
        (Get-Widget -Endless | Set-Widget | Select-Object -First 2).Name | Should -Be w1, w2
        @($s.Invocations)[0].Stopped | Should -BeTrue
    }
    It 'runs with empty input' { @() | Get-Widget | Set-Widget | Should -BeNullOrEmpty; $s.Sent | Should -Be 'Get-Widget|Set-Widget' }
}

Describe 'Fusion rules' {
    BeforeEach { $s.Reset(); $other.Reset(); $closed.Reset(); $Error.Clear() }

    It 'evaluates constants, variables and expressions once, in the host' {
        $script:calls = 0; function Get-Size { $script:calls++; 40 + 2 }
        $c = 'Blue'
        $r = Get-Widget | Update-Widget -Size (Get-Size) | Set-Widget -Color "$c!"
        $s.Sent | Should -Be 'Get-Widget|Update-Widget|Set-Widget'
        $r[0].Size, $r[0].Color, $calls | Should -Be 42, 'Blue!', 1
    }
    It 'sends a script-block argument with its variables when the endpoint allows script' {
        $min = 1
        (Get-Widget | Find-Widget -Filter { param($w) $w.Size -gt $min } | Set-Widget).Name | Should -Be w2, w3
        $s.Sent | Should -Be 'Get-Widget|Find-Widget|Set-Widget'
        $s.Stages[0][1].Parameters[0].Value.Variables['min'] | Should -Be 1
    }
    It 'breaks at a script-block argument when the endpoint is NoLanguage' {
        $t = Trace-MxcFusion { Get-ClosedWidget | Set-ClosedWidget | Find-ClosedWidget -Filter { $true } | Export-ClosedWidget }
        $t[0, 1].Decision | Should -Be 'Fused (run 1)', 'Fused (run 1)'
        $t[2].Decision | Should -Be 'Not fused: a script-block argument needs an EndpointLanguageMode above NoLanguage'
        $t[3].Decision | Should -Be 'Not fused: run of 1'
    }
    It 'breaks after <Name> on a stage that is not last' -ForEach @(
        @{ Name = '-OutVariable'; Pipe = { Get-Widget | Update-Widget -Size 10 -OutVariable v | Export-Widget } }
        @{ Name = '-ErrorVariable'; Pipe = { Get-Widget | Update-Widget -Size 10 -ErrorVariable v | Export-Widget } }
        @{ Name = '-PipelineVariable'; Pipe = { Get-Widget | Update-Widget -Size 10 -PipelineVariable v | Export-Widget } }
        @{ Name = 'an abbreviated -OutVar'; Pipe = { Get-Widget | Update-Widget -Size 10 -OutVar v | Export-Widget } }
        @{ Name = 'the alias -ov'; Pipe = { Get-Widget | Update-Widget -Size 10 -ov v | Export-Widget } }
        # A redirected stream must not carry what an earlier stage writes either, so the run also ends before it (D25).
        @{ Name = 'the redirection 2>&1'; Pipe = { Get-Widget | Update-Widget -Size 10 2>&1 | Export-Widget }; Split = 'Get-Widget', 'Update-Widget', 'Export-Widget' }
        @{ Name = 'the redirection 3>'; Pipe = { Get-Widget | Update-Widget -Size 10 3>$null | Export-Widget }; Split = 'Get-Widget', 'Update-Widget', 'Export-Widget' }
    ) {
        $r = . $Pipe
        $r.Count | Should -Be 3
        $s.Sent | Should -Be ($Split ?? @('Get-Widget|Update-Widget', 'Export-Widget'))
    }
    It 'lets the host see the objects named by -OutVariable, and none of ours' {
        $null = Get-Widget | Update-Widget -Size 10 -OutVariable changed | Export-Widget
        $changed.Count | Should -Be 3; $changed.Size | Should -Be 10, 10, 10
    }
    It 'fuses when the last stage has -OutVariable or -PipelineVariable' {
        $seen = Get-Widget | Set-Widget -OutVariable all -PipelineVariable w | ForEach-Object { $w.Name }
        $s.Sent | Should -Be 'Get-Widget|Set-Widget'
        $all.Count | Should -Be 3; $seen | Should -Be w1, w2, w3
    }
    It 'breaks when $PSDefaultParameterValues adds -OutVariable' {
        $PSDefaultParameterValues = @{ 'Get-Widget:OutVariable' = 'dv' }
        (Get-Widget | Set-Widget).Count | Should -Be 3
        $dv.Count | Should -Be 3
        $s.Sent | Should -Be 'Get-Widget', 'Set-Widget'
    }
    It 'never fuses different sessions, a NoFusion command, or anything when the preference is None' {
        (Get-Widget | Set-Widget | Set-OtherWidget | Export-OtherWidget).Count | Should -Be 3
        $s.Sent | Should -Be 'Get-Widget|Set-Widget'; $other.Sent | Should -Be 'Set-Widget|Export-Widget'; $s.Reset()
        (Get-Widget | Invoke-WidgetCallback | Set-Widget | Export-Widget).Count | Should -Be 3
        $s.Sent | Should -Be 'Get-Widget', 'Invoke-WidgetCallback', 'Set-Widget|Export-Widget'; $s.Reset()
        $PSMxcFusionPreference = 'None'; (Get-Widget | Set-Widget).Count | Should -Be 3
        $s.Sent | Should -Be 'Get-Widget', 'Set-Widget'
    }
    It 'takes the preference from the policy when the variable is not set' {
        $PSMxcFusionPreference = $null; $s.Policy.Sidecar.FusionPreference = 'None'
        try { $null = Get-Widget | Set-Widget } finally { $s.Policy.Sidecar.FusionPreference = $null }
        $s.Sent.Count | Should -Be 2
    }
    It 'rejects an unknown preference' {
        $PSMxcFusionPreference = 'Sometimes'
        { Get-Widget | Set-Widget } | Should -Throw -ErrorId 'MxcInvalidFusionPreference,*'
    }
}

Describe 'Fused errors and streams' {
    BeforeEach { $s.Reset(); $Error.Clear() }

    It 'reports an earlier stage''s error as that stage''s, and goes on' {
        $r = & { Get-Widget -FailAt 2 | Set-Widget -ErrorVariable own } 2>&1
        $s.Sent[-1] | Should -Be 'Get-Widget|Set-Widget'
        $e = @($r | Where-Object { $_ -is [Management.Automation.ErrorRecord] })
        $e.Count | Should -Be 1
        $e[0].FullyQualifiedErrorId | Should -Be 'WidgetBroken,Get-Widget'
        "$($e[0].InvocationInfo.MyCommand)" | Should -Be Get-Widget
        $own.Count | Should -Be 0
        @($r | Where-Object { $_ -isnot [Management.Automation.ErrorRecord] }).Count | Should -Be 3
    }
    It 'applies -ErrorAction per stage' {
        # The first stage's error is not stopped by the second stage's Stop.
        $r = & { Get-Widget -FailAt 1 | Set-Widget -ErrorAction Stop } 2>&1
        $s.Sent | Should -Be 'Get-Widget|Set-Widget'
        $r.Count | Should -Be 4
        { Get-Widget | Update-Widget -FailSize 2 -ErrorAction Stop } | Should -Throw -ErrorId 'UpdateFailed,Update-Widget'
        { Get-Widget -FailAt 1 -ErrorAction Stop | Set-Widget } | Should -Throw -ErrorId 'WidgetBroken,Get-Widget'
        $Error.Clear(); $null = Get-Widget -FailAt 1 -ErrorAction Ignore | Set-Widget; $Error.Count | Should -Be 0
    }
    It 'rethrows an earlier stage''s terminating error after its output' {
        $got = @()
        try { 5 | Find-Widget | Stop-Widget -How Terminate | Set-Widget -OutVariable got; $id = 'none' } catch { $id = $_.FullyQualifiedErrorId; $from = "$($_.InvocationInfo.MyCommand)" }
        $id | Should -Be 'Terminated,Stop-Widget'; $from | Should -Be Stop-Widget
        $got.Count | Should -Be 1
        $s.Sent[-1] | Should -Be 'Find-Widget|Stop-Widget|Set-Widget'
    }
    It 'keeps an earlier stage''s other streams out of the last stage''s variables' {
        $r = & { Write-WidgetStreams -Verbose -ErrorAction Ignore | Find-Widget -WarningVariable own -InformationVariable info } 3>&1 4>&1 6>&1
        $s.Sent[-1] | Should -Be 'Write-WidgetStreams|Find-Widget'
        ($r | ForEach-Object { $_.GetType().Name } | Sort-Object -Unique) | Should -Be InformationRecord, String, VerboseRecord, WarningRecord
        $own.Count, $info.Count | Should -Be 0, 0
    }
}

Describe 'Fusion through pure filters' {
    BeforeEach { $s.Reset(); $closed.Reset(); $PSMxcFusionPreference = 'ProxiesAndPureFilters' }

    It 'moves <Name>' -ForEach @(
        @{ Name = 'the simple Where-Object form'; Pipe = { Get-Widget -Count 6 | Where-Object Size -gt 4 | Set-Widget }; Expect = 'w5', 'w6' }
        @{ Name = 'a Where-Object block with a captured variable'; Pipe = { Get-Widget -Count 6 | Where-Object { $_.Size -gt $min } | Set-Widget }; Expect = 'w6' }
        @{ Name = 'ForEach-Object'; Pipe = { Get-Widget | ForEach-Object { if ($_.Size -ne 2) { $_ } } | Set-Widget }; Expect = 'w1', 'w3' }
        @{ Name = 'a nested contained command'; Pipe = { Get-Widget | ForEach-Object { Update-Widget -InputObject $_ } | Set-Widget }; Expect = 'w1', 'w2', 'w3' }
        @{ Name = 'Select-Object'; Pipe = { Get-Widget -Count 6 | Select-Object -Skip 1 -First 2 | Set-Widget }; Expect = 'w2', 'w3' }
        @{ Name = 'Sort-Object'; Pipe = { Get-Widget | Sort-Object Size -Descending | Set-Widget }; Expect = 'w3', 'w2', 'w1' }
        @{ Name = 'Sort-Object by a calculated property'; Pipe = { Get-Widget | Sort-Object @{ Expression = { -$_.Size } } | Set-Widget }; Expect = 'w3', 'w2', 'w1' }
        @{ Name = 'Get-Unique'; Pipe = { Get-Widget | Get-Unique -AsString | Set-Widget }; Expect = 'w1', 'w2', 'w3' }
        @{ Name = 'two filters'; Pipe = { Get-Widget -Count 9 | Where-Object Size -gt 3 | Sort-Object Size -Top 1 | Set-Widget }; Expect = 'w4' }
    ) {
        $min = 5
        (. $Pipe).Name | Should -Be $Expect
        $s.Sent.Count | Should -Be 1
        $s.Crossings | Should -Be @($Expect).Count
    }
    It 'ignores what Measure-Object says about its empty input in the host' {
        (Get-Widget | Measure-Object | Find-Widget).Count | Should -Be 3
        $s.Sent | Should -Be 'Get-Widget|Measure-Object|Find-Widget'
    }
    It 'keeps Measure-Object in the host when the next command could not ignore it' {
        (Get-WidgetNumber | Measure-Object | ForEach-Object Count | Measure-Widget) | Should -Be 3
        (Get-WidgetNumber | Measure-Object -Sum | Measure-Widget -ErrorAction SilentlyContinue); $s.Sent[-1] | Should -Be 'Measure-Widget'
    }
    It 'needs a session on both sides, and leaves filters alone by default' {
        $null = Get-Widget | Where-Object Size -gt 1; $s.Sent | Should -Be 'Get-Widget'; $s.Reset()
        $PSMxcFusionPreference = 'Proxies'; $null = Get-Widget | Where-Object Size -gt 1 | Set-Widget; $s.Sent.Count | Should -Be 2
    }
    It 'sends the simple form, but no script block, to a NoLanguage endpoint' {
        $null = Get-ClosedWidget | Where-Object Size -gt 1 | Set-ClosedWidget
        $null = Get-ClosedWidget | Where-Object { $_.Size -gt 1 } | Set-ClosedWidget
        $closed.Sent | Should -Be 'Get-Widget|Where-Object|Set-Widget', 'Get-Widget', 'Set-Widget'
    }
    It 'keeps a filter in the host while input is still arriving' {
        ('a', 'bb' | Get-Widget | Where-Object Size -gt 1 | Set-Widget).Name | Should -Be bb
        $s.Sent.Count | Should -Be 2
    }
}
