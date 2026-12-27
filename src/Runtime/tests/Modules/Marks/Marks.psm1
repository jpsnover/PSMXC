# Commands whose inputs cause nothing, one thing or many.
function Write-Times { [CmdletBinding()] param([Parameter(ValueFromPipeline)] [AllowNull()] $Value) process { for ($i = 0; $i -lt $Value; $i++) { "$Value.$i" } } end { 'end' } }
function Write-Kinds { [CmdletBinding()] param([Parameter(ValueFromPipeline)] $Value) process { Write-Warning "w$Value"; Write-Error "e$Value"; Write-Host "h$Value"; "o$Value"; $null = New-Event -SourceIdentifier "Marks.$Value" } }
function Select-Two { [CmdletBinding()] param([Parameter(ValueFromPipeline)] $Value) begin { $n = 0 } process { $Value; if (++$n -eq 2) { throw 'enough' } } }
function Get-Slow([int] $Count, [int] $Milliseconds) { for ($i = 0; $i -lt $Count; $i++) { $i; Start-Sleep -Milliseconds $Milliseconds } }
