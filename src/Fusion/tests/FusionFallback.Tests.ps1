BeforeAll {
    . $PSScriptRoot/Common.ps1
    $PSMxcFusionPreference = 'ProxiesAndPureFilters'
    $s = [TestSession]::new('BuildTools', $WidgetsPath); $s.Options.EndpointLanguageMode = 'ConstrainedLanguage'
    $proxy = Import-TestProxy $s
    Set-Alias gw Get-Widget
    function Test-Clean($objects) { foreach ($o in $objects) { $o.PSObject.TypeNames | Should -Not -BeLike '*FusionSignal*' } }
    # Pending is where one proxy's arguments wait for the next proxy. Nothing may stay there.
    $pending = [Microsoft.PowerShell.Mxc.MxcProxyInvoker].Assembly.GetType('Microsoft.PowerShell.Mxc.LiveRun').GetField('t_waiting', 'NonPublic,Static')
}
AfterAll { Remove-Module Widgets -Force -ErrorAction Ignore; $s.Dispose() }

Describe 'Uncertain neighbours' {
    BeforeEach { $s.Reset() }

    It 'runs unfused, with the right output, for <Name>' -ForEach @(
        @{ Name = 'splatting'; Pipe = { $a = @{ Color = 'Red' }; Get-Widget | Set-Widget @a } }
        @{ Name = 'the call operator'; Pipe = { Get-Widget | & Set-Widget } }
        @{ Name = 'the call operator with a variable'; Pipe = { $n = 'Set-Widget'; Get-Widget | & $n } }
        @{ Name = 'the dot operator'; Pipe = { Get-Widget | . Set-Widget } }
        @{ Name = 'an alias upstream'; Pipe = { gw | Set-Widget } }
        @{ Name = 'a module-qualified name'; Pipe = { Get-Widget | Widgets\Set-Widget } }
        @{ Name = 'a script block between'; Pipe = { Get-Widget | & { process { $_ } } | Set-Widget } }
        @{ Name = 'a user function between'; Pipe = { function Pass { process { $_ } }; Get-Widget | Pass | Set-Widget } }
        @{ Name = 'a function that hides the filter'; Pipe = { function Where-Object { process { $_ } }; Get-Widget | Where-Object Size -gt 0 | Set-Widget } }
        @{ Name = 'a function that hides the next proxy'; Pipe = { function Set-Widget { process { $_ } }; Get-Widget | Set-Widget }; Sent = 1 }
        @{ Name = 'a filter alias'; Pipe = { Get-Widget | ? Size -gt 0 | Set-Widget } }
        @{ Name = 'a filter with an expression argument'; Pipe = { Get-Widget | Where-Object Size -gt (1 - 1) | Set-Widget } }
        @{ Name = '$PSDefaultParameterValues on the filter'; Pipe = { $PSDefaultParameterValues = @{ 'Sort-*:Descending' = $false }; Get-Widget | Sort-Object Size | Set-Widget } }
        @{ Name = 'the PowerShell API'; Pipe = { [powershell]::Create('CurrentRunspace').AddCommand('Get-Widget').AddCommand('Set-Widget').Invoke() } }
        @{ Name = 'a proxy called for each object'; Pipe = { Get-Widget | ForEach-Object { $_ | Set-Widget; $x = 1 } }; Sent = 4 }
    ) {
        $r = & $Pipe
        $r.Name | Should -Be w1, w2, w3
        $s.Sent.Count | Should -Be ($Sent ?? 2)
        $s.Sent | Should -Not -BeLike '*|*'
        Test-Clean $r
        $pending.GetValue($null) | Should -BeNullOrEmpty
    }
    It 'fuses in Invoke-Expression and a steppable pipeline, whose text is known, or gives the same output' {
        (Invoke-Expression 'Get-Widget | Set-Widget').Name | Should -Be w1, w2, w3
        $p = { Get-Widget | Set-Widget }.GetSteppablePipeline(); $p.Begin($false); $r = @($p.Process()) + @($p.End()); $p.Dispose()
        $r.Name | Should -Be w1, w2, w3; Test-Clean $r
    }
    It 'keeps typed pipeline parameters free of the signal' {
        $e = $null
        1..3 | Get-WidgetNumber -ErrorAction Ignore | Measure-Widget -ErrorVariable e -ErrorAction SilentlyContinue | Out-Null
        $e.Count | Should -Be 0
        $s.Sent.Count | Should -Be 2
        Get-WidgetNumber | Measure-Widget | Should -Be 6    # without input from the host no signal is needed
        $s.Sent[-1] | Should -Be 'Get-WidgetNumber|Measure-Widget'
    }
}

Describe 'The signal never reaches user code' {
    BeforeEach { $s.Reset() }

    It 'with -OutVariable and -PipelineVariable on the last stage, and input still arriving' {
        $r = 1..5 | Get-Widget | Set-Widget | Export-Widget -OutVariable o -PipelineVariable p | ForEach-Object { $p; $_ }
        $s.Sent | Should -Be 'Get-Widget|Set-Widget|Export-Widget'
        $r.Count, $o.Count | Should -Be 10, 5; Test-Clean $r; Test-Clean $o
    }
    It 'with -OutVariable on the first stage' {
        $r = 1..5 | Get-Widget -OutVariable o | Set-Widget; Test-Clean $r; Test-Clean $o; $o.Count | Should -Be 5
    }
    It 'when a stage fails or is stopped' {
        $seen = [Collections.Generic.List[object]]::new()
        try { 1..5 | Get-Widget | Stop-Widget | ForEach-Object { $seen.Add($_) } } catch { $_.Exception.Message | Should -Be thrown }
        1..500 | Get-Widget | Set-Widget | Select-Object -First 1 | ForEach-Object { $seen.Add($_) }
        $seen.Count | Should -Be 2; Test-Clean $seen
    }
    It 'in $Error, $input or a downstream script block' {
        $Error.Clear(); $r = 1..3 | Get-Widget | Set-Widget | & { $input }; Test-Clean $r; $r.Count | Should -Be 3; $Error.Count | Should -Be 0
    }
}

Describe 'Abandoned, nested and concurrent pipelines' {
    BeforeEach { $s.Reset() }

    It 'lets go of the arguments when a later command fails to begin' {
        function Fail { [CmdletBinding()] param([Parameter(ValueFromPipeline)] $x) begin { throw 'no begin' } process { } }
        try { Get-WidgetParameter -Any 1 | Get-WidgetParameter | Fail } catch { "$_" | Should -Be 'no begin' }
        $pending.GetValue($null) | Should -BeNullOrEmpty
        $s.Sent.Count | Should -Be 0
        (Get-Widget | Set-Widget).Count | Should -Be 3
    }
    It 'starts afresh when the same statement runs again after a failure' {
        foreach ($bad in $true, $false, $true, $false) {
            $color = $bad ? 'Bad' : 'Good'
            try { $r = Get-Widget -Count 2 | Set-Widget -Color $color | ForEach-Object -Begin { if ($bad) { throw 'x' } } -Process { $_ }; $r.Color | Should -Be Good, Good } catch { $bad | Should -BeTrue }
        }
    }
    It 'keeps a nested fused pipeline apart from the one around it' {
        $r = 1..3 | Get-Widget | Set-Widget -Color Outer | ForEach-Object { $_.Color; (Get-Widget -Count 1 | Set-Widget -Color Inner).Color }
        $r | Should -Be Outer, Inner, Outer, Inner, Outer, Inner
    }
    It 'recurses through the same statement' {
        function Walk($n) { Get-Widget -Count 1 | Set-Widget -Color "c$n" | ForEach-Object { $_.Color; if ($n) { Walk ($n - 1) } } }
        Walk 3 | Should -Be c3, c2, c1, c0
        $s.Sent | Should -Be (@('Get-Widget|Set-Widget') * 4)
    }
    It 'keeps concurrent pipelines in different runspaces apart' {
        $path = $proxy.Path; $mxc = $env:MXC_TEST_MODULE; $bind = [Microsoft.PowerShell.Mxc.MxcProxyBinding]::new($s, 'Widgets', $WidgetsPath)
        $r = 1..4 | ForEach-Object -ThrottleLimit 4 -Parallel {
            Import-Module $using:mxc; $m = Import-Module $using:path -PassThru; [Microsoft.PowerShell.Mxc.MxcProxyModules]::Bind($m, $using:bind)
            $me = $_; foreach ($i in 1..15) { $c = (Get-Widget -Count 2 | Set-Widget -Color "t$me.$i").Color; if ("$c" -ne "t$me.$i t$me.$i") { "mixed: $c" } }
            'done'
        }
        $r | Should -Be done, done, done, done
    }
}
