# Compares pipelines with the real module run in process. Dot-sourced after Import-TestProxy; $s is the session.
$null = Import-Module $WidgetsPath -Prefix Real -PassThru -Scope Global
function Outer { [CmdletBinding()] param([scriptblock] $Do) & $Do }
# -Status is what the test double says about $?; a real container decides for itself.
function Get-Status([string] $Text, [string] $PSMxcFusionPreference = 'None', [string] $Status = 'Real') {
    if ($s.GetType().Name -eq 'TestSession') { $s.Reset(); $s.Status = $Status }
    $Error.Clear(); $own = $null
    $stream = @(. { try { . ([scriptblock]::Create($Text)) } catch { "caught $_" } } 2>&1)
    "$stream / $(($Error | ForEach-Object { "$_" }) -join ',')"
}
function Get-Reference([string] $Text) { Get-Status ($Text -replace '-(Widget\w*)', '-Real$1') }
# Long enough for a container to answer. Thread.Sleep takes up to 16 ms on Windows.
function Wait-Host { $w = [Diagnostics.Stopwatch]::StartNew(); while ($w.Elapsed.TotalMilliseconds -lt 4) { } }
