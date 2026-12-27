# Defaults and wildcards that comment-based help shows. Two defaults have an effect, which the metadata must not cause.
$script:marks = 0
function Set-DefaultMark { $script:marks++ }
function Get-DefaultMark { $script:marks }
<#
.SYNOPSIS
Has defaults.
.PARAMETER Described
What it is.
.PARAMETER Plain
Only described.
#>
function Get-Default {
    [CmdletBinding()] param([SupportsWildcards()] [string] $Described = 'it''s', $Silent = 5, [SupportsWildcards()] [string] $Pattern, $Plain, $Nothing, $Empty = $null, $Size = 1MB, [switch] $On = $true,
        $List = @(1, 'two'), $Effect = $(Set-DefaultMark; 3), $Text = "x$(Set-DefaultMark)",
        [PSDefaultValue(Help = "The usual")] $SaidText = 1, [PSDefaultValue(Value = 8)] $SaidValue = 2, [PSDefaultValue(Help = "Both", Value = 9)] $SaidBoth, [PSDefaultValue()] $SaidNothing = 4, [PSDefaultValue(Value = '')] $SaidEmpty = 4)
    'done'
}
<#
.SYNOPSIS
Has its parameter before the body.
#>
function Get-Short([int] $Count = 7) { $Count }
function Get-Unhelped { param($A = 1) $A }
