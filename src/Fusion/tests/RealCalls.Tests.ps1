# Unfused calls against a real container.
BeforeAll {
    . $PSScriptRoot/Common.ps1
    $s = New-RealSession
    $null = Import-TestProxy $s
    $PSMxcFusionPreference = 'None'
}
AfterAll { Remove-Module Widgets -Force -ErrorAction Ignore; $s.Dispose() }

Describe 'Unfused calls in a real container' {
    It 'runs in the container, not here' { (Get-Widget -Count 1).Grow | Should -BeNullOrEmpty; $s.ProcessId | Should -Not -Be $PID; $s.State | Should -Be Open }
    It 'keeps the record of its container start here, off the system log' { $s.EnsureStarted(); $auditRecords.Count | Should -BeGreaterThan 0 }
    It 'takes pipeline input and returns results in order' {
        (Get-Widget -Count 3 | Update-Widget | Set-Widget -Color Blue | ForEach-Object { "$($_.Name)/$($_.Size)/$($_.Color)" }) -join ' ' | Should -Be 'w1/11/Blue w2/12/Blue w3/13/Blue'
        1..5 | Measure-Widget | Should -Be 15
        @() | Measure-Widget | Should -Be 0
        'a', 'bbb' | Get-Widget | ForEach-Object Size | Should -Be 1, 3
    }
    It 'passes more records than the unread limit, unfused and inside ForEach-Object' {
        (Get-Widget -Count 2500 | Set-Widget).Count | Should -Be 2500
        $r = Get-WidgetNumber -Count 1200 | ForEach-Object { if ($_ % 100 -eq 0) { (Get-WidgetNumber -Count 1) + $_ } else { $_ + 1 } }
        $r.Count | Should -Be 1200; $r[-1] | Should -Be 1201
    }
    It 'brings back every stream' {
        $out = Write-WidgetStreams -Verbose -WarningVariable w -InformationVariable i -ErrorVariable e -ErrorAction SilentlyContinue -WarningAction SilentlyContinue 4>&1
        "$w" | Should -Be 'a warning'; "$e" | Should -Be 'an error'; $i.Count | Should -Be 2; $i[0].Tags | Should -Be t1
        @($out | Where-Object { $_ -is [Management.Automation.VerboseRecord] }).Message | Should -Contain 'a verbose'
        $out | Should -Contain out
        $e[0].FullyQualifiedErrorId | Should -BeLike 'AnError*'
    }
    It 'keeps -ErrorAction, -OutVariable and -ErrorVariable' {
        $r = Get-Widget -FailAt 1, 2 -ErrorAction SilentlyContinue -ErrorVariable e -OutVariable o
        $r.Count | Should -Be 3; $o.Count | Should -Be 3; "$e" | Should -Be 'widget 1 is broken widget 2 is broken'
        { Get-Widget -FailAt 2 -ErrorAction Stop } | Should -Throw 'widget 2 is broken'
    }
    It 'tells a statement-terminating error from a throw' {
        $after = & { try { Stop-Widget -How Terminate; 'after' } catch { "caught $_" } }
        $after | Should -Be 'before', 'caught terminated'
        { Stop-Widget } | Should -Throw thrown
    }
    It 'stops an endless command early and stays usable' {
        (Get-Widget -Endless | Select-Object -First 3).Count | Should -Be 3
        (Get-Widget -Count 1).Name | Should -Be w1
        $s.State | Should -Be Open
    }
    It 'resolves relative paths where the caller is' {
        $file = Join-Path $Work a.txt; Set-Content $file x
        Push-Location $Work
        try { Resolve-Widget -Path ./a.txt | Should -Be $file } finally { Pop-Location }
    }
    It 'sends a script block with the variables it reads' {
        $limit = 1
        (Get-Widget | Find-Widget -Filter { param($w) $w.Size -gt $limit }).Name | Should -Be w2, w3
    }
    It 'sets $LASTEXITCODE' { Set-WidgetExitCode 7; $global:LASTEXITCODE | Should -Be 7 }
    It 'binds the loose arguments of a simple function' {
        $m = New-Module -Name Simple {
            function Get-Loose {
                [CmdletBinding(PositionalBinding = $false)] [Microsoft.PowerShell.Mxc.MxcProxy(Module = 'Widgets', Command = 'Get-Loose', IsSimple = $true)]
                param([string] $Name, [Parameter(ValueFromPipeline)] [object] $MxcInputObject, [Parameter(ValueFromRemainingArguments)] [object[]] $MxcArguments)
                begin { $mxc = [Microsoft.PowerShell.Mxc.MxcProxyInvoker]::Begin($PSCmdlet, $PSBoundParameters) } process { $mxc.Process($_) } end { $mxc.End() } clean { if ($mxc) { $mxc.Dispose() } }
            }
        }
        [Microsoft.PowerShell.Mxc.MxcProxyModules]::Bind($m, [Microsoft.PowerShell.Mxc.MxcProxyBinding]::new($s, 'Widgets', $WidgetsPath))
        try { 'x' | Get-Loose -Name N 1 2 | Should -Be 'N:1,2:x' } finally { Remove-Module Simple }
    }
}
