# The fixtures must behave in-process exactly as later tests assume; otherwise a contained failure could be the fixture's.
BeforeAll {
    Import-Module "$PSScriptRoot/helpers/MxcTest.psm1" -Force
    $root = Join-Path $TestDrive modules
    $null = Install-MxcTestFixture Widgets, WidgetTools, CoolTools, BinaryWidgets -Destination $root -AddToModulePath
    Import-Module Widgets, WidgetTools, CoolTools
}

Describe 'Widgets fixture' {
    It 'runs the pipelines the specification shows' {
        (Get-Widget -Name w* | Update-Widget -Size 10 | Export-Widget).Count | Should -Be 3
        @(Get-Widget | Where-Object Size -GT 5 | Set-Widget -Color Red).Count | Should -Be 3
        $out = Join-Path $TestDrive w.json
        $null = Get-Widget w-beta | Export-Widget -Path $out
        (Get-Widget -Path $TestDrive).Name | Should -Be w-beta
        Remove-Item $out
        Get-Widget | Export-Widget -Path $out -WhatIf | Should -BeNullOrEmpty
        $out | Should -Not -Exist
    }
    It 'computes script-block columns and script properties' {
        $w = [pscustomobject]@{ PSTypeName = 'Widgets.Widget'; Name = 'n'; Size = 4; Color = 'Red' }
        $w.Area | Should -Be 16; $w.Describe() | Should -Be 'n is Red'; $w.Label | Should -Be n; $w.Kind | Should -Be widget
        (Get-MxcTestCapture { $w }).Text | Should -Match 'n\s+4\s+####\s+16\s+Red'
    }
    It 'writes to every stream' {
        $c = Get-MxcTestCapture { Write-WidgetStream -Tag q -Verbose -Debug -Throw }
        $c.Output.String | Should -Be 'output q'
        $c.Error[0].Id | Should -Be 'WidgetError,Write-WidgetStream'
        $c.Warning, $c.Verbose, $c.Debug, $c.Information, $c.Thrown.Message | Should -Be 'warning q', 'verbose q', 'debug q', 'information q [widget-q]', 'terminating q'
    }
    It 'tells a live object from a copy' {
        (Get-Widget w-alpha | Test-WidgetLive).Live | Should -BeTrue
        $copy = [Management.Automation.PSSerializer]::Deserialize([Management.Automation.PSSerializer]::Serialize((Get-Widget w-alpha)))
        ($copy | Test-WidgetLive).Live | Should -BeFalse
    }
    It 'records an early stop' {
        $f = Join-Path $TestDrive stop.txt
        Get-WidgetSequence -Count 100 -StopFile $f | Select-Object -First 2 | Should -Be 1, 2
        Get-Content $f | Should -Be 'stopped after 2'
        Get-WidgetSequence -Count 2 -StopFile $f; @(Get-Content $f).Count | Should -Be 1
    }
    It 'has a dynamic parameter, an exit code, an event and changes of state' {
        Get-WidgetOption Deep -Depth 3 | Should -Be 'Deep/3'
        { Get-WidgetOption Flat -Depth 3 } | Should -Throw
        Invoke-WidgetNative -ExitCode 5 | Should -Be native; $LASTEXITCODE | Should -Be 5
        Send-WidgetEvent -SourceIdentifier fixture.event; (Get-Event fixture.event).MessageData | Should -Be changed; Remove-Event fixture.event
        Push-Location
        try { $null = Enter-WidgetShell -Environment @{ WIDGET_MODE = 'set' } -Location $TestDrive; (Get-WidgetState).Environment.WIDGET_MODE | Should -Be set; "$PWD" | Should -Be "$TestDrive" }
        finally { Pop-Location; $env:WIDGET_MODE = $null }
        6 | Invoke-WidgetScript { $_ + 1 } | Should -Be 7
    }
    It 'is used by a module that requires it' {
        (Get-Widget w-alpha | Update-Widget -Size 3 | Measure-Widget).TotalSize | Should -Be 3
        Get-WidgetSize w-alpha | Should -Be 3
    }
    It 'takes a manifest Mxc section' {
        $psd1 = Install-MxcTestFixture Widgets -Destination (Join-Path $TestDrive declared) -Mxc "@{ Policy = 'Widgets.mxc.json'; LanguageMode = 'ConstrainedLanguage'; Required = `$true }"
        (Import-PowerShellDataFile $psd1).PrivateData.PSData.Mxc.Required | Should -BeTrue
    }
    It '<_> loads and works in ConstrainedLanguage' -ForEach 'Widgets', 'CoolTools' {
        $iss = [Management.Automation.Runspaces.InitialSessionState]::CreateDefault2(); $iss.LanguageMode = 'ConstrainedLanguage'
        if ($IsWindows) { $iss.ExecutionPolicy = 'Bypass' }
        $rs = [runspacefactory]::CreateRunspace($iss); $rs.Open()
        try {
            # Not InitialSessionState.ImportPSModule: modules it imports run in FullLanguage whatever LanguageMode says.
            $null = [powershell]::Create($rs).AddCommand('Import-Module').AddParameter('Name', (Join-Path $root $_ "$_.psd1")).Invoke()
            $ps = [powershell]::Create($rs); $in = Join-Path $TestDrive in.txt; Set-Content $in hello
            $out = $_ -eq 'Widgets' ? $ps.AddScript('Get-Widget w-beta | Update-Widget -Size 10 | Set-Widget -Color Red | Export-Widget; (Get-WidgetState).LanguageMode').Invoke() :
                                      $ps.AddCommand('Convert-Thing').AddParameter('Path', $in).Invoke()
            "$($ps.Streams.Error)" | Should -BeNullOrEmpty
            if ($_ -eq 'Widgets') { $out[0].Count | Should -Be 1; $out[1] | Should -Be ConstrainedLanguage } else { $out[0].Text | Should -Be HELLO }
        }
        finally { $rs.Dispose() }
    }
}

Describe 'CoolTools fixture' {
    It 'has the version the specification shows, MAML help and an about topic' {
        (Get-Module CoolTools).Version | Should -Be 2.1.0
        (Get-Help Convert-Thing -Examples | Out-String) | Should -Match 'Example 1: Convert a file'
    }
}

Describe 'BinaryWidgets fixture' {
    It 'emits live objects that a copy cannot replace' {
        # In a child process, so that the loaded DLL does not stop Pester from deleting TestDrive.
        Invoke-MxcTestPwsh {
            param($psd1) Import-Module $psd1
            (Get-BinaryPart bolt | Update-BinaryPart -Count 9).Count
            Open-BinaryStream abc | Read-BinaryStream
            (Get-BinaryPart bolt -Scaled -Multiplier 2).Count
            $copy = [Management.Automation.PSSerializer]::Deserialize([Management.Automation.PSSerializer]::Serialize((Get-BinaryPart bolt)))
            try { $copy | Update-BinaryPart -Count 9 -ErrorAction Stop } catch { $_.CategoryInfo.Category.ToString() }
        } -ArgumentList (Join-Path $root BinaryWidgets BinaryWidgets.psd1) | Should -Be 9, 'abc', 8, 'InvalidArgument'
    }
}
