# Spec end-to-end example E2E-01: try an unfamiliar gallery module safely. A policy that can read the module and write only
# to a scratch folder, no network; Import-MxcModule with ConstrainedLanguage; Get-Command and Get-Help answered from the
# proxy and cache with no container; the first real call starts the container. CoolTools is the gallery-module fixture.
# Runs on Windows and Linux.
BeforeAll {
    Import-Module "$PSScriptRoot/helpers/MxcTest.psm1" -Force
    # PSMCX p/9#28: dot-source (not import) so container-start audit records stay in memory; it imports $env:MXC_TEST_MODULE.
    . (Join-Path (Split-Path $PSScriptRoot) src/Runtime/tests/CollectAudit.ps1)
    $script:root = (New-Item -ItemType Directory (Join-Path ([IO.Path]::GetTempPath()) "e2e01-$([guid]::NewGuid().ToString('n').Substring(0,8))")).FullName
    $script:oldCache = $env:XDG_CACHE_HOME, $env:LOCALAPPDATA
    if ($IsWindows) { $env:LOCALAPPDATA = Join-Path $root cache } else { $env:XDG_CACHE_HOME = Join-Path $root cache }
    $script:cooltools = Split-Path (Install-MxcTestFixture CoolTools -Destination (Join-Path $root modules))
    $script:scratch = (New-Item -ItemType Directory (Join-Path $root 'mxc-scratch')).FullName
    $script:server = Join-Path (Split-Path $env:MXC_TEST_MODULE) container
    $script:service = [Microsoft.PowerShell.Mxc.MxcServices]::Get[Microsoft.PowerShell.Mxc.IMxcSessionService]()

    $p = New-MxcPolicy -Name Untrusted -Containment Process -ForPowerShell -ForModule $cooltools |
        Add-MxcFileRule -ReadOnly $server -ReadWrite $scratch
    # A first import is a cache miss and starts a container to collect metadata. The spec shows the proxy answered from the
    # cache with no container, so warm the cache first (as a module author would ship it); the observed import is a cache hit.
    $null = New-MxcProxyModule $cooltools -MxcPolicy $p -LanguageMode ConstrainedLanguage -WarningAction SilentlyContinue
    $script:module = Import-MxcModule $cooltools -MxcPolicy $p -LanguageMode ConstrainedLanguage -PassThru -WarningAction SilentlyContinue
}
AfterAll {
    Get-Module CoolTools | Remove-Module -ErrorAction Ignore
    if ($service) { foreach ($s in $service.Sessions) { $s.Dispose() } }
    $env:XDG_CACHE_HOME, $env:LOCALAPPDATA = $oldCache
    Remove-Item $root -Recurse -Force -ErrorAction Ignore
}

Describe 'E2E-01: an unfamiliar gallery module, contained' {
    It 'shows the policy and a session that has not started' {
        $module.MxcPolicy.Name | Should -Be Untrusted
        $module.MxcSession.State | Should -Be NotStarted
        $module.MxcPolicy.Sidecar.LanguageMode | Should -Be ConstrainedLanguage
    }
    It 'answers Get-Command from the proxy without starting the container' {
        (Get-Command -Module CoolTools).Name | Should -Contain Convert-Thing
        $module.MxcSession.State | Should -Be NotStarted
    }
    It 'answers Get-Help from cached help without starting the container' {
        { Get-Help Convert-Thing -Examples | Out-Null } | Should -Not -Throw
        $module.MxcSession.State | Should -Be NotStarted
    }
    It 'starts the container on the first real call, and the module may write only the scratch folder' {
        Set-Content (Join-Path $scratch in.txt) 'hello'
        Push-Location $scratch   # a granted location, so the call needs no fallback
        try { (Convert-Thing -Path (Join-Path $scratch in.txt)).Text | Should -Be HELLO }
        finally { Pop-Location }
        $module.MxcSession.State | Should -Be Open
    }
}
