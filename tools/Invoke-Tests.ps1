# Runs every test file in its own fresh unpackaged pwsh, several at a time. With -Perf it runs only the
# *.Perf.Tests.ps1 files, one by one; build.ps1 does that last, one platform at a time, so other load does not distort timings.
# Tests read MXC_TEST_MODULE (staged manifest), MXC_EXEC_PATH (the MXC executor for this OS) and MXC_TEST_PWSH74 (the
# oldest PowerShell the module supports).
param([Parameter(Mandatory)] [string] $ModulePath, [Parameter(Mandatory)] [string] $MxcExec, [Parameter(Mandatory)] [string] $Pester, [Parameter(Mandatory)] [string] $Path,
    [Parameter(Mandatory)] [string] $MinimumPwsh,
    [switch] $Perf, [int] $FileTimeoutSeconds = 300, [int] $Throttle = [Math]::Clamp([Environment]::ProcessorCount / 2, 1, 4))
$ErrorActionPreference = 'Stop'
$env:MXC_TEST_MODULE = $ModulePath; $env:MXC_EXEC_PATH = $MxcExec; $env:MXC_TEST_PWSH74 = $MinimumPwsh
# Some shells set this to Bypass, which hides failures that a user would see.
$env:PSExecutionPolicyPreference = $null
$files = @($Path -split ';' | Where-Object { Test-Path $_ } | ForEach-Object { Get-ChildItem $_ -Recurse -Filter *.Tests.ps1 } |
    Where-Object { ($_.Name -like '*.Perf.Tests.ps1') -eq $Perf })
if (-not $files) { throw "No tests found under $Path" }

$run = {
    $file = $_; $pesterPath = $using:Pester; $exe = Join-Path $PSHOME ($IsWindows ? "pwsh.exe" : "pwsh")
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $output = & $exe -NoProfile -Command {
        param($pesterPath, $file, $timeout)
        # A hung file is ended, with whatever it started, and reported as a failure.
        $null = [powershell]::Create().AddScript({
            param($timeout)
            Start-Sleep $timeout
            [Console]::Error.WriteLine("timed out after $timeout s")
            Get-Process | Where-Object { $_.Parent.Id -eq $PID } | ForEach-Object { try { $_.Kill($true) } catch { } }
            [Environment]::Exit(124)
        }).AddArgument($timeout).BeginInvoke()
        Import-Module $pesterPath
        # Pester lists TestDrive through links after each block, and deletes what is new, also in the folder a link leads to.
        # These two do the same without entering a link; the link itself is still removed.
        & (Get-Module Pester) {
            function script:Get-TestDriveChildItem ($TestDrivePath) {
                if (-not [IO.Directory]::Exists($TestDrivePath)) { return }
                $folders = [Collections.Generic.Stack[string]]::new(); $folders.Push($TestDrivePath)
                while ($folders.Count) {
                    foreach ($i in [IO.DirectoryInfo]::new($folders.Pop()).GetFileSystemInfos()) {
                        $i.FullName
                        if ($i -is [IO.DirectoryInfo] -and -not ($i.Attributes -band [IO.FileAttributes]::ReparsePoint)) { $folders.Push($i.FullName) }
                    }
                }
            }
            function script:Clear-TestDrive ([string[]] $Exclude, [string] $TestDrivePath) {
                $keep = [Collections.Generic.HashSet[string]]::new([string[]]@($Exclude))
                foreach ($i in @(Get-TestDriveChildItem $TestDrivePath)) {
                    if (-not $keep.Contains($i)) { & $SafeCommands['Remove-Item'] -LiteralPath $i -Force -Recurse -ErrorAction Ignore }
                }
            }
        }
        $c = New-PesterConfiguration
        $c.Run.Path = $file; $c.Run.PassThru = $true; $c.Output.Verbosity = 'None'
        $r = Invoke-Pester -Configuration $c
        [pscustomobject]@{
            Result = [string]$r.Result; Passed = $r.PassedCount; Failed = $r.FailedCount; Skipped = $r.SkippedCount
            Failures = @($r.Failed | ForEach-Object { "$($_.ExpandedPath)`n    $($_.ErrorRecord -join "`n    ")" }) +
                       @($r.FailedContainers | ForEach-Object { "container: $($_.ErrorRecord -join "`n    ")" }) +
                       @($r.FailedBlocks | ForEach-Object { "$($_.ExpandedPath): $($_.ErrorRecord -join "`n    ")" })
            SkippedNames = @($r.Skipped.ExpandedPath)
        }
    } -args $pesterPath, $file, $using:FileTimeoutSeconds 2>&1
    $r = $output | Where-Object { $_.PSObject.Properties['Passed'] } | Select-Object -Last 1
    # A file whose process dies without a result is a failure, never a silent pass.
    if (-not $r) { $r = [pscustomobject]@{ Result = 'Crashed'; Passed = 0; Failed = 1; Skipped = 0; Failures = @("no result: $($output | Out-String)"); SkippedNames = @() } }
    [pscustomobject]@{ File = $file; Seconds = [Math]::Round($sw.Elapsed.TotalSeconds, 1); R = $r }
}
# Timing tests append their numbers here, so a passing run shows them too.
if ($Perf) { $env:MXC_PERF_REPORT = Join-Path ([IO.Path]::GetTempPath()) "psmcx-perf-$([guid]::NewGuid().ToString('n')).txt" }
$results = @($files.FullName | ForEach-Object -Parallel $run -ThrottleLimit ($Perf ? 1 : $Throttle))
foreach ($x in $results | Sort-Object File) {
    '{0,-8} {1,6}s  +{2} -{3} ~{4}  {5}' -f $x.R.Result, $x.Seconds, $x.R.Passed, $x.R.Failed, $x.R.Skipped, $x.File
    $x.R.Failures | ForEach-Object { "  FAIL $_" }
    $x.R.SkippedNames | Where-Object { $_ } | ForEach-Object { "  SKIP $_" }
}
if ($Perf -and (Test-Path $env:MXC_PERF_REPORT)) { Get-Content $env:MXC_PERF_REPORT | ForEach-Object { "  PERF $_" }; Remove-Item $env:MXC_PERF_REPORT }
$sum = { param($p) ($results | ForEach-Object { $_.R.$p } | Measure-Object -Sum).Sum }
"$($IsWindows ? "Windows" : $IsMacOS ? "macOS" : "Linux"): files $($results.Count)/$($files.Count)  Passed $(& $sum Passed)  Failed $(& $sum Failed)  Skipped $(& $sum Skipped)"
exit (($results.Count -eq $files.Count -and -not ($results | Where-Object { $_.R.Result -ne 'Passed' })) ? 0 : 1)
