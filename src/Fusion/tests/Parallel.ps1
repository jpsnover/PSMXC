# Runs contained calls from several runspaces at the same time. Dot-sourced after Common.ps1.
# Every object, and so every error, names the runspace it belongs to.
function Invoke-Parallel([object[]] $Sessions, [string] $ProxyPath, [int] $Count = 100) {
    $barrier = [Threading.Barrier]::new($Sessions.Count)
    $runs = foreach ($id in 0..($Sessions.Count - 1)) {
        $ps = [powershell]::Create()
        $null = $ps.AddScript({
            param($id, $s, $count, $proxyPath, $mxc, $widgets, $work, $barrier)
            $WarningPreference = 'SilentlyContinue'
            Import-Module $mxc
            $m = Import-Module $proxyPath -PassThru -DisableNameChecking
            [Microsoft.PowerShell.Mxc.MxcProxyModules]::Bind($m, [Microsoft.PowerShell.Mxc.MxcProxyBinding]::new($s, 'Widgets', $widgets))
            if ($work) { Set-Location $work }
            $in = foreach ($n in 1..$count) { [pscustomobject]@{ Name = "r$id-$n"; Size = 1; Color = 'None'; Log = '' } }
            $null = $in[0] | Update-Widget    # start before the race
            $cases = [ordered]@{
                Unfused = 'None', { $in | Update-Widget -FailSize 1 -ErrorVariable own }
                Silent  = 'None', { $in | Update-Widget -FailSize 1 -ErrorVariable own -ErrorAction SilentlyContinue }
                Fused   = 'Proxies', { $in | Update-Widget -FailSize 1 | Set-Widget }
                Warning = 'Proxies', { $in | Write-WidgetStreams -ErrorAction Ignore -InformationAction Ignore -WarningAction Continue | Set-Widget -ErrorAction Ignore }
            }
            foreach ($name in $cases.Keys) {
                $PSMxcFusionPreference, $do = $cases[$name]
                $Error.Clear(); $own = $null
                if (-not $barrier.SignalAndWait(30000)) { throw 'The runspaces did not start together.' }
                $all = @(. { . $do } 2>&1 3>&1 6>$null)
                [pscustomobject]@{
                    Id = $id; Case = $name
                    Shown = @($all | Where-Object { $_ -is [Management.Automation.ErrorRecord] } | ForEach-Object { "$_" })
                    Recorded = @($Error | ForEach-Object { "$_" }); Own = @($own | ForEach-Object { "$_" })
                    Warnings = @($all | Where-Object { $_ -is [Management.Automation.WarningRecord] }).Count
                    Output = @($all | Where-Object { $_ -isnot [Management.Automation.ErrorRecord] -and $_ -isnot [Management.Automation.WarningRecord] }).Count
                }
            }
        })
        foreach ($a in $id, $Sessions[$id], $Count, $ProxyPath, $env:MXC_TEST_MODULE, $WidgetsPath, $Work, $barrier) { $null = $ps.AddArgument($a) }
        [pscustomobject]@{ Ps = $ps; Run = $ps.BeginInvoke() }
    }
    foreach ($r in $runs) {
        if (-not $r.Run.AsyncWaitHandle.WaitOne(60000)) { throw 'A runspace did not finish within 60 seconds.' }
        $r.Ps.EndInvoke($r.Run); $r.Ps.Dispose()
    }
}
function Assert-Parallel($Results, [int] $Runspaces, [int] $Count = 100) {
    $Results | Should -HaveCount (4 * $Runspaces)
    foreach ($r in $Results) {
        $because = "$($r.Case) in runspace $($r.Id)"
        if ($r.Case -eq 'Warning') { $r.Warnings | Should -Be $Count -Because $because; continue }
        $expected = @(foreach ($n in 1..$Count) { "cannot update r$($r.Id)-$n" }) -join "`n"
        ($r.Case -eq 'Silent' ? '' : $expected) | Should -Be ($r.Shown -join "`n") -Because "shown, $because"
        if ($r.Case -ne 'Fused') { $r.Own -join "`n" | Should -Be $expected -Because "-ErrorVariable, $because" }
        [array]::Reverse($r.Recorded); $r.Recorded -join "`n" | Should -Be $expected -Because "`$Error, $because"
        $r.Output | Should -Be $Count -Because $because
    }
}
