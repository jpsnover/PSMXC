# Spec end-to-end example E2E-03: a working session with synced state and a fused pipeline. Also covers traceability row
# FUN-23 (Fusion): the state envelope carries host location, environment and preferences into the container, relative paths
# are resolved by the host before the call, verbose records stream back, and a cd to an ungranted path warns and keeps the
# contained location. Runs on Windows and Linux.
BeforeAll {
    Import-Module "$PSScriptRoot/helpers/MxcTest.psm1" -Force
    # Dot-source (not import): the launcher logs every container start to the system log, and this keeps them in memory
    # so the suite does not write to the real log (PSMCX p/9#28). It imports $env:MXC_TEST_MODULE for us.
    $script:collectAudit = Join-Path (Split-Path $PSScriptRoot) src/Runtime/tests/CollectAudit.ps1
    . $collectAudit
    $script:root = (New-Item -ItemType Directory (Join-Path ([IO.Path]::GetTempPath()) "e2e03-$([guid]::NewGuid().ToString('n').Substring(0,8))")).FullName
    $script:oldCache = $env:XDG_CACHE_HOME, $env:LOCALAPPDATA
    if ($IsWindows) { $env:LOCALAPPDATA = Join-Path $root cache } else { $env:XDG_CACHE_HOME = Join-Path $root cache }
    $script:widgetsMod = Split-Path (Install-MxcTestFixture Widgets -Destination (Join-Path $root modules))
    $script:repo = (New-Item -ItemType Directory (Join-Path $root repo)).FullName          # stands in for C:\src\repo
    $null = New-Item -ItemType Directory (Join-Path $repo widgets), (Join-Path $repo out)
    Set-Content (Join-Path $repo widgets a.json) '{"Name":"wa","Id":"0000000a-0000-0000-0000-000000000000","Size":3,"Color":"Red","Tags":[]}'
    Set-Content (Join-Path $repo widgets b.json) '{"Name":"wb","Id":"0000000b-0000-0000-0000-000000000000","Size":4,"Color":"Blue","Tags":[]}'
    $script:server = Join-Path (Split-Path $env:MXC_TEST_MODULE) container
    $script:service = [Microsoft.PowerShell.Mxc.MxcServices]::Get[Microsoft.PowerShell.Mxc.IMxcSessionService]()

    $script:policy = New-MxcPolicy -Name BuildTools -ForPowerShell | Add-MxcFileRule -ReadOnly $widgetsMod, $server -ReadWrite $repo
    # -MxcStart Warm takes a container from a pre-started pool; keep one ready for this policy.
    Set-MxcWarmPool -MxcPolicy $policy -Count 1
    # The spec's example (line 60) fuses a pure filter { $_.Size -gt $min } into one run. A script-block filter fuses only
    # when the endpoint takes script (FUS-07), and the default EndpointLanguageMode is NoLanguage, so this import names
    # ConstrainedLanguage to make the example's "one run" hold. The spec's literal import omits it (flagged to PSMCX).
    $script:module = Import-MxcModule $widgetsMod -MxcPolicy $policy -MxcStart Warm -EndpointLanguageMode ConstrainedLanguage -PassThru -WarningAction SilentlyContinue
    Set-Location $repo
    $env:WIDGET_PROFILE = 'ci'
}
AfterAll {
    Set-Location $PSScriptRoot
    $env:WIDGET_PROFILE = $null
    Set-MxcWarmPool -MxcPolicy $policy -Count 0 -ErrorAction Ignore
    Get-Module Widgets | Remove-Module -ErrorAction Ignore
    if ($service) { foreach ($s in $service.Sessions) { $s.Dispose() } }
    $env:XDG_CACHE_HOME, $env:LOCALAPPDATA = $oldCache
    Remove-Item $root -Recurse -Force -ErrorAction Ignore
}

Describe 'E2E-03 state: the container sees the host location, environment and preferences' {
    BeforeEach { Set-Location $repo }
    It 'runs the Export-Widget example end to end: state syncs, the relative path resolves on the host, and verbose records stream back' {
        # Traceability FUN-23 points here: one test that runs the specification's Export-Widget example start to finish.
        $state = Get-WidgetState
        $state.Location | Should -Be $repo                                   # host location carried in
        $state.Environment.WIDGET_PROFILE | Should -Be ci                    # host environment carried in
        $v = Get-Widget -Path ./widgets | Export-Widget -Path ./out/all.json -Verbose 4>&1
        $summary = $v | Where-Object { $_ -isnot [Management.Automation.VerboseRecord] }
        $verbose = $v | Where-Object { $_ -is [Management.Automation.VerboseRecord] }
        $summary.Path | Should -Be (Join-Path $repo out all.json)             # ./out/all.json resolved by the host, not the container
        $summary.Path | Should -Exist
        "$verbose" | Should -Match 'Exporting \d+ widgets'                    # verbose records streamed back from the container
    }
    It 'carries the host location and environment into the container' {
        $state = Get-WidgetState
        $state.Location | Should -Be $repo
        $state.Environment.WIDGET_PROFILE | Should -Be ci
    }
    It 'resolves a relative output path against the host location before the call, not in the container' {
        $summary = Export-Widget -Path ./out/today.json
        # If the host resolved it, the cmdlet received the absolute host path; if the container did, it would be relative.
        $summary.Path | Should -Be (Join-Path $repo out today.json)
        $summary.Path | Should -Exist
    }
    It 'streams verbose records from the container back to the host' {
        $v = Get-Widget -Path ./widgets | Export-Widget -Path ./out/v.json -Verbose 4>&1 |
            Where-Object { $_ -is [Management.Automation.VerboseRecord] }
        "$v" | Should -Match 'Exporting \d+ widgets'
    }
    It 'warns and keeps the contained location when the host cd''s to a path the policy does not grant' {
        $null = Get-WidgetState                       # establishes the contained location as the repo
        Set-Location $root                            # not granted
        $w = @(); $state = Get-WidgetState -WarningVariable w -WarningAction SilentlyContinue
        "$w" | Should -Match "is not granted; the contained location remains "
        "$w" | Should -Match ([regex]::Escape($repo))
        $state.Location | Should -Be $repo
    }
}

Describe 'E2E-03 fusion: proxies in one session fuse into one contained run' {
    BeforeEach { Set-Location $repo }
    It 'runs a three-proxy pipeline with -WhatIf: nothing is written, and the -WhatIf line names the host-resolved path' {
        Remove-Item (Join-Path $repo out w.json) -ErrorAction Ignore
        $target = Join-Path $repo out w.json
        # The -WhatIf line reaches the host as it does in process, but Start-Transcript does not record it (D47). PSMCX
        # confirmed (p/9#28) that a child pwsh prints it to its output, fused and unfused. Run the fused example there and read it.
        $child = Join-Path $root whatif.ps1
        Set-Content -LiteralPath $child -Value @'
param($collect, $widgetsMod, $server, $repo)
. $collect
$p = New-MxcPolicy -Name BuildTools -ForPowerShell | Add-MxcFileRule -ReadOnly $widgetsMod, $server -ReadWrite $repo
$null = Import-MxcModule $widgetsMod -MxcPolicy $p -PassThru -WarningAction SilentlyContinue
Set-Location $repo
Get-Widget -Path ./widgets | Update-Widget -Size 10 | Export-Widget -Path ./out/w.json -WhatIf
'@
        $pwsh = Join-Path $PSHOME ($IsWindows ? 'pwsh.exe' : 'pwsh')
        $text = & $pwsh -NoProfile -NonInteractive -File $child $collectAudit $widgetsMod $server $repo 2>&1 | Out-String
        # The whole -WhatIf line, with the absolute host path the host resolved ./out/w.json to before the call.
        $text | Should -Match ([regex]::Escape("Performing the operation `"Export`" on target `"$target`"."))
        $target | Should -Not -Exist                       # -WhatIf wrote nothing
    }
    It 'breaks into two fused runs around a host command in the middle, and the objects cross the boundary' {
        $seen = $null
        $result = Get-Widget -Path ./widgets | Update-Widget -Size 10 | Tee-Object -Variable seen | Set-Widget -Color Red | Export-Widget
        $seen.Size | Should -Be 10, 10
        $result.Count | Should -Be 2
        # Prove it is two fused runs, not one, and not five single runs: Tee-Object runs in the host ($null) between runs 1 and 2.
        $plan = Trace-MxcFusion { Get-Widget -Path ./widgets | Update-Widget -Size 10 | Tee-Object -Variable x | Set-Widget -Color Red | Export-Widget }
        $plan.Run | Should -Be 1, 1, $null, 2, 2
    }
    It 'fuses a pure filter when $PSMxcFusionPreference allows it, sending $min by value' {
        $PSMxcFusionPreference = 'ProxiesAndPureFilters'
        $min = 3
        $r = Get-Widget -Path ./widgets | Where-Object { $_.Size -gt $min } | Set-Widget -Color Red
        $r.Name | Should -Be wb
        $r.Color | Should -Be Red
        # The exact decision for each stage, not just that the word "Fused" appears: proxy, fused pure filter, proxy, one run.
        $plan = Trace-MxcFusion { Get-Widget -Path ./widgets | Where-Object { $_.Size -gt $min } | Set-Widget -Color Red }
        $plan.Decision | Should -Be 'Fused (run 1)', 'Fused (run 1)', 'Fused (run 1)'
    }
}
