# $? and $Error after a fused run, against the same pipeline unfused.
BeforeAll {
    . $PSScriptRoot/Common.ps1
    $s = [TestSession]::new('BuildTools', $WidgetsPath); $s.Options.EndpointLanguageMode = 'FullLanguage'
    $null = Import-TestProxy $s
    function Get-Status([scriptblock] $Pipe, [string] $PSMxcFusionPreference) {
        $s.Reset(); $Error.Clear(); $own = $null
        $stream = @(. { try { . $Pipe } catch { "caught $_" } } 2>&1)
        [pscustomobject]@{ Seen = "$stream"; Errors = ($Error | ForEach-Object { "$_" }) -join ','; Own = "$own"; Fused = [bool]($s.Sent -like '*|*'); Sent = $s.Sent -join ' + ' }
    }
}
AfterAll { Remove-Module Widgets -Force -ErrorAction Ignore; $s.Dispose() }

Describe 'Status of a fused run' {
    It 'is the unfused one for <_>' -ForEach @(
        { $null = Get-Widget | Set-Widget; $? }
        { $null = Get-Widget -FailAt 2 | Set-Widget; $? }
        { $null = Get-Widget | Update-Widget -FailSize 2 | Set-Widget; $? }
        { $null = Get-Widget | Update-Widget -FailSize 2; $? }
        { $null = Get-Widget -FailAt 1 | Update-Widget -FailSize 2; $? }
        { $null = Get-Widget -FailAt 1 | Update-Widget -FailSize 2 -ErrorVariable own; $?; "own=$own" }
        { $null = Get-Widget -FailAt 1 | Set-Widget -ErrorVariable own; $?; "own=$own" }
        { $null = Get-Widget -FailAt 1 | Set-Widget -ErrorAction Stop; $? }
        { $null = Get-Widget -FailAt 1 | Set-Widget -ErrorAction SilentlyContinue; $? }
        { $null = Get-Widget -FailAt 1 | Set-Widget -ErrorAction Ignore; $? }
        { $null = Get-Widget -FailAt 1 -ErrorAction SilentlyContinue | Set-Widget; $? }
        { $null = Get-Widget -FailAt 1 -ErrorAction Ignore | Set-Widget; $? }
        { $null = Get-Widget -FailAt 1 -Verbose | Set-Widget -Verbose; $? }
        { $null = Get-Widget -Count 1 | Stop-Widget -How Terminate | Set-Widget; $? }
        { $null = Get-Widget -FailAt 1 | Set-Widget | Select-Object -First 1; $? }
        { Get-Widget -FailAt 1 -Count 1 | Set-Widget | ForEach-Object Name && 'and' }
        { Get-Widget -FailAt 1 -Count 1 | Set-Widget | ForEach-Object Name || 'or' }
        { Get-Widget -Count 1 | Set-Widget | ForEach-Object Name && 'and' || 'or' }
        { $ErrorActionPreference = 'Stop'; $null = Get-Widget -FailAt 1 | Set-Widget; $? }
        { $null = 1..3 | Get-Widget | Update-Widget -FailSize 1 | Set-Widget; $? }
    ) {
        $plain = Get-Status $_ None; $fused = Get-Status $_ Proxies
        $plain.Fused, $fused.Fused | Should -Be $false, $true
        $fused.Seen | Should -Be $plain.Seen
        $fused.Errors | Should -Be $plain.Errors
    }
    It 'is false after an earlier command''s error, which is shown and recorded once' {
        $r = Get-Status { $null = Get-Widget -FailAt 2 | Set-Widget -ErrorVariable own; $?; $own.Count } Proxies
        $r.Fused | Should -BeTrue
        $r.Seen | Should -Be 'widget 2 is broken False 0'
        $r.Errors | Should -Be 'widget 2 is broken'
        $Error[0].FullyQualifiedErrorId | Should -Be 'WidgetBroken,Get-Widget'
        (Get-Status { Get-Widget -FailAt 1 -Count 1 | Set-Widget | ForEach-Object Name && 'and' || 'or' } Proxies).Seen | Should -Be 'widget 1 is broken w1 or'
        (Get-Status { $null = Get-Widget -FailAt 1 -ErrorAction SilentlyContinue | Set-Widget; $? } Proxies) | ForEach-Object { $_.Seen, $_.Errors } | Should -Be 'False', 'widget 1 is broken'
        (Get-Status { $null = Get-Widget -FailAt 1 | Set-Widget | Select-Object -First 1; $? } Proxies).Seen | Should -Be 'widget 1 is broken False'
        (Get-Status { $null = Get-Widget | Set-Widget; $? } Proxies).Seen | Should -Be True
    }
    It 'needs a command that can report: <_>' -ForEach @(
        { $null = Get-Widget -FailAt 1 -ErrorAction SilentlyContinue | Set-Widget -ErrorAction Stop; $? }
        { $a1 = 'SilentlyContinue'; $null = Get-Widget -FailAt 1 -ea $a1 | Set-Widget -ea $a1; $? }
        { $PSDefaultParameterValues = @{ '*-Widget:ErrorAction' = 'SilentlyContinue' }; $null = Get-Widget -FailAt 1 | Set-Widget; $? }
    ) {
        $plain = Get-Status $_ None; $fused = Get-Status $_ Proxies
        $fused.Fused | Should -BeFalse
        $fused.Seen, $fused.Errors | Should -Be $plain.Seen, $plain.Errors
        $plain.Seen | Should -Be False
    }
    It 'fuses when every earlier command stops at its first error' {
        (Get-Status { $null = Get-Widget -ErrorAction Stop | Set-Widget -ErrorAction Stop; $? } Proxies).Sent | Should -Be 'Get-Widget|Set-Widget'
    }
    It 'shortens a run that could not report, and says why when nothing is left' {
        $PSMxcFusionPreference = 'Proxies'
        (Trace-MxcFusion { Get-Widget -EA Stop | Set-Widget -EA SilentlyContinue | Export-Widget -EA SilentlyContinue }).Run | Should -Be 1, 1, $null
        (Trace-MxcFusion { Get-Widget -EA Continue | Set-Widget -EA Stop })[0].Decision | Should -BeLike 'Not fused: run of 1: with -ErrorAction on every command*'
    }
}
