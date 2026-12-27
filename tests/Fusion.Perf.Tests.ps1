# PRF-05: a fused pipeline is faster than the same one unfused. Fusion sends adjacent proxies as one contained run (one
# round trip); unfused, each proxy is its own round trip. The owners' perf tests measure absolute costs; this is the only
# fused-vs-unfused comparison, so it is mine. *.Perf.Tests.ps1 runs alone and last. Real container on Windows and Linux.
BeforeAll {
    Import-Module "$PSScriptRoot/helpers/MxcTest.psm1" -Force
    # PSMCX p/9#28: dot-source (not import) so container-start audit records stay in memory; it imports $env:MXC_TEST_MODULE.
    . (Join-Path (Split-Path $PSScriptRoot) src/Runtime/tests/CollectAudit.ps1)
    $script:root = (New-Item -ItemType Directory (Join-Path ([IO.Path]::GetTempPath()) "prf05-$([guid]::NewGuid().ToString('n').Substring(0,8))")).FullName
    $script:oldCache = $env:XDG_CACHE_HOME, $env:LOCALAPPDATA
    if ($IsWindows) { $env:LOCALAPPDATA = Join-Path $root cache } else { $env:XDG_CACHE_HOME = Join-Path $root cache }
    $script:widgetsMod = Split-Path (Install-MxcTestFixture Widgets -Destination (Join-Path $root modules))
    $script:work = (New-Item -ItemType Directory (Join-Path $root work)).FullName
    $null = New-Item -ItemType Directory (Join-Path $work widgets)
    Set-Content (Join-Path $work widgets a.json) '{"Name":"wa","Id":"0000000a-0000-0000-0000-000000000000","Size":3,"Color":"Red","Tags":[]}'
    Set-Content (Join-Path $work widgets b.json) '{"Name":"wb","Id":"0000000b-0000-0000-0000-000000000000","Size":4,"Color":"Blue","Tags":[]}'
    $script:server = Join-Path (Split-Path $env:MXC_TEST_MODULE) container
    $script:service = [Microsoft.PowerShell.Mxc.MxcServices]::Get[Microsoft.PowerShell.Mxc.IMxcSessionService]()
    $script:policy = New-MxcPolicy -Name BuildTools -ForPowerShell | Add-MxcFileRule -ReadOnly $widgetsMod, $server -ReadWrite $work
    Set-MxcWarmPool -MxcPolicy $policy -Count 1
    $null = Import-MxcModule $widgetsMod -MxcPolicy $policy -MxcStart Warm -PassThru -WarningAction SilentlyContinue
    Set-Location $work
}
AfterAll {
    Set-Location $PSScriptRoot
    Set-MxcWarmPool -MxcPolicy $policy -Count 0 -ErrorAction Ignore
    Get-Module Widgets | Remove-Module -ErrorAction Ignore
    if ($service) { foreach ($s in $service.Sessions) { $s.Dispose() } }
    $env:XDG_CACHE_HOME, $env:LOCALAPPDATA = $oldCache
    Remove-Item $root -Recurse -Force -ErrorAction Ignore
}

Describe 'PRF-05 a fused pipeline beats the same one unfused' {
    It 'runs a four-proxy pipeline faster fused than unfused' {
        # The same pipeline both ways: fused is one contained run, unfused is four. Measured by the median of many samples.
        $block = { Get-Widget -Path ./widgets | Update-Widget -Size 1 | Set-Widget -Color Red | Export-Widget -Path ./o.json }
        $fused = Measure-MxcTestSample { $PSMxcFusionPreference = 'Proxies'; & $block } -Count 25
        $unfused = Measure-MxcTestSample { $PSMxcFusionPreference = 'None'; & $block } -Count 25
        Write-Host "PRF-05 median ms: fused $([math]::Round($fused.Median,1)), unfused $([math]::Round($unfused.Median,1))"
        $fused.Median | Should -BeLessThan $unfused.Median
    }
}
