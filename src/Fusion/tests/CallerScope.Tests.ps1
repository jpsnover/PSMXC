# Nothing the host side does may read, change or add a variable in the caller's scope.
BeforeAll {
    . $PSScriptRoot/Common.ps1
    $s = [TestSession]::new('BuildTools', $WidgetsPath); $s.Options.EndpointLanguageMode = 'FullLanguage'
    $null = Import-TestProxy $s
    # Every variable name used by a script inside the component's sources.
    $names = 'name', 'n', 'v', 'r', 'i', 'action', 'do', 'a', 'b', 'c', 'd', 'kind', 'data', 'information', 'text', 'value', 'mxc'
    # In a function whose variables PowerShell has optimized, writing one of them from outside is an error.
    function Use-Locals([string] $Call, [string] $Preference) {
        $assign = ($names | ForEach-Object { "`$$_ = 'mine-$_'" }) -join '; '
        $read = ($names | ForEach-Object { "`"`$$_`"" }) -join ', '
        $f = [scriptblock]::Create(@"
param(`$first) $assign; `$PSMxcFusionPreference = '$Preference'; `$before = `$after = `$out = `$null
`$before = (Get-Variable -Scope Local).Name
`$out = @($Call)
`$after = (Get-Variable -Scope Local).Name
[pscustomobject]@{ Count = `$out.Count; Values = $read; Added = @(`$after | Where-Object { `$_ -notin `$before }) -join ','; Args = `"`$args`"; First = `$first }
"@)
        & $f one two three 2>$null 3>$null
    }
}
AfterAll { Remove-Module Widgets -Force -ErrorAction Ignore; $s.Dispose() }

Describe 'The caller''s variables' {
    It 'are left alone by <Call> with <Preference>' -ForEach @(
        foreach ($p in 'None', 'Proxies', 'ProxiesAndPureFilters') {
            @{ Preference = $p; Call = 'Get-Widget | Set-Widget' }
            @{ Preference = $p; Call = 'Get-Widget | Where-Object { $_.Size -gt 0 } | Set-Widget' }
            @{ Preference = $p; Call = 'Get-Widget -FailAt 1, 2 | Update-Widget -FailSize 1, 2 | Set-Widget' }
            @{ Preference = $p; Call = 'Get-Widget -FailAt 1, 2 -ErrorAction SilentlyContinue' }
            @{ Preference = $p; Call = 'Get-Widget | Write-WidgetStreams -Verbose | Set-Widget -ErrorAction Ignore' }
        }
        @{ Preference = 'None'; Call = 'Invoke-MxcPipeline { Get-Widget -FailAt 1 | Set-Widget }' }
        @{ Preference = 'None'; Call = 'Invoke-MxcPipeline -Module Widgets { Get-Widget | Sort-Object Size }' }
        @{ Preference = 'None'; Call = 'Invoke-MxcPipeline { Get-Widget -Count $first.Length | Update-Widget -HardFailSize 1 }' }
        @{ Preference = 'None'; Call = 'Trace-MxcFusion { Get-Widget | Set-Widget }' }
    ) {
        $r = Use-Locals $Call $Preference
        $r.Count | Should -BeGreaterThan 0
        $r.Values | Should -Be ($names | ForEach-Object { "mine-$_" })
        $r.Added | Should -BeNullOrEmpty
        $r.First, $r.Args | Should -Be one, 'two three'
    }
    It 'are not overwritten in a scope that is not a function' {
        $PSMxcFusionPreference = 'Proxies'; $name = 'mine'
        . { $null = Get-Widget | Set-Widget }
        $null = . { Invoke-MxcPipeline -Module Widgets { Get-Widget } }
        $name | Should -Be mine
    }
    It 'keep the function''s own $ErrorActionPreference after a failure' {
        $s.Status = 'Real'
        function Use-Own([string] $PSMxcFusionPreference) {
            $ErrorActionPreference = 'SilentlyContinue'
            $null = Get-Widget | Update-Widget -HardFailSize 1; $?; $ErrorActionPreference
            $null = Invoke-MxcPipeline { Get-Widget | Update-Widget -HardFailSize 1 }; $?; $ErrorActionPreference
        }
        foreach ($p in 'None', 'Proxies') { Use-Own $p | Should -Be $false, 'SilentlyContinue', $false, 'SilentlyContinue' }
        $s.Status = 'Unknown'
    }
    It 'include private functions, which hide a filter from the container' {
        $PSMxcFusionPreference = 'ProxiesAndPureFilters'
        function private:Where-Object { process { 'hidden' } }
        $s.Reset(); $r = Get-Widget -Count 1 | Where-Object Size -GT 0 | Find-Widget
        $r | Should -Be hidden
        $s.Sent | Should -Be 'Get-Widget', 'Find-Widget'
    }
}
