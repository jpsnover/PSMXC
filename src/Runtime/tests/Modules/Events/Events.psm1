$null = New-Event -SourceIdentifier Mxc.Loaded -MessageData 'at import'
function Send-Event([string] $Id = 'Mxc.Test', $Sender, $Data, [object[]] $Arguments, [int] $Count = 1) { for ($i = 0; $i -lt $Count; $i++) { $null = New-Event -SourceIdentifier $Id -Sender $Sender -MessageData $Data -EventArguments $Arguments } }
function Send-Between { 1; $null = New-Event -SourceIdentifier Mxc.Between -MessageData first; 2; Write-Warning w; $null = New-Event -SourceIdentifier Mxc.Between -MessageData second; 3 }
function Send-AndFail { $null = New-Event -SourceIdentifier Mxc.Failed; throw 'failed' }
# Raised by a timer on another thread, with nobody handling it.
function Start-Timer([int] $Milliseconds = 200) { $script:timer = [Timers.Timer]::new($Milliseconds); $timer.AutoReset = $false; $null = Register-ObjectEvent $timer Elapsed -SourceIdentifier Mxc.Timer; $timer.Start() }
function Wait-Timer { Start-Sleep -Milliseconds 800; 'waited' }
function Use-OwnHandler { $null = Register-EngineEvent -SourceIdentifier Mxc.Own -Action { $global:handled = $Event.MessageData }; $null = New-Event -SourceIdentifier Mxc.Own -MessageData mine; Start-Sleep -Milliseconds 100; "handled $global:handled" }
function Send-Odd { $o = [pscustomobject]@{ A = 1 }; $o.PSObject.TypeNames.Insert(0, 'System.Diagnostics.Process'); $d = 'end'; 1..60 | ForEach-Object { $d = @{ next = $d } }
    $null = New-Event -SourceIdentifier Mxc.Odd -MessageData @{ inner = $o }; $null = New-Event -SourceIdentifier Mxc.Deep -MessageData $d; 'after' }
function Get-One { 1 }
function Wait-Own { $null = New-Event -SourceIdentifier Mxc.Waited -MessageData own; $e = Wait-Event -SourceIdentifier Mxc.Waited -Timeout 5; $e | Remove-Event; "waited for $($e.MessageData)" }
function Wait-Told { $null = New-Event -SourceIdentifier Mxc.Told -MessageData own; Write-Warning 'sent by now'; "waited for $((Wait-Event -SourceIdentifier Mxc.Told -Timeout 5).MessageData)" }
# Asks through the engine's own confirmation, not the host's methods.
function Remove-Thing { [CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'High')] param([Parameter(ValueFromPipeline)] $Name) process { if ($PSCmdlet.ShouldProcess($Name, 'Remove')) { "removed $Name" } else { "kept $Name" } } }
function Test-Continue { [CmdletBinding()] param() "continue $($PSCmdlet.ShouldContinue('Really?', 'Sure'))" }
function Read-Something([switch] $Secret) { if ($Secret) { (Read-Host 'Secret' -AsSecureString).GetType().Name } else { "read $(Read-Host 'Name')" } }
function Get-Login { "login $((Get-Credential -Message 'Log in' -UserName someone).UserName)" }
function Test-Mandatory { [CmdletBinding()] param([Parameter(Mandatory)] $Needed) "got $Needed" }
function Write-Steps { 1..3 | ForEach-Object { Write-Progress Work "step $_" -Id 7 -ParentId 2 -PercentComplete ($_ * 30) -SecondsRemaining 9; $_ }; Write-Progress Work -Id 7 -Completed }
