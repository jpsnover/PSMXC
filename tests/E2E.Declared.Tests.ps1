# Spec end-to-end example E2E-05: a module that declares its own containment. Its manifest carries an Mxc section with
# Required = $true; the author ships proxy data with New-MxcProxyModule so the first import is a cache hit; a plain import
# (no -MxcPolicy) is contained because the manifest requires it, and starts no container. Runs on Windows and Linux.
BeforeAll {
    Import-Module "$PSScriptRoot/helpers/MxcTest.psm1" -Force
    # PSMCX p/9#28: dot-source (not import) so container-start audit records stay in memory; it imports $env:MXC_TEST_MODULE.
    . (Join-Path (Split-Path $PSScriptRoot) src/Runtime/tests/CollectAudit.ps1)
    $script:root = (New-Item -ItemType Directory (Join-Path ([IO.Path]::GetTempPath()) "e2e05-$([guid]::NewGuid().ToString('n').Substring(0,8))")).FullName
    $script:oldCache = $env:XDG_CACHE_HOME, $env:LOCALAPPDATA
    if ($IsWindows) { $env:LOCALAPPDATA = Join-Path $root cache } else { $env:XDG_CACHE_HOME = Join-Path $root cache }
    $script:work = (New-Item -ItemType Directory (Join-Path $root work)).FullName
    $script:server = Join-Path (Split-Path $env:MXC_TEST_MODULE) container
    $script:service = [Microsoft.PowerShell.Mxc.MxcServices]::Get[Microsoft.PowerShell.Mxc.IMxcSessionService]()

    # The module declares its own policy (Required) and a constrained language mode, as the spec's manifest shows.
    $script:widgets = Split-Path (Install-MxcTestFixture Widgets -Destination (Join-Path $root modules) `
            -Mxc "@{ Policy = 'Widgets.mxc.json'; LanguageMode = 'ConstrainedLanguage'; Required = `$true }")
    # The sidecar policy the manifest names: it grants the module, the server and a work folder.
    New-MxcPolicy -Name Declared -ForPowerShell | Add-MxcFileRule -ReadOnly $widgets, $server -ReadWrite $work |
        Export-MxcPolicy (Join-Path $widgets Widgets.mxc.json)

    # Author, at publish time: ship the proxy data next to the module so the first user import is a cache hit.
    $null = New-MxcProxyModule -Path $widgets -OutputPath (Join-Path $widgets MxcProxy) -WarningAction SilentlyContinue
    # User: a plain import, no -MxcPolicy. The manifest requires containment, so it is contained; the shipped data is a hit.
    $script:module = Import-MxcModule $widgets -PassThru -WarningAction SilentlyContinue
}
AfterAll {
    Get-Module Widgets | Remove-Module -ErrorAction Ignore
    if ($service) { foreach ($s in $service.Sessions) { $s.Dispose() } }
    $env:XDG_CACHE_HOME, $env:LOCALAPPDATA = $oldCache
    Remove-Item $root -Recurse -Force -ErrorAction Ignore
}

Describe 'E2E-05: a module that declares its own containment' {
    It 'is contained by its own manifest, without the caller naming a policy' {
        $module.MxcPolicy | Should -Not -BeNullOrEmpty
        $module.MxcPolicy.Sidecar.LanguageMode | Should -Be ConstrainedLanguage
    }
    It 'is a cache hit from the shipped proxy data: no container starts at import' {
        $module.MxcSession.State | Should -Be NotStarted
    }
    It 'still runs its commands in the container on the first call' {
        Push-Location $work
        try { (Get-Widget w-beta).Name | Should -Be w-beta }
        finally { Pop-Location }
        $module.MxcSession.State | Should -Be Open
    }
}
