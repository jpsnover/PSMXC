# The specification's contained-module examples, run in a real container through Import-MxcModule (the phase-0 form of
# Import-Module -MxcPolicy): language mode, the endpoint language mode, and the synced-state example. The Widgets fixture
# stands in for the spec's Widgets module. A fresh temp root and an isolated proxy cache keep this off the real user's state.
BeforeAll {
    Import-Module "$PSScriptRoot/helpers/MxcTest.psm1" -Force
    # PSMCX p/9#28: dot-source (not import) so container-start audit records stay in memory; it imports $env:MXC_TEST_MODULE.
    . (Join-Path (Split-Path $PSScriptRoot) src/Runtime/tests/CollectAudit.ps1)
    $script:root = (New-Item -ItemType Directory (Join-Path ([IO.Path]::GetTempPath()) "mxcex-$([guid]::NewGuid().ToString('n').Substring(0,8))")).FullName
    $script:oldCache = $env:XDG_CACHE_HOME, $env:LOCALAPPDATA
    if ($IsWindows) { $env:LOCALAPPDATA = Join-Path $root cache } else { $env:XDG_CACHE_HOME = Join-Path $root cache }
    $script:modules = Join-Path $root modules
    $script:widgets = Split-Path (Install-MxcTestFixture Widgets -Destination $modules)   # the Widgets fixture folder
    $script:work = (New-Item -ItemType Directory (Join-Path $root work)).FullName
    $script:server = Join-Path (Split-Path $env:MXC_TEST_MODULE) container                 # the pwsh server the container runs
    $script:service = [Microsoft.PowerShell.Mxc.MxcServices]::Get[Microsoft.PowerShell.Mxc.IMxcSessionService]()
    function New-ExamplePolicy { New-MxcPolicy -Name BuildTools -ForPowerShell | Add-MxcFileRule -ReadOnly $widgets, $server -ReadWrite $work }
}
AfterAll {
    Get-Module Widgets | Remove-Module -ErrorAction Ignore
    if ($service) { foreach ($s in $service.Sessions) { $s.Dispose() } }
    $env:XDG_CACHE_HOME, $env:LOCALAPPDATA = $oldCache
    Remove-Item $root -Recurse -Force -ErrorAction Ignore
}

Describe 'Example: a contained module with -LanguageMode ConstrainedLanguage' {
    BeforeAll {
        Get-Module Widgets | Remove-Module -ErrorAction Ignore
        $script:m = Import-MxcModule $widgets -MxcPolicy (New-ExamplePolicy) -LanguageMode ConstrainedLanguage -PassThru -WarningAction SilentlyContinue
    }
    It 'loads a proxy locally and keeps the module in its container' {
        $m.MxcSession | Should -Not -BeNullOrEmpty
        $m.MxcSession.GetType().Assembly.GetName().Name | Should -Be Microsoft.PowerShell.Mxc.Runtime
        $m.MxcPolicy.Sidecar.LanguageMode | Should -Be ConstrainedLanguage
    }
    It 'runs the module code in ConstrainedLanguage inside the container' {
        (Get-WidgetState).LanguageMode | Should -Be ConstrainedLanguage
    }
    It 'runs the pipeline the specification shows, entirely in the container' {
        (Get-Widget -Name w* | Update-Widget -Size 10 | Export-Widget).Count | Should -Be 3
    }
}

Describe 'Example: an endpoint that takes only command calls (-EndpointLanguageMode NoLanguage)' {
    BeforeAll {
        Get-Module Widgets | Remove-Module -ErrorAction Ignore
        $script:m = Import-MxcModule $widgets -MxcPolicy (New-ExamplePolicy) -EndpointLanguageMode NoLanguage -PassThru -WarningAction SilentlyContinue
    }
    It 'records the endpoint mode and still answers plain command calls' {
        $m.MxcPolicy.Sidecar.EndpointLanguageMode | Should -Be NoLanguage
        (Get-Widget w-beta).Name | Should -Be w-beta
    }
}

Describe 'Example: synced state' {
    BeforeAll {
        Get-Module Widgets | Remove-Module -ErrorAction Ignore
        $script:m = Import-MxcModule $widgets -MxcPolicy (New-ExamplePolicy) -PassThru -WarningAction SilentlyContinue
        Push-Location $work
        $env:WIDGET_MODE = 'fast'
        $script:oldVerbose = $VerbosePreference; $VerbosePreference = 'Continue'
    }
    AfterAll { Pop-Location; $env:WIDGET_MODE = $null; $VerbosePreference = $oldVerbose }
    It 'sees the host location and environment in the container' {
        $state = Get-WidgetState
        $state.Location | Should -Be $work
        $state.Environment.WIDGET_MODE | Should -Be fast
    }
    It 'resolves a relative path against the host location before the call, not in the container' {
        # If the host resolved ./today.json it received the absolute path; if the container did, it would be relative.
        $summary = Export-Widget -Path ./today.json
        $summary.Path | Should -Be (Join-Path $work today.json)
        $summary.Path | Should -Exist
    }
    It 'streams verbose records from the container back to the host' {
        $v = Export-Widget -Path ./today.json -Verbose 4>&1 | Where-Object { $_ -is [Management.Automation.VerboseRecord] }
        "$v" | Should -Match 'Exporting \d+ widgets'
    }
    It 'warns and keeps the contained location when the host moves somewhere the policy does not grant' {
        $null = Get-WidgetState                       # establishes the contained location as the work folder
        $ungranted = (New-Item -ItemType Directory (Join-Path $root elsewhere)).FullName
        Set-Location $ungranted
        try {
            $w = @(); $state = Get-WidgetState -WarningVariable w -WarningAction SilentlyContinue
            "$w" | Should -Match 'is not granted; the contained location remains '
            "$w" | Should -Match ([regex]::Escape($work))
            $state.Location | Should -Be $work
        }
        finally { Set-Location $work }
    }
}
