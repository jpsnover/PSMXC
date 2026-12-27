# Commands that are paused in the middle, and one that says what it can see each time it is given something.
Import-Module "$PSScriptRoot/Inner.psm1"
$own = 'module'
function Get-Private { "private $own" }
function Write-Paused([int] $Count = 2500, [string] $Leak = 'leaked') { foreach ($i in 1..$Count) { $i } }
function Read-Paused([string] $Leak = 'leaked') { "got $(Read-Host x)" }
function Write-Inner([string] $Leak = 'leaked') { Write-InnerPaused }
function Test-Sight {
    [CmdletBinding()] param([Parameter(ValueFromPipeline)] $InputObject)
    begin { $mine = 'mine'; $seen = "[$_]" + (('_', 'args', 'input', 'LASTEXITCODE', 'ErrorActionPreference' | ForEach-Object { $v = Get-Variable $_ -ErrorAction Ignore; if ($v) { "$($v.Name):$($v.Value)" } }) -join ',') }
    process { "$InputObject|begin=$seen|leak=$Leak$InnerLeak|$mine|$(Get-Private)|$(Get-InnerValue)|$((Get-Date -Date '2020-01-01').Year)|$((Get-Module Scopes).Name)" }
}
function Set-Own($Value) { $script:own = $Value }
Export-ModuleMember -Function Write-Paused, Read-Paused, Write-Inner, Test-Sight, Set-Own
