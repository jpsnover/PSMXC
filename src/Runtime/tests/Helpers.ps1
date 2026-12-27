# Dot-sourced by Runtime's test files. Everything here runs against real MXC containers.
. "$PSScriptRoot/CollectAudit.ps1"
$launcher = [Microsoft.PowerShell.Mxc.MxcServices]::Get[Microsoft.PowerShell.Mxc.IMxcLauncher]()
$remoting = [Microsoft.PowerShell.Mxc.MxcServices]::Get[Microsoft.PowerShell.Mxc.IMxcRemotingService]()
$pwsh = Join-Path $PSHOME ($IsWindows ? 'pwsh.exe' : 'pwsh')

function New-Work([string] $Name = 'work') {
    # Not under /tmp's root: bubblewrap gives the container its own /tmp and binds only what the policy names.
    (New-Item -ItemType Directory (Join-Path $TestDrive "$Name-$([guid]::NewGuid().ToString('n').Substring(0, 6))")).FullName
}
function New-TestPolicy([string] $Work, [string] $Name = 'Test') {
    $p = [Microsoft.PowerShell.Mxc.MxcPolicy]@{ Name = $Name; UiDisable = $false }
    $p.ReadOnlyPaths.Add($PSHOME); $p.ReadWritePaths.Add($Work)
    $p
}
function New-Request($Policy, [string] $CommandLine, [string] $Work, [int] $Timeout = 0, [hashtable] $Set = @{}) {
    $e = [Collections.Generic.Dictionary[string, string]]::new()
    if ($IsWindows) { $e.SYSTEMROOT = $env:SystemRoot; $e.LOCALAPPDATA = $env:LOCALAPPDATA; $e.TEMP = $e.TMP = $Work }
    else { $e.PATH = '/usr/bin:/bin'; $e.HOME = $Work; $e.TMPDIR = $Work }
    $r = [Microsoft.PowerShell.Mxc.MxcLaunchRequest]::new($Policy, [Microsoft.PowerShell.Mxc.MxcProcessSpec]::new($CommandLine, $Work, $e, $Timeout))
    foreach ($k in $Set.Keys) { [Microsoft.PowerShell.Mxc.MxcLaunchRequest].GetProperty($k).SetValue($r, $Set[$k]) }
    $r
}
function New-ScriptRequest($Policy, [string] $Work, [string] $Script, [int] $Timeout = 60000, [hashtable] $Set = @{}) {
    $file = Join-Path $Work "$([guid]::NewGuid().ToString('n')).ps1"; Set-Content $file $Script
    New-Request $Policy "`"$pwsh`" -NoProfile -NonInteractive -File `"$file`"" $Work $Timeout $Set
}
function New-ServerRequest($Policy, [string] $Work, [hashtable] $Set = @{}) { New-Request $Policy "`"$pwsh`" -NoProfile -NoLogo -s" $Work 0 $Set }
# The MxcException behind whatever PowerShell wrapped it in.
function Get-MxcError([scriptblock] $MxcErrorAction) { # Not $Script: the block would see this parameter instead of its own variable.
    try { $null = & $MxcErrorAction } catch {
        for ($e = $_.Exception; $e; $e = $e.InnerException) { if ($e -is [Microsoft.PowerShell.Mxc.MxcException]) { return $e } }
        throw
    }
    throw 'No error was thrown.'
}
function Test-Process([int] $Id) { [bool](Get-Process -Id $Id -ErrorAction Ignore | Where-Object { -not $_.HasExited }) }
function Wait-Gone([int] $Id, [int] $Seconds = 10) {
    for ($i = 0; $i -lt $Seconds * 20 -and (Test-Process $Id); $i++) { Start-Sleep -Milliseconds 50 }
    -not (Test-Process $Id)
}
$sessions = [Microsoft.PowerShell.Mxc.MxcServices]::Get[Microsoft.PowerShell.Mxc.IMxcSessionService]()
$Gadgets = Join-Path $PSScriptRoot Modules Gadgets Gadgets.psd1
function New-SessionPolicy([string] $Name = 'Test') {
    # The tests' own folder is not granted, and only the state tests want to hear about it.
    $p = New-TestPolicy (New-Work) $Name; $p.Sidecar.OnUngrantedLocation = 'Ignore'
    $p.ReadOnlyPaths.Add((Join-Path $PSScriptRoot Modules)); $p.ReadOnlyPaths.Add((Join-Path (Split-Path $env:MXC_TEST_MODULE) container))
    $p
}
function New-TestSession([hashtable] $Set = @{}, [string] $Name = 'Test', [string[]] $Module = $Gadgets) {
    $o = [Microsoft.PowerShell.Mxc.MxcSessionOptions]::new(); $o.Dedicated = $true
    foreach ($k in $Set.Keys) { $o.$k = $Set[$k] }
    $s = $sessions.GetOrCreate((New-SessionPolicy $Name), $o)
    foreach ($m in $Module) { $s.AddModule($m) }
    $s
}
function New-Stage([string] $Command, [Collections.IDictionary] $Parameters = @{}, [string] $Module = 'Gadgets') {
    $p = [Collections.Generic.List[Microsoft.PowerShell.Mxc.MxcParameter]]::new()
    foreach ($k in $Parameters.Keys) { $p.Add([Microsoft.PowerShell.Mxc.MxcParameter]::new($k, $Parameters[$k])) }
    [Microsoft.PowerShell.Mxc.MxcStage]::new($Command, $p, $(if ($Module) { $Module } else { [NullString]::Value }))
}
function Start-Stage($Session, $Stage, [switch] $ExpectsInput, $TestHost, [string] $Label) {
    $c = [Microsoft.PowerShell.Mxc.MxcInvocationContext]@{ SessionState = $ExecutionContext.SessionState; ExpectsInput = [bool]$ExpectsInput; Host = $TestHost; ModuleName = $Label }
    , $Session.Invoke([Microsoft.PowerShell.Mxc.MxcStage[]]@($Stage), $c)
}
# Every record up to and including Completed, running host calls on the way.
function Read-All($Invocation, [int] $Seconds = 40) {
    $end = [DateTime]::Now.AddSeconds($Seconds); $r = $null
    while ([DateTime]::Now -lt $end) {
        if (-not $Invocation.TryRead([ref] $r, 200)) { continue }
        if ($r.Kind -eq 'HostCall') { $r.Data.Invoke(); continue }
        $r
        if ($r.Kind -eq 'Completed') { return }
    }
    throw "Not completed within $Seconds seconds."
}
function Invoke-Stage($Session, $Stage, [object[]] $In, $TestHost) {
    $i = Start-Stage $Session $Stage -ExpectsInput:($PSBoundParameters.ContainsKey('In')) -TestHost $TestHost
    if ($PSBoundParameters.ContainsKey('In')) { foreach ($x in $In) { $i.WriteInput($x) }; $i.CompleteInput() }
    try { Read-All $i } finally { $script:lastExit = $i.LastExitCode; $i.Dispose() }
}
# Output only; a failure is thrown.
function Get-Output($Session, $Stage, [object[]] $In) {
    $records = @(if ($PSBoundParameters.ContainsKey('In')) { Invoke-Stage $Session $Stage -In $In } else { Invoke-Stage $Session $Stage })
    if ($records[-1].Data) { throw $records[-1].Data }
    foreach ($r in $records) { if ($r.Kind -eq 'Output') { , $r.Data } }
}
