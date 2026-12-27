# The caller's preference variables, with a real container. Unfused, fused and Invoke-MxcPipeline must all follow them.
BeforeAll {
    . $PSScriptRoot/Common.ps1
    $s = New-RealSession
    $null = Import-TestProxy $s
    Push-Location $Work    # a folder the policy grants, so that no call warns about it
    # What the caller sees: every stream as "<kind> <text>", then $Error, then -ErrorVariable own.
    function Get-Seen([string] $Text, [string] $PSMxcFusionPreference) {
        $Error.Clear(); $own = $null
        $r = . { try { . ([scriptblock]::Create($Text)) } catch { "caught $_" } } *>&1 | ForEach-Object { switch ($_) {
            { $_ -is [Management.Automation.ErrorRecord] } { "error $_"; break }
            { $_ -is [Management.Automation.InformationalRecord] } { "$($_.GetType().Name -replace 'Record') $_"; break }
            { $_ -is [Management.Automation.InformationRecord] } { "info $_"; break }
            { $_ -is [string] -or $_ -is [ValueType] } { "$_"; break }
            default { $_.Name }
        } }
        "$($r -join ', ') | $(($Error | ForEach-Object { "$_" }) -join ', ') | $own"
    }
}
AfterAll { Pop-Location; Remove-Module Widgets -Force -ErrorAction Ignore; $s.Dispose() }

Describe 'Preferences in a real container' {
    BeforeAll {
        $calls = @(
            @{ Fusion = 'None'; Call = 'Get-Widget -Count 2 -FailAt 1, 2 OWN' }
            @{ Fusion = 'None'; Call = 'Get-Widget -Count 2 | Update-Widget -FailSize 1, 2 OWN' }
            @{ Fusion = 'Proxies'; Call = 'Get-Widget -Count 2 | Update-Widget -FailSize 1, 2 OWN' }
            @{ Fusion = 'None'; Call = 'Invoke-MxcPipeline { Get-Widget -Count 2 | Update-Widget -FailSize 1, 2 } OWN' }
        )
        $e1, $e2 = 'cannot update w1', 'cannot update w2'
        function Use-Text([string] $Text) { $Text -replace 'widget (\d) is broken', 'cannot update w$1' }
    }
    It '$ErrorActionPreference = SilentlyContinue shows nothing, but $Error and -ErrorVariable have every error (D29)' {
        foreach ($c in $calls) {
            Use-Text (Get-Seen "`$ErrorActionPreference = 'SilentlyContinue'; $($c.Call -replace 'OWN', '-ErrorVariable own')" $c.Fusion) |
                Should -Be "w1, w2 | $e2, $e1 | $e1 $e2" -Because "$($c.Fusion): $($c.Call)"
        }
    }
    It 'records an earlier fused stage''s error too' {
        foreach ($p in 'None', 'Proxies') { Get-Seen '$ErrorActionPreference = "SilentlyContinue"; Get-Widget -Count 1 -FailAt 1 | Set-Widget' $p | Should -Be 'w1 | widget 1 is broken | ' }
    }
    It 'a bound -ErrorAction wins over the variable' {
        foreach ($p in 'None', 'Proxies') {
            Get-Seen '$ErrorActionPreference = "SilentlyContinue"; Get-Widget -Count 1 | Update-Widget -FailSize 1 -ErrorAction Continue' $p | Should -Be "error $e1, w1 | $e1 | "
            Get-Seen '$ErrorActionPreference = "Stop"; Get-Widget -Count 1 | Update-Widget -FailSize 1 -ErrorAction SilentlyContinue' $p | Should -Be "w1 | $e1 | "
        }
    }
    It 'Continue shows the errors and Ignore drops them' {
        foreach ($c in $calls) {
            (Use-Text (Get-Seen "`$ErrorActionPreference = 'Continue'; $($c.Call -replace 'OWN')" $c.Fusion)) | Should -Be "error $e1, w1, error $e2, w2 | $e2, $e1 | " -Because "$($c.Fusion): $($c.Call)"
            Get-Seen "`$ErrorActionPreference = 'Ignore'; $($c.Call -replace 'OWN')" $c.Fusion | Should -Be 'w1, w2 |  | ' -Because "$($c.Fusion): $($c.Call)"
        }
    }
    It 'Stop ends the script' {
        foreach ($c in $calls) {
            $seen = Use-Text (Get-Seen "`$ErrorActionPreference = 'Stop'; $($c.Call -replace 'OWN'); 'after'" $c.Fusion)
            $seen | Should -BeLike "*caught *$e1*" -Because "$($c.Fusion): $($c.Call)"; $seen | Should -Not -BeLike '*after*'
        }
    }
    It 'the other streams follow their variables' {
        $quiet = '$WarningPreference = $VerbosePreference = $DebugPreference = $InformationPreference = $ErrorActionPreference = "SilentlyContinue"; '
        $loud = '$WarningPreference = $VerbosePreference = $DebugPreference = $InformationPreference = "Continue"; '
        # As in process, a redirection receives an information record even when it is not shown.
        foreach ($call in 'Write-WidgetStreams', 'Invoke-MxcPipeline { Write-WidgetStreams }') {
            Get-Seen ($quiet + $call) None | Should -Be 'info some info, info to the host, out | an error | '
            Get-Seen ($loud + $call) None | Should -Be 'Warning a warning, Verbose a verbose, Debug a debug, info some info, info to the host, error an error, out | an error | '
        }
    }
}
