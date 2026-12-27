# MOD-13 and D53: which ways of loading a module that must be contained do contain it. The ways that do not are tested too,
# because the help of Import-Module names them: when one of them changes, the help and D53 must follow. Real containers.
BeforeAll {
    Import-Module "$PSScriptRoot/helpers/MxcTest.psm1" -Force
    $collect = Join-Path (Split-Path $PSScriptRoot) src/Runtime/tests/CollectAudit.ps1
    . $collect
    $script:root = (New-Item -ItemType Directory (Join-Path ([IO.Path]::GetTempPath()) "routes-$([guid]::NewGuid().ToString('n').Substring(0,8))")).FullName
    $modules = (New-Item -ItemType Directory (Join-Path $root modules)).FullName
    $work = (New-Item -ItemType Directory (Join-Path $root work)).FullName
    $policy = New-MxcPolicy -Name Routes -ForPowerShell |
        Add-MxcFileRule -ReadOnly $modules, (Join-Path (Split-Path $env:MXC_TEST_MODULE) container) -ReadWrite $work
    # One module for each way, so that none is loaded already. Its functions say where its code was loaded and where it runs.
    foreach ($n in 'Import', 'Requires', 'Using', 'ThreadJob', 'Parallel', 'FullName') {
        $d = (New-Item -ItemType Directory (Join-Path $modules "Route$n")).FullName
        Set-Content "$d/Route$n.psm1" "`$script:at = `$PID`nfunction Get-Route$n { `"`$script:at `$PID`" }"
        Set-Content "$d/Route$n.psd1" "@{ RootModule = 'Route$n.psm1'; ModuleVersion = '1.0.0'; FunctionsToExport = 'Get-Route$n'; CmdletsToExport = @(); AliasesToExport = @(); PrivateData = @{ PSData = @{ Mxc = @{ Policy = 'policy.mxc.json'; Required = `$true } } } }"
        $policy | Export-MxcPolicy "$d/policy.mxc.json"
    }
    Set-Content "$root/requires.ps1" "#requires -Modules RouteRequires`nGet-RouteRequires"
    Set-Content "$root/using.ps1" "using module RouteUsing`nGet-RouteUsing"
    Set-Content "$root/all.ps1" @'
param($collect, $root)
. $collect
if ($IsWindows) { $env:LOCALAPPDATA = "$root/cache" } else { $env:XDG_CACHE_HOME = "$root/cache" }
$env:PSModulePath = "$root/modules" + [IO.Path]::PathSeparator + $env:PSModulePath
Set-Location "$root/work"
$ways = [ordered]@{
    Import    = { Import-Module RouteImport; Get-RouteImport }
    Requires  = { & "$root/requires.ps1" }
    Using     = { & "$root/using.ps1" }
    ThreadJob = { Start-ThreadJob { Import-Module RouteThreadJob; Get-RouteThreadJob } | Receive-Job -Wait -AutoRemoveJob }
    Parallel  = { 1 | ForEach-Object -Parallel { Import-Module RouteParallel; Get-RouteParallel } }
    FullName  = { Microsoft.PowerShell.Core\Import-Module RouteFullName; Get-RouteFullName }
}
foreach ($w in $ways.Keys) {
    $r = try { "$(& $ways[$w] 3>$null)" } catch { "error: $_" }
    "$w=$($r -eq "$PID $PID" ? 'host' : $r -match '^(\d+) \1$' ? 'container' : $r)"
}
foreach ($s in @([Microsoft.PowerShell.Mxc.MxcServices]::Get[Microsoft.PowerShell.Mxc.IMxcSessionService]().Sessions)) { $s.Dispose() }
'@
    $out = @(& (Join-Path $PSHOME ($IsWindows ? 'pwsh.exe' : 'pwsh')) -NoProfile -NonInteractive -File "$root/all.ps1" $collect $root 2>&1)
}
AfterAll { Remove-Item $root -Recurse -Force -ErrorAction Ignore }

Describe 'A module that requires containment' {
    It 'is contained by <_>' -ForEach 'Import', 'Requires' {
        $out | Should -Contain "$_=container" -Because "$out"
    }
    It 'is loaded in the host by <_>, a limit that the help states (D53)' -ForEach 'Using', 'ThreadJob', 'Parallel', 'FullName' {
        $out | Should -Contain "$_=host" -Because "$out"
    }
    It 'has its limits in the help of Import-Module' {
        $text = (& "$PSScriptRoot/help/Proxy.help.ps1").Commands['Import-Module'].Description -join ' '
        foreach ($t in 'using module', 'Start-ThreadJob', 'ForEach-Object -Parallel', 'Microsoft.PowerShell.Core\Import-Module', '#requires -Modules') { $text | Should -BeLike "*$t*" }
    }
}
