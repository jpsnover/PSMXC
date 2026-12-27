# One command for each row of the specification's table of emulated behaviours.
class Local { [int] $Size = 3; [string] Tell() { return 'told' } }
$null = New-PSDrive -Name Inside -PSProvider FileSystem -Root $PSScriptRoot -Scope Global
function Write-Streams { [CmdletBinding()] param() 'out'; Write-Error 'err' -ErrorId Mine; Write-Warning 'warn'; Write-Verbose 'verb'; Write-Debug 'dbg'; Write-Information 'info' -Tags t }
function Write-Steps { [CmdletBinding()] param() 1..3 | ForEach-Object { Write-Progress Work "step $_" -PercentComplete ($_ * 30); $_ }; Write-Progress Work -Completed }
function Remove-Thing { [CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'High')] param([Parameter(ValueFromPipeline)] $Name) process { if ($PSCmdlet.ShouldProcess($Name, 'Remove')) { "removed $Name" } else { "kept $Name" } } }
function Test-Continue { [CmdletBinding()] param() "continue $($PSCmdlet.ShouldContinue('Really?', 'Sure'))" }
function Read-Something { [CmdletBinding()] param() "read $(Read-Host 'Name')" }
function Get-Login { [CmdletBinding()] param() "login $((Get-Credential -Message 'Log in' -UserName someone).UserName)" }
function Get-Endless { [CmdletBinding()] param([string] $Mark) try { for ($i = 1; $true; $i++) { $i; Start-Sleep -Milliseconds 5 } } finally { Set-Content $Mark ended } }
function Get-Numbers { [CmdletBinding()] param([int] $Count = 3) 1..$Count }
function Add-One { [CmdletBinding()] param([Parameter(ValueFromPipeline)] [int] $Value) process { $Value + 1 } }
function Stop-Here { [CmdletBinding()] param([switch] $Statement) 'before'; if ($Statement) { $PSCmdlet.ThrowTerminatingError([Management.Automation.ErrorRecord]::new([InvalidOperationException]::new('ended'), 'MyId', 'InvalidOperation', 5)) }; throw 'thrown' }
function Write-Failure { [CmdletBinding()] param() $PSCmdlet.WriteError([Management.Automation.ErrorRecord]::new([Exception]::new('failed'), 'F', 'NotSpecified', $null)); 1 }
function Set-Exit { [CmdletBinding()] param([int] $Code) $global:LASTEXITCODE = $Code }
function Use-Block { [CmdletBinding()] param([scriptblock] $Block) & $Block 5 }
function New-Thing { [CmdletBinding()] param() $o = [pscustomobject]@{ PSTypeName = 'Emulated.Thing'; Name = 'one'; Child = [pscustomobject]@{ A = 1 } }; $o | Add-Member ScriptMethod Tell { "live $($this.Name)" }; $o }
function Use-Thing { [CmdletBinding()] param([Parameter(ValueFromPipeline)] $Thing) process { $Thing.Tell() } }
function Send-Event { [CmdletBinding()] param() $null = New-Event -SourceIdentifier Emulated.Event -Sender me -MessageData data -EventArguments 1, 2; 'sent' }
function Get-Dynamic { [CmdletBinding()] param([string] $Mode) dynamicparam { if ($Mode -eq 'extra') { $d = [Management.Automation.RuntimeDefinedParameterDictionary]::new(); $a = [Collections.ObjectModel.Collection[Attribute]]::new(); $a.Add([Parameter]@{}); $d.Add('Extra', [Management.Automation.RuntimeDefinedParameter]::new('Extra', [int], $a)); $d } } end { "$Mode $($PSBoundParameters.Extra)" } }
function Get-Shared { [CmdletBinding()] param() "$global:EmulatedShared|$global:EmulatedOther" }
function Get-Drives { [CmdletBinding()] param() (Get-PSDrive -PSProvider FileSystem).Name }
function Get-Class { [CmdletBinding()] param() [Local]::new() }
