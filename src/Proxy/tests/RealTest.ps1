# Dot-sourced by the *.Container.Tests.ps1 files: nothing here is a double. The policy, the session and the container are
# the shipped ones, and the modules are the shared fixtures or small ones written on the spot.
Import-Module (Join-Path $PSScriptRoot ../../../tests/helpers/MxcTest.psm1)
. $PSScriptRoot/../../Runtime/tests/CollectAudit.ps1   # imports the module, and keeps audit records off the system log
$script:root = (New-Item -ItemType Directory (Join-Path ([IO.Path]::GetTempPath()) "mxcproof-$([guid]::NewGuid().ToString('n').Substring(0, 8))")).FullName
$script:modules = (New-Item -ItemType Directory (Join-Path $root modules)).FullName
$script:work = (New-Item -ItemType Directory (Join-Path $root work)).FullName
$script:service = [Microsoft.PowerShell.Mxc.MxcServices]::Get[Microsoft.PowerShell.Mxc.IMxcSessionService]()
# The proxy cache follows these, so no test touches the user's own.
$script:oldEnvironment = @{ LOCALAPPDATA = $env:LOCALAPPDATA; XDG_CACHE_HOME = $env:XDG_CACHE_HOME; PSModulePath = $env:PSModulePath }
if ($IsWindows) { $env:LOCALAPPDATA = Join-Path $root cache } else { $env:XDG_CACHE_HOME = Join-Path $root cache }
Push-Location $work

function New-RealPolicy([string] $Name = 'Proof', [string[]] $ReadOnly = @()) {
    New-MxcPolicy -Name $Name -ForPowerShell | Add-MxcFileRule -ReadOnly (@($modules, (Join-Path (Split-Path $env:MXC_TEST_MODULE) container)) + $ReadOnly) -ReadWrite $work
}
function New-RealModule([string] $Name, [string] $Body, [string[]] $Functions, [string] $Manifest = '') {
    $d = (New-Item -ItemType Directory (Join-Path $modules $Name) -Force).FullName
    Set-Content (Join-Path $d "$Name.psm1") $Body
    Set-Content (Join-Path $d "$Name.psd1") "@{ RootModule = '$Name.psm1'; ModuleVersion = '1.0.0'; GUID = '$([guid]::NewGuid())'; FunctionsToExport = '$($Functions -join "', '")'; CmdletsToExport = @(); AliasesToExport = @(); VariablesToExport = @(); $Manifest }"
    $d
}
# The MxcException behind whatever PowerShell wrapped it in.
function Get-RealError([scriptblock] $RealErrorAction) {
    try { $null = & $RealErrorAction } catch { for ($e = $_.Exception; $e; $e = $e.InnerException) { if ($e -is [Microsoft.PowerShell.Mxc.MxcException]) { return $e } }; throw }
    throw 'No error was thrown.'
}
function Test-RealProcess([int] $Id) { [bool](Get-Process -Id $Id -ErrorAction Ignore | Where-Object { -not $_.HasExited }) }
function Remove-RealRoot {
    foreach ($s in @($service.Sessions)) { $s.Dispose() }
    Pop-Location
    foreach ($k in $oldEnvironment.Keys) { [Environment]::SetEnvironmentVariable($k, $oldEnvironment[$k]) }
    Remove-Item $root -Recurse -Force -ErrorAction Ignore
}
