# The host's share of a contained call. The session answers at once, so what is left is this component.
BeforeAll {
    . $PSScriptRoot/Common.ps1
    $s = [TestSession]::new('Instant', $WidgetsPath); $s.Instant = $true; $s.EnsureStarted()
    $null = Import-TestProxy $s
    function Measure-Median([scriptblock] $Block) {
        foreach ($i in 1..60) { & $Block }    # warm up
        $t = foreach ($i in 1..200) { $w = [Diagnostics.Stopwatch]::StartNew(); $null = & $Block; $w.Elapsed.TotalMilliseconds }
        ($t | Sort-Object)[100]
    }
}
AfterAll { Remove-Module Widgets -Force; $s.Dispose() }

Describe 'Host overhead, within the spec''s 5 ms a call' {
    It 'is small for <Name>' -ForEach @(
        @{ Name = 'one call'; Block = { Get-Widget -Count 1 } }
        @{ Name = 'a call with a path'; Block = { Export-Widget -Path ./x } }
        @{ Name = 'a fused run of three'; Block = { Get-Widget | Update-Widget -Size 1 | Set-Widget } }
        @{ Name = 'a run through a pure filter'; Block = { $m1 = 1; Get-Widget | Where-Object { $_.Size -gt $m1 } | Set-Widget }; Preference = 'ProxiesAndPureFilters' }
    ) {
        $PSMxcFusionPreference = $Preference ?? 'Proxies'
        $ms = Measure-Median $Block
        Write-Host ('PERF {0}: median {1:n2} ms' -f $Name, $ms)
        $ms | Should -BeLessThan 5
    }
}

Describe 'Errors' {
    It 'are written fast enough: 1000 of <Name>' -ForEach @(
        @{ Name = 'one call'; Block = { Get-Widget } }
        @{ Name = 'an earlier stage of a fused run'; Block = { Get-Widget | Set-Widget } }
    ) {
        $PSMxcFusionPreference = 'Proxies'
        $s.InstantErrors = 0; $null = & $Block
        $s.InstantErrors = 1000; $w = [Diagnostics.Stopwatch]::StartNew(); $r = & $Block 2>&1; $ms = $w.Elapsed.TotalMilliseconds; $s.InstantErrors = 0
        Write-Host ('PERF 1000 errors of {0}: {1:n0} ms' -f $Name, $ms)
        @($r).Count | Should -Be 1000
        $ms | Should -BeLessThan 750    # compiling script for every error took 840 on Linux and 2,500 on Windows
    }
}

Describe 'Looking for shared variables, which every call with pipeline input pays for' {
    It 'is fast: <Name>' -ForEach @(
        @{ Name = 'two short blocks'; Text = '1..2 | ForEach-Object { $a = $_; $a } | Get-Widget | ForEach-Object { "$b $($_.Name)" }' }
        @{ Name = 'two blocks of 100 lines'; Text = '1..2 | ForEach-Object { ' + ('$a = $_.Size; if ($a -gt 1) { $list.Contains($a) };' * 100) + ' } | Get-Widget | ForEach-Object { ' + ('"$b $($_.Name)";' * 100) + ' }' }
    ) {
        $assembly = [Microsoft.PowerShell.Mxc.MxcProxyInvoker].Assembly
        $find = $assembly.GetType('Microsoft.PowerShell.Mxc.SharedVariables').GetMethod('Connect', [Reflection.BindingFlags]'Static, NonPublic')
        $variables = $ExecutionContext.SessionState.PSVariable
        function Get-Time([switch] $Again) {
            $t = foreach ($i in 1..120) {
                if ($i -eq 1 -or -not $Again) { $line = [Management.Automation.Language.Parser]::ParseInput($Text, [ref] $null, [ref] $null).EndBlock.Statements[0] }
                $w = [Diagnostics.Stopwatch]::StartNew()
                $found = $find.Invoke($null, @($line.PipelineElements[2], $line, $variables, $null))
                $w.Elapsed.TotalMilliseconds
                if ($found) { throw 'nothing is shared here' }
            }
            ($t[20..119] | Sort-Object)[50]
        }
        $first = Get-Time; $again = Get-Time -Again
        Write-Host ('PERF shared variables in {0}: {1:n3} ms the first time, {2:n3} ms again' -f $Name, $first, $again)
        $first | Should -BeLessThan 5
        $again | Should -BeLessThan 0.5
    }
}
