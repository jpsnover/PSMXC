# SEC-08, second half: language mode does not limit compiled code, so the container alone holds a binary module. The first
# half, a script module, is in src/Proxy/tests/Language.Container.Tests.ps1. Real container, real compiled module.
BeforeAll {
    Import-Module "$PSScriptRoot/helpers/MxcTest.psm1" -Force
    . (Join-Path (Split-Path $PSScriptRoot) src/Runtime/tests/CollectAudit.ps1)
    $script:root = (New-Item -ItemType Directory (Join-Path ([IO.Path]::GetTempPath()) "sec08-$([guid]::NewGuid().ToString('n').Substring(0,8))")).FullName
    $script:oldCache = $env:XDG_CACHE_HOME, $env:LOCALAPPDATA
    $script:binary = Split-Path (Install-MxcTestFixture BinaryWidgets -Destination (Join-Path $root modules))
    if ($IsWindows) { $env:LOCALAPPDATA = Join-Path $root cache } else { $env:XDG_CACHE_HOME = Join-Path $root cache }
    $script:work = (New-Item -ItemType Directory (Join-Path $root work)).FullName
    $script:granted = Join-Path $work granted.txt; [IO.File]::WriteAllText($granted, 'DATA')
    $script:secret = Join-Path $root secret.txt; [IO.File]::WriteAllText($secret, 'TOPSECRET')
    $policy = New-MxcPolicy -Name Binary -ForPowerShell -ForModule $binary |
        Add-MxcFileRule -ReadOnly (Join-Path (Split-Path $env:MXC_TEST_MODULE) container) -ReadWrite $work
    Push-Location $work
    $script:module = Import-MxcModule $binary -MxcPolicy $policy -LanguageMode ConstrainedLanguage -PassThru -WarningAction SilentlyContinue
}
AfterAll {
    Get-Module BinaryWidgets | Remove-Module
    foreach ($s in @([Microsoft.PowerShell.Mxc.MxcServices]::Get[Microsoft.PowerShell.Mxc.IMxcSessionService]().Sessions)) { $s.Dispose() }
    Pop-Location
    $env:XDG_CACHE_HOME, $env:LOCALAPPDATA = $oldCache
    Remove-Item $root -Recurse -Force -ErrorAction Ignore
}

Describe 'SEC-08 a binary module under ConstrainedLanguage' {
    It 'still calls .NET, and only the container keeps it from a file outside the policy' {
        $module.MxcSession.Options.LanguageMode | Should -Be ConstrainedLanguage
        # File.ReadAllText, which the language mode refuses to a script, works in compiled code where the policy allows it.
        Read-BinaryFile $granted | Should -Be DATA
        $out = try { Read-BinaryFile $secret -ErrorAction Stop } catch { $failure = $_; 'failed' }
        $out | Should -Be failed
        "$failure" | Should -Not -Match TOPSECRET
        # The same file is readable here, so it was the container that refused.
        [IO.File]::ReadAllText($secret) | Should -Be TOPSECRET
    }
}
