# Ways to fail, or not. The tests also import this in process, to compare.
function New-Record { [Management.Automation.ErrorRecord]::new([Exception]::new('own'), 'Own', 0, $null) }
function Write-Own { [CmdletBinding()] param([Parameter(ValueFromPipeline)] $InputObject) process { $PSCmdlet.WriteError((New-Record)); 1 } }
function Write-OwnInBegin { [CmdletBinding()] param() begin { $PSCmdlet.WriteError((New-Record)) } process { 1..5 } }
function Write-OwnInEnd { [CmdletBinding()] param([Parameter(ValueFromPipeline)] $InputObject) end { $PSCmdlet.WriteError((New-Record)) } }
function Write-OwnIgnored { [CmdletBinding()] param() $ErrorActionPreference = 'Ignore'; $PSCmdlet.WriteError((New-Record)) }
function Write-Other { [CmdletBinding()] param() Write-Error 'other'; 1 }
function Write-Simple { Write-Error 'simple'; 1 }
function Get-Missing { [CmdletBinding()] param() Get-Item /no/such/item; 1 }
function Get-Fine { [CmdletBinding()] param([Parameter(ValueFromPipeline)] $InputObject) begin { 1..5 } }
function Get-Caught { [CmdletBinding()] param() try { throw 'x' } catch { }; 1 }
function Get-Number { [CmdletBinding()] param([Parameter(ValueFromPipeline)] [int] $Number) process { $Number } }
function Stop-Statement { [CmdletBinding()] param() $PSCmdlet.ThrowTerminatingError((New-Record)) }
function Invoke-Native { if ($IsWindows) { cmd /c exit 3 } else { sh -c 'exit 3' } }
function Write-Text { 'a', 'b' }
