# Variables that script blocks before and after contained commands share, with the real module in process as the reference.
BeforeAll {
    . $PSScriptRoot/Common.ps1
    $s = [TestSession]::new('BuildTools', $WidgetsPath); $s.Options.EndpointLanguageMode = 'FullLanguage'
    $null = Import-TestProxy $s
    . $PSScriptRoot/Status.ps1
    function Wait-Host { }    # the decision to wait is checked itself, so nothing has to be slow
}
AfterAll { Remove-Item env:MXC_TEST_SHARED -ErrorAction Ignore; Remove-Module Widgets -Force -ErrorAction Ignore; $s.Dispose() }

Describe 'A variable shared across a contained command' {
    It 'matches the module in process, unfused and fused, for <_>' -ForEach (& $PSScriptRoot/SharedVariableCases.ps1) {
        $expected = Get-Reference $_
        foreach ($p in 'None', 'Proxies') {
            Get-Status $_ $p | Should -Be $expected -Because $p
            $s.Marked[0] | Should -BeTrue -Because "$p must wait"    # the double can be fast enough to be right without it
        }
    }
    It 'works for Invoke-MxcPipeline' {
        $r = 1..60 | ForEach-Object { Wait-Host; $x = $_; $_ } | Invoke-MxcPipeline { Get-Widget | Set-Widget } | ForEach-Object { "$x>$($_.Name)" }
        $r | Should -Be (1..60 | ForEach-Object { "$_>$_" })
    }
    It 'is read by a pure filter only in the host when <_>' -ForEach @(
        '$seen = [Collections.ArrayList]@(0); Get-Widget -Count 5 | Where-Object { $_.Size -notin $seen } | Set-Widget | ForEach-Object { [void] $seen.Add($_.Size + 1); $_.Name }'
        '$limit = 1; Get-Widget -Count 5 | Where-Object { $_.Size -le $limit } | Set-Widget | ForEach-Object { Set-Variable limit 9; $_.Name }'
    ) {
        $s.Reset(); $null = Get-Status $_ ProxiesAndPureFilters
        $s.Sent | Should -Be 'Get-Widget', 'Set-Widget'
    }
}

Describe 'Waiting for a shared variable' {
    BeforeAll {
        $list = [Collections.ArrayList]@(1, 2); $h = @{ a = 1 }; $text = 'abc'; $a = 1
        $null = New-PSDrive vars Variable '' -Scope Global
        $block = { $_ }; $PSDefaultParameterValues = @{ 'Out-Default:OutVariable' = '__' }
    }
    AfterAll { Remove-PSDrive vars }
    BeforeEach { $s.Reset() }
    # Each of these would lose streaming for nothing.
    It 'is not done for <_>' -ForEach @(
        { 1..2 | ForEach-Object { $_ } | Get-Widget | ForEach-Object { $_.Name } }
        { 1..2 | ForEach-Object { $x = $_; $x } | Get-Widget | ForEach-Object { $_.Name } }
        { 1..2 | ForEach-Object { $x = $_; $x } | Get-Widget | ForEach-Object { $a } }
        { 1..2 | ForEach-Object { $a + $_ } | Get-Widget | ForEach-Object { "$a $($_.Name)" } }
        { 1..2 | ForEach-Object { $_.ToString().Trim(); $list.Contains($_) } | Get-Widget | ForEach-Object { $_.Name.Trim(); $list } }
        { 1..2 | ForEach-Object { [Math]::Max($_, $a); $text.Trim() } | Get-Widget | ForEach-Object { "$a $text" } }
        { 1..2 | ForEach-Object { $env:PATH.Trim() } | Get-Widget | ForEach-Object { $env:PATH } }
        { 1..2 | ForEach-Object { $h.a } | Get-Widget | ForEach-Object { $h.a; $list } }
        { 1..2 | ForEach-Object { Set-Variable x $_; $_ } | Get-Widget | ForEach-Object { $a } }
        { 1..2 | ForEach-Object { Get-Variable a -ValueOnly } | Get-Widget | ForEach-Object { $a } }
        { 1..2 | ForEach-Object { $a = $_; $a } | Get-Widget }
        { 1..2 | ForEach-Object $block | Get-Widget | ForEach-Object $block }
        { 1..2 | ForEach-Object { $_ } -OutVariable o | Get-Widget | ForEach-Object { $_.Name } }
        { 1..2 | Where-Object { if ($PSCmdlet) { $PSCmdlet.WriteVerbose('') }; $true } | Get-Widget | ForEach-Object { if ($PSCmdlet) { $PSCmdlet.WriteVerbose('') }; $_ } }
        { $a = 5; 1..2 | Get-Widget | ForEach-Object { $a++; $a } }
        { Get-Widget | Set-Widget | ForEach-Object { $x = $_; $x } | ForEach-Object { $x } }
    ) {
        foreach ($PSMxcFusionPreference in 'None', 'Proxies') { $null = & $_ }
        $s.Marked | Should -Not -Contain $true
        $s.Marked.Count | Should -BeGreaterThan 0
    }
    # The results are compared above. These need no slow objects to show the decision.
    It 'is done for <_>' -ForEach @(
        { 1..2 | ForEach-Object { $a--; $_ } | Get-Widget | ForEach-Object { $a } }
        { 1..2 | ForEach-Object { sv -Name:x, y $_; $_ } | Get-Widget | ForEach-Object { $y } }
        { 1..2 | ForEach-Object { Clear-Variable x*; $_ } | Get-Widget | ForEach-Object { $a } }
        { 1..2 | ForEach-Object { 'a' | Set-Variable -Value 3; $_ } | Get-Widget | ForEach-Object { $a } }
        { 1..2 | ForEach-Object { $x = $_; $_ } | Get-Widget | ForEach-Object { gv } }
        { 1..2 | ForEach-Object { $x = $_; $_ } | Get-Widget | ForEach-Object { $ExecutionContext.InvokeCommand.ExpandString('$x') } }
        { 1..2 | ForEach-Object { switch -Regex ("$_") { '\d' { } }; $_ } | Get-Widget | ForEach-Object { $Matches } }
        { 1..2 | ForEach-Object { $null = $_ | Tee-Object -Variable x; $_ } | Get-Widget | ForEach-Object { $x } }
        { 1..2 | ForEach-Object { $null = Write-Output 1 -ov +x; $_ } | Get-Widget | ForEach-Object { $x } }
        { 1..2 | ForEach-Object { Write-Output $_ } | Get-Widget | ForEach-Object { $LASTEXITCODE } }
        { 1..2 | ForEach-Object { [void] $vars:list.Add($_); $_ } | Get-Widget | ForEach-Object { $list } }
        { 1..2 | ForEach-Object { $_ } | Get-Widget | ForEach-Object { $__ } }    # $PSDefaultParameterValues names it
    ) {
        foreach ($PSMxcFusionPreference in 'None', 'Proxies') { $null = & $_ 2>$null }
        $s.Marked | Should -Contain $true
    }
}
