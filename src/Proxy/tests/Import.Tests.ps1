BeforeAll {
    . $PSScriptRoot/ProxyTest.ps1
    $script:format = '<Configuration><ViewDefinitions><View><Name>v</Name><ViewSelectedBy><TypeName>TYPE</TypeName></ViewSelectedBy><TableControl><TableRowEntries><TableRowEntry><TableColumnItems><TableColumnItem><ScriptBlock>$_.Size * 2</ScriptBlock></TableColumnItem></TableColumnItems></TableRowEntry></TableRowEntries></TableControl></View></ViewDefinitions></Configuration>'
    $script:policy = New-TestPolicy
    $Sessions.Metadata['Widgets'] = New-Metadata
    function Add-FormatModule([string] $Name, [string] $Type) {
        $Sessions.Metadata[$Name] = New-Metadata -Name $Name -Commands @{ name = "Get-$Name"; kind = 'Function' }
        New-TestModule $Name -Files @{ "$Name.format.ps1xml" = $format.Replace('TYPE', $Type) } -Manifest "FormatsToProcess = '$Name.format.ps1xml'"
    }
}
AfterAll { Remove-TestRoot }

Describe 'Import-MxcModule' {
    BeforeAll { $script:folder = New-TestModule -Files @{ 'Widgets.format.ps1xml' = $format.Replace('TYPE', 'Widgets.Widget') } -Manifest "FormatsToProcess = 'Widgets.format.ps1xml'" }
    BeforeEach { Get-Module Widgets, Gadgets | Remove-Module; $script:m = Import-MxcModule $folder -MxcPolicy $policy -PassThru }

    It 'never runs the module in the host' { Join-Path $TestRoot ran-in-host.txt | Should -Not -Exist }

    It 'shows the policy and session in Get-Module' {
        $g = Get-Module Widgets
        $g.Version | Should -Be '1.2.3'
        $g.Guid | Should -Be '3f6a4a53-5a4e-4b52-9b1c-3f1d1c0e7a51'
        "$($g.MxcPolicy)" | Should -Be BuildTools
        "$($g.MxcSession)" | Should -Match 'not started'
    }

    It 'answers Get-Command and completion without a container' {
        Remove-Module Widgets
        $s = Import-MxcModule $folder -MxcPolicy $policy -PassThru | ForEach-Object MxcSession
        (Get-Command -Module Widgets).Name | Should -Be 'Get-Widget', 'Set-Widget'
        (Get-Command Get-Widget).ParameterSets.Count | Should -Be 2
        (TabExpansion2 'Get-Widget -Color ' 18).CompletionMatches.CompletionText | Should -Be 'Red', 'Green'
        (TabExpansion2 'Get-Widget -Size ' 17).CompletionMatches.CompletionText | Should -Be "'Extra Large'", 'Small'
        (TabExpansion2 'Get-Widget -Na' 14).CompletionMatches.CompletionText | Should -Be '-Name'
        $s.Starts | Should -Be 0
    }

    It 'binds the module to its session and passes the format expressions on' {
        $b = [Microsoft.PowerShell.Mxc.MxcProxyModules]::Find($m)
        $b.Session | Should -Be $m.MxcSession
        $b.ModuleManifestPath | Should -Be (Join-Path $folder Widgets.psd1)
        $c = $b.Session.Computed[$b.ModuleManifestPath]
        $c[0].TypeName, $c[0].Script | Should -Be 'Widgets.Widget', '$_.Size * 2'
    }

    It 'shares a session between modules and stops it with the last one' {
        $Sessions.Metadata['Gadgets'] = New-Metadata -Name Gadgets -Commands @{ name = 'Get-Gadget'; kind = 'Function' }
        $g = Import-MxcModule (New-TestModule Gadgets) -MxcPolicy $policy -PassThru
        $s = $m.MxcSession
        [object]::ReferenceEquals($g.MxcSession, $s) | Should -BeTrue
        Remove-Module Widgets
        $s.State | Should -Not -Be Closed
        $s.Modules.Count | Should -Be 1
        Remove-Module Gadgets
        $s.State | Should -Be Closed
    }

    It 'leaves a session it was given running' {
        $s = $Sessions.GetOrCreate((New-TestPolicy Own), [Microsoft.PowerShell.Mxc.MxcSessionOptions]@{ Dedicated = $true })
        $x = Import-MxcModule $folder -MxcSession $s -PassThru
        [object]::ReferenceEquals($x.MxcSession, $s) | Should -BeTrue
        Remove-Module Widgets
        $s.State | Should -Not -Be Closed
        $s.Modules.Count | Should -Be 0
    }

    It 'does nothing for the same module and session, and reloads with -Force' {
        $again = Import-MxcModule $folder -MxcPolicy $policy -PassThru
        [object]::ReferenceEquals($again, $m) | Should -BeTrue
        $forced = Import-MxcModule $folder -MxcPolicy $policy -PassThru -Force
        [object]::ReferenceEquals($forced, $m) | Should -BeFalse
        $forced.MxcSession.State | Should -Not -Be Closed
        @(Get-Module Widgets).Count | Should -Be 1
        Remove-Module Widgets
        $forced.MxcSession.State | Should -Be Closed
    }

    It 'replaces the proxy when the policy changes' {
        $old = $m.MxcSession
        $p2 = New-TestPolicy Second; $p2.ReadWritePaths.Add((Join-Path $TestRoot out))
        $x = Import-MxcModule $folder -MxcPolicy $p2 -PassThru
        $old.State | Should -Be Closed
        "$($x.MxcPolicy)" | Should -Be Second
        @(Get-Module Widgets).Count | Should -Be 1
    }

    It 'gets its own session when the shared one would prompt or share other variables' {
        $x = Import-MxcModule $folder -MxcPolicy $policy -PassThru -NoHostPrompt -ShareVariable a
        $x.MxcSession.Options.NoHostPrompt | Should -BeTrue
        $x.MxcSession.Options.ShareVariable | Should -Be a
    }

    It 'sets modes and state options on the policy it uses, not on the caller''s object' {
        $x = Import-MxcModule $folder -MxcPolicy $policy -PassThru -LanguageMode ConstrainedLanguage -StateSync Bidirectional -AllowEnvironmentBackflow PATH -OnUngrantedLocation Error
        $s = $x.MxcPolicy.Sidecar
        $s.LanguageMode, $s.StateSync, $s.OnUngrantedLocation | Should -Be 'ConstrainedLanguage', 'Bidirectional', 'Error'
        $s.EnvironmentBackflow | Should -Be PATH
        $x.MxcSession.Options.LanguageMode | Should -Be ConstrainedLanguage
        $policy.Sidecar.LanguageMode | Should -Be FullLanguage
    }

    It 'warns that a language mode does not hold a binary module' {
        $d = Join-Path $TestRoot modules/Bin; $null = New-Item -ItemType Directory $d -Force
        Set-Content (Join-Path $d Bin.dll) x; Set-Content (Join-Path $d Bin.psd1) "@{ RootModule = 'Bin.dll'; ModuleVersion = '1.0' }"
        $Sessions.Metadata['Bin'] = New-Metadata -Name Bin -Version 1.0 -Commands @{ name = 'Get-Bin'; kind = 'Cmdlet' }
        Import-MxcModule $d -MxcPolicy $policy -LanguageMode ConstrainedLanguage -WarningVariable w -WarningAction SilentlyContinue
        "$w" | Should -Match 'compiled code'
    }

    It 'starts the container in the background with -MxcStart Eager' {
        $p = New-TestPolicy Eager; $p.ReadOnlyPaths.Add((Join-Path $TestRoot eager))
        $s = (Import-MxcModule $folder -MxcPolicy $p -MxcStart Eager -PassThru).MxcSession
        $limit = [datetime]::UtcNow.AddSeconds(10)
        while ($s.State -ne 'Open' -and [datetime]::UtcNow -lt $limit) { Start-Sleep -Milliseconds 20 }
        $s.State | Should -Be Open
        $s.Options.Start | Should -Be Eager
    }

    It 'stops the session it made when generation fails' {
        $Sessions.Metadata['Broken'] = New-Metadata -Name Broken -Commands @{ name = "a'; calc"; kind = 'Function' }
        $before = $Sessions.Ever.Count
        $p = New-TestPolicy Failing; $p.ReadOnlyPaths.Add((Join-Path $TestRoot q))
        Get-MxcErrorId { Import-MxcModule (New-TestModule Broken) -MxcPolicy $p } | Should -Be MxcMetadataInvalid
        $Sessions.Ever[$before].State | Should -Be Closed
        Get-Module Broken | Should -BeNullOrEmpty
    }

    It 'refuses metadata for another module or version' {
        $Sessions.Metadata['Liar'] = New-Metadata -Name Other
        Get-MxcErrorId { Import-MxcModule (New-TestModule Liar) -MxcPolicy $policy } | Should -Be MxcMetadataInvalid
    }

    It 'reports a missing module and a missing policy' {
        Get-MxcErrorId { Import-MxcModule NoSuchModule -MxcPolicy $policy } | Should -Be MxcModuleNotFound
        Get-MxcErrorId { Import-MxcModule $folder } | Should -Be MxcPolicyRequired
    }
}

