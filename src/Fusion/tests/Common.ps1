# Loads the staged module, the test double, and proxies for tests/Widgets bound to a double.
$ErrorActionPreference = 'Stop'
# Imports the module, and keeps the record of every container start in $auditRecords instead of this computer's log. That
# holds for the whole process, so also for the runspaces and thread jobs that tests start.
. "$PSScriptRoot/../../Runtime/tests/CollectAudit.ps1"
$stage = Split-Path $env:MXC_TEST_MODULE
if (-not ('TestSession' -as [type])) {
    $references = @(Get-ChildItem "$PSHOME/ref/*.dll").FullName + [psobject].Assembly.Location + [Microsoft.PowerShell.ExecutionPolicy].Assembly.Location
    Add-Type -Path "$PSScriptRoot/TestSession.cs" -IgnoreWarnings -WarningAction SilentlyContinue -ReferencedAssemblies @($references + "$stage/Microsoft.PowerShell.Mxc.Contracts.dll")
}
$ErrorActionPreference = 'Continue'
$WidgetsPath = Join-Path $PSScriptRoot Widgets Widgets.psd1

# What Proxy generates, from the template in the spec. -NoFusion names commands marked with it.
function Import-TestProxy {
    param([Microsoft.PowerShell.Mxc.IMxcSession] $Session, [string] $Module = 'Widgets', [string[]] $NoFusion = @(), [switch] $Unbound, [string] $Prefix)
    $real = Import-Module $WidgetsPath -PassThru -Scope Local -Force -Prefix Real
    $functions = foreach ($c in $real.ExportedFunctions.Values | Where-Object CmdletBinding) {
        $name = $c.Name -replace '-Real', '-'
        $meta = [Management.Automation.CommandMetadata]::new($c)
        $params = [Management.Automation.ProxyCommand]::GetParamBlock($meta)
        if ($name -eq 'Resolve-Widget') { $params = $params -replace '\$\{?Marked', '[Microsoft.PowerShell.Mxc.MxcPath()]$0' }
        $flag = $name -in $NoFusion ? ', NoFusion = $true' : ''
        @"
function $($name -replace '-', "-$Prefix") {
    $([Management.Automation.ProxyCommand]::GetCmdletBindingAttribute($meta))
    [Microsoft.PowerShell.Mxc.MxcProxy(Module = 'Widgets', Command = '$name'$flag)]
    param($params)
    begin { `$mxc = [Microsoft.PowerShell.Mxc.MxcProxyInvoker]::Begin(`$PSCmdlet, `$PSBoundParameters) }
    process { `$mxc.Process(`$_) }
    end { `$mxc.End() }
    clean { `$mxc.Dispose() }
}
"@
    }
    Remove-Module $real -Force
    $dir = New-Item -ItemType Directory (Join-Path $TestDrive ([guid]::NewGuid().ToString('n')) $Module)
    Set-Content (Join-Path $dir "$Module.psm1") ($functions -join "`n")
    $proxy = Import-Module (Join-Path $dir "$Module.psm1") -PassThru -Scope Global -Force -DisableNameChecking
    if (-not $Unbound) { [Microsoft.PowerShell.Mxc.MxcProxyModules]::Bind($proxy, [Microsoft.PowerShell.Mxc.MxcProxyBinding]::new($Session, $Module, $WidgetsPath)) }
    $proxy
}

# A session in a real container that may read the Widgets module. $Work is a folder it may also write to.
function New-RealSession([string] $LanguageMode = 'FullLanguage', [string] $Name = 'Real') {
    $script:Work = (New-Item -ItemType Directory (Join-Path $TestDrive "work-$([guid]::NewGuid().ToString('n').Substring(0, 6))")).FullName
    $p = [Microsoft.PowerShell.Mxc.MxcPolicy]@{ Name = $Name; UiDisable = $false }
    $p.ReadWritePaths.Add($Work)
    foreach ($d in $PSHOME, (Split-Path $WidgetsPath), (Join-Path $stage container)) { $p.ReadOnlyPaths.Add($d) }
    $o = [Microsoft.PowerShell.Mxc.MxcSessionOptions]::new(); $o.Dedicated = $true; $o.EndpointLanguageMode = $LanguageMode
    $s = [Microsoft.PowerShell.Mxc.MxcServices]::Get[Microsoft.PowerShell.Mxc.IMxcSessionService]().GetOrCreate($p, $o)
    $s.AddModule($WidgetsPath)
    $s
}

function Get-Length([string] $Path) { (Test-Path $Path) ? (Get-Item $Path).Length : 0 }
# For Watch-Widget, which adds a mark to the file every 20 ms until it is stopped. A stop asks first and interrupts a busy
# command half a second later or more (StopGrace in Runtime), so the marks may go on until then. They must end within
# 3 seconds, before Runtime would end the whole container (StopLimit).
function Assert-Still([string] $Path, [switch] $MayBeEmpty) {
    $length = -1; $w = [Diagnostics.Stopwatch]::StartNew()
    while (($now = Get-Length $Path) -ne $length) {
        $w.Elapsed.TotalSeconds | Should -BeLessThan 3 -Because "the command must have stopped, but it still wrote mark $now"
        $length = $now; Start-Sleep -Milliseconds 700
    }
    if (-not $MayBeEmpty) { $length | Should -BeGreaterThan 0 -Because 'the command must have run' }
}
