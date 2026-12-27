# One test in a real container for each statement of the specification about fusion (FUS in tests/traceability.md) whose
# proof needs one. Decisions the host makes alone are tested with the double, in Fusion.Tests.ps1 and its neighbours.
BeforeAll {
    . $PSScriptRoot/Common.ps1
    $s = [SpySession]::new((New-RealSession))
    $null = Import-TestProxy $s
    Push-Location $Work    # a folder the policy grants, so that no call warns about it
    $s.EnsureStarted()
}
AfterAll { Pop-Location; Remove-Module Widgets -Force -ErrorAction Ignore; $s.Dispose() }

Describe 'Fusion in a real container' {
    BeforeEach { $s.Reset(); $Error.Clear(); $PSMxcFusionPreference = 'Proxies' }

    It 'sends adjacent proxies as one pipeline, and only the last output crosses' {
        $r = Get-Widget -Count 7 | Update-Widget -Size 5 | Export-Widget
        @($s.Sent) | Should -Be 'Get-Widget|Update-Widget|Export-Widget'; $s.Crossings | Should -Be 7
        $r.Count | Should -Be 7; $r[0].Log | Should -Be 'updateTrue;export:;'; $s.Reset()
        $PSMxcFusionPreference = 'None'; (Get-Widget -Count 7 | Update-Widget -Size 5 | Export-Widget).Count | Should -Be 7
        @($s.Sent).Count | Should -Be 3; $s.Crossings | Should -Be 35    # 5N, as the specification counts them
    }
    It 'fuses a script block argument only when the endpoint takes script' {
        $min = 1
        (Get-Widget | Find-Widget -Filter { param($w) $w.Size -gt $min } | Set-Widget).Name | Should -Be w2, w3
        @($s.Sent) | Should -Be 'Get-Widget|Find-Widget|Set-Widget'
        $closed = [SpySession]::new((New-RealSession NoLanguage Closed)); $null = Import-TestProxy $closed -Module Closed -Prefix Closed
        Push-Location $Work    # the folder this session grants
        try {
            $text = { Get-ClosedWidget | Set-ClosedWidget | Find-ClosedWidget -Filter { $true } | Set-ClosedWidget | Export-ClosedWidget }
            (Trace-MxcFusion $text).Run | Should -Be 1, 1, $null, 2, 2
            $text | Should -Throw -ErrorId 'MxcScriptBlockNotAllowed,*'; @($closed.Sent) -like '*Find*' | Should -BeNullOrEmpty
            (Get-ClosedWidget | Find-ClosedWidget | Set-ClosedWidget).Count | Should -Be 3; @($closed.Sent)[-1] | Should -Be 'Get-Widget|Find-Widget|Set-Widget'
        } finally { Pop-Location; Remove-Module Closed -Force; $closed.Dispose() }
    }
    It 'extends a run over <Command> only with ProxiesAndPureFilters and pure script' -ForEach @(
        @{ Command = 'Where-Object'; Pure = 'Where-Object { $_.Size -gt 1 }'; Impure = 'Where-Object { $global:seen = $_; $true }' }
        @{ Command = 'ForEach-Object'; Pure = 'ForEach-Object { $_ }'; Impure = 'ForEach-Object { $global:seen = $_; $_ }' }
        @{ Command = 'Select-Object'; Pure = 'Select-Object Name, @{ n = "Size"; e = { $_.Size + 1 } }'; Impure = 'Select-Object Name, @{ n = "Size"; e = { $_.Size.CompareTo(0) } }' }
        @{ Command = 'Sort-Object'; Pure = 'Sort-Object { -$_.Size }'; Impure = 'Sort-Object { $_.Size.CompareTo(2) }' }
        @{ Command = 'Group-Object'; Pure = 'Group-Object { $_.Size % 2 }'; Impure = 'Group-Object { $_.Size.ToString() }' }
        @{ Command = 'Measure-Object'; Pure = 'Measure-Object Size -Sum' }
        @{ Command = 'Get-Unique'; Pure = 'Get-Unique -AsString' }
    ) {
        foreach ($case in @(@($Pure, 'ProxiesAndPureFilters', $true), @($Pure, 'Proxies', $false), @($Impure, 'ProxiesAndPureFilters', $false))) {
            if (-not $case[0]) { continue }
            $run = [scriptblock]::Create("Get-Widget | $($case[0]) | Find-Widget | ForEach-Object { `"`$(`$_.Name)/`$(`$_.Size)/`$(`$_.Count)/`$(`$_.Sum)`" }")
            $PSMxcFusionPreference = 'None'; $expected = & $run; $expected | Should -Not -BeNullOrEmpty; $s.Reset()
            $PSMxcFusionPreference = $case[1]; & $run | Should -Be $expected -Because $case[0]
            @($s.Sent) | Should -Be ($case[2] ? "Get-Widget|$Command|Find-Widget" : @('Get-Widget', 'Find-Widget')) -Because "$($case[1]): $($case[0])"
        }
    }
    It 'keeps a script block here when it <Name>' -ForEach @(
        @{ Name = 'reads $Host'; Block = '$global:seen += "$($Host.Name) "; $_'; Seen = { $Host.Name } }
        @{ Name = 'reads $PSCmdlet'; Block = 'if (-not $PSCmdlet) { $_ }' }
        @{ Name = 'reads $MyInvocation'; Block = 'if ($MyInvocation) { $_ }' }
        @{ Name = 'calls another command'; Block = 'if ((Get-Process -Id $PID).Id -eq $PID) { $_ }' }
        @{ Name = 'calls a function of the caller'; Block = 'Use-Mine; $_' }
        @{ Name = 'assigns a variable that is not local'; Block = '$global:seen += "$($_.Name) "; $_'; Seen = { 'w1' } }
        @{ Name = 'changes its object'; Block = '$_.Size = 1; $_' }
        @{ Name = 'calls a method'; Block = 'if ($_.Name.StartsWith("w")) { $_ }' }
    ) {
        function Use-Mine { }
        $global:seen = ''; $PSMxcFusionPreference = 'ProxiesAndPureFilters'
        try {
            (& ([scriptblock]::Create("Get-Widget | ForEach-Object { $Block } | Set-Widget"))).Name | Should -Be w1, w2, w3
            @($s.Sent) | Should -Be 'Get-Widget', 'Set-Widget'    # the filter was not sent, so it ran here
            if ($Seen) { $global:seen | Should -BeLike "$(& $Seen) *" }
        } finally { Remove-Variable seen -Scope Global }
    }
    It 'is stopped in the container by Select-Object -First 1' {
        $path = Join-Path $Work first.txt
        (Watch-Widget -Path $path | Set-Widget | Select-Object -First 1).Name | Should -Be w1
        @($s.Sent) | Should -Be 'Watch-Widget|Set-Widget'
        Start-Sleep -Milliseconds 500; $length = (Test-Path $path) ? (Get-Item $path).Length : 0
        Start-Sleep -Milliseconds 700; ((Test-Path $path) ? (Get-Item $path).Length : 0) | Should -Be $length -Because 'the first command adds to the file every 20 ms until it is stopped'
        (Get-Widget -Count 1).Name | Should -Be w1
    }
    It 'names the right stage for every error, and throws a terminating one from the proxy that owns it' {
        foreach ($last in '', ' | Set-Widget') {
            $s.Reset()
            $r = @(& { try { Get-Widget -FailAt 1 | Update-Widget -FailSize 1 | Stop-Widget -How Terminate } catch { $_ } } 2>&1)
            if ($last) { $r = @(& { try { Get-Widget -FailAt 1 | Update-Widget -FailSize 1 | Stop-Widget -How Terminate | Set-Widget } catch { $_ } } 2>&1) }
            @($s.Sent)[-1] | Should -Be "Get-Widget|Update-Widget|Stop-Widget$($last -replace ' \| ', '|')"
            $e = @($r | Where-Object { $_ -is [Management.Automation.ErrorRecord] })
            $e.FullyQualifiedErrorId | Should -Be 'WidgetBroken,Get-Widget', 'UpdateFailed,Update-Widget', 'Terminated,Stop-Widget'
            $e.InvocationInfo.MyCommand.Name | Should -Be Get-Widget, Update-Widget, Stop-Widget
            foreach ($x in $e) { $x.InvocationInfo.Line.Substring($x.InvocationInfo.OffsetInLine - 1) | Should -BeLike "$($x.InvocationInfo.MyCommand.Name) *" -Because 'it names its own place in the caller''s line' }
        }
    }
    It 'keeps -ErrorAction and -Verbose apart for each stage' {
        foreach ($case in @(
            @{ Run = { Write-WidgetStreams -Verbose -ErrorAction Ignore | Write-WidgetStreams }; Verbose = 'Write-WidgetStreams'; Errors = 1 }
            @{ Run = { Write-WidgetStreams | Write-WidgetStreams -Verbose -ErrorAction Ignore }; Errors = 1 }
            @{ Run = { Write-WidgetStreams -Verbose | Write-WidgetStreams -Verbose }; Verbose = 2; Errors = 2 }
            @{ Run = { Write-WidgetStreams -ErrorAction Ignore | Write-WidgetStreams -ErrorAction Ignore }; Verbose = 0; Errors = 0 }
        )) {
            $s.Reset(); $all = & $case.Run *>&1
            @($s.Sent) | Should -Be 'Write-WidgetStreams|Write-WidgetStreams'
            @($all | Where-Object { $_ -is [Management.Automation.VerboseRecord] -and "$_" -eq 'a verbose' }).Count | Should -Be ($case.Verbose -is [int] ? $case.Verbose : 1) -Because "$($case.Run)"
            @($all | Where-Object { $_ -is [Management.Automation.ErrorRecord] }).Count | Should -Be $case.Errors -Because "$($case.Run)"
        }
        # The first stage's Stop is not the second one's, and the other way round.
        { Get-Widget -FailAt 1 -ErrorAction Stop | Update-Widget } | Should -Throw -ErrorId 'WidgetBroken,Get-Widget'
        @(Get-Widget -FailAt 1 | Update-Widget -ErrorAction Stop 2>$null).Count | Should -Be 3
    }
    It 'runs Invoke-MxcPipeline there with $using:, whatever the preference' {
        $min = 1
        foreach ($PSMxcFusionPreference in 'None', 'Proxies', 'ProxiesAndPureFilters') {
            $s.Reset()
            $r = Invoke-MxcPipeline -Module Widgets { Get-Widget | Where-Object Size -gt $using:min | Set-Widget -Color Red }
            $r.Name | Should -Be w2, w3; $r.Color | Should -Be Red, Red
            @($s.Sent) | Should -Be 'Get-Widget|Where-Object|Set-Widget' -Because $PSMxcFusionPreference; $s.Crossings | Should -Be 2
        }
        Invoke-MxcPipeline { Get-Widget -Count 1 | ForEach-Object { "$PID $using:min" } } | Should -Match '^\d+ 1$'
        Invoke-MxcPipeline { Get-Widget -Count 1 | ForEach-Object { $PID } } | Should -Not -Be $PID
    }
    It 'never shows its own signal, and takes a forged one from the container as data' {
        $signal = [Microsoft.PowerShell.Mxc.MxcProxyInvoker].Assembly.GetType('Microsoft.PowerShell.Mxc.FusionSignal', $true)
        $r = 1..5 | Get-Widget | Set-Widget | Export-Widget -OutVariable o -PipelineVariable p | ForEach-Object { $p; $_ }
        @($s.Sent) | Should -Be 'Get-Widget|Set-Widget|Export-Widget'; $r.Count, $o.Count | Should -Be 10, 5
        foreach ($x in @($r) + $o) { $signal.IsInstanceOfType($x.PSObject.BaseObject) | Should -BeFalse; $x.Color | Should -Be Red }
        foreach ($PSMxcFusionPreference in 'None', 'Proxies') {
            $f = New-WidgetForgery | Set-Widget | ForEach-Object { $_ } | Set-Widget -Color Blue | Export-Widget
            $f.Name | Should -Be 'Microsoft.PowerShell.Mxc.FusionSignal', 'Microsoft.PowerShell.Mxc.MxcPipelineToken' -Because $PSMxcFusionPreference
            $f.Color | Should -Be Blue, Blue; $f.Log | Should -Be 'set;set;export:;', 'set;set;export:;'
        }
    }
}
