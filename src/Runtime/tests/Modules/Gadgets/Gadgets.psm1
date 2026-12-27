$script:LoadMode = "$($ExecutionContext.SessionState.LanguageMode)"
$script:LoadCall = try { [IO.Path]::GetTempPath(); 'ran' } catch { 'blocked' }
$script:Count = 0
function Get-LoadInfo { New-Object PSObject -Property @{ LoadMode = $script:LoadMode; LoadCall = "$script:LoadCall"; Mode = "$($ExecutionContext.SessionState.LanguageMode)"; Id = $PID; Machine = [string]$PWD } }
<#
.SYNOPSIS
Gets a gadget.
.DESCRIPTION
Longer text.
.PARAMETER Name
The name.
.EXAMPLE
Get-Gadget -Name a
Gets a.
#>
function Get-Gadget {
    [CmdletBinding(DefaultParameterSetName = 'ByName', SupportsShouldProcess, ConfirmImpact = 'Low')] [Alias('gg')] [OutputType('Gadget')]
    param(
        [Parameter(Mandatory, Position = 0, ValueFromPipeline, ParameterSetName = 'ByName')] [ValidateSet('a', 'b', 'c')] [string[]] $Name,
        [Parameter(ParameterSetName = 'ById', ValueFromPipelineByPropertyName)] [Alias('Key')] [int] $Id,
        [IO.FileInfo] $Source, [DayOfWeek] $Day, [switch] $Fast,
        [ArgumentCompleter({ param($c, $p, $w, $a, $b) "one$($b.Id)", 'two', 'three' | Where-Object { $_ -like "$w*" } })] [string] $Kind)
    process { foreach ($n in $Name) { [pscustomobject]@{ PSTypeName = 'Gadget'; Name = $n; Id = $Id } } }
}
function Get-Simple { $args.Count }
function Get-Dynamic {
    [CmdletBinding()] param([string] $Mode, [object] $Thing)
    dynamicparam {
        if ($Mode -eq 'slow') { Start-Sleep 60 }
        if ($Mode -eq 'extra') {
            $d = [Management.Automation.RuntimeDefinedParameterDictionary]::new()
            $a = [Collections.ObjectModel.Collection[Attribute]]::new(); $a.Add([Parameter]@{ Mandatory = $true })
            $d.Add('Extra', [Management.Automation.RuntimeDefinedParameter]::new('Extra', [int], $a)); $d
        }
    }
    end { "$Mode $($PSBoundParameters.Extra)" }
}
function Add-Count { $script:Count++; $script:Count }
function Use-Item { [CmdletBinding()] param([Parameter(ValueFromPipeline)] $InputObject, [string] $Tag = 'i') begin { "${Tag}:begin" } process { "${Tag}:$InputObject" } end { "${Tag}:end" } }
function Write-Many { param([int] $Count, [string] $Tag = 'm') for ($i = 1; $i -le $Count; $i++) { "$Tag$i" } }
function Use-Many { [CmdletBinding()] param([Parameter(ValueFromPipeline)] $InputObject, [int] $Count) process { for ($i = 1; $i -le $Count; $i++) { "$InputObject.$i" } } }
function Write-Streams {
    [CmdletBinding()] param([Parameter(ValueFromPipeline)] $InputObject, [string] $Tag = 's')
    process {
        "$Tag out"; Write-Error "$Tag error" -ErrorId Oops -TargetObject 42; Write-Warning "$Tag warning"; Write-Verbose "$Tag verbose" -Verbose; Write-Debug "$Tag debug" -Debug
        Write-Information ([pscustomobject]@{ Tag = $Tag }) -Tags x, y; Write-Host "$Tag host" -ForegroundColor Red -NoNewline
        Write-Progress -Activity "$Tag activity" -Status st -PercentComplete 50; "$Tag last"
    }
}
function Stop-Hard { throw 'thrown' }
function Stop-Statement { [CmdletBinding()] param() $PSCmdlet.ThrowTerminatingError([Management.Automation.ErrorRecord]::new([InvalidOperationException]::new('ended'), 'Ended', 'InvalidOperation', 'target')) }
function Stop-Preference { Get-Item ./does-not-exist -ErrorAction Stop }
function Stop-Exit { exit 7 }
function Test-Catch { [CmdletBinding()] param([Parameter(ValueFromPipeline)] $InputObject) begin { $r = 'clean' } process { try { "item $InputObject"; 'after' } catch { $r = "caught $_" } } end { $r } }
function Get-Endless { [CmdletBinding()] param() try { $i = 0; while ($true) { $i++; $i } } finally { $script:Cleaned = $true } }
function Get-Cleaned { [bool]$script:Cleaned }
function Wait-Long { [CmdletBinding()] param([int] $Seconds = 100) Start-Sleep $Seconds; 'done' }
function Wait-Forever { [Threading.Thread]::Sleep(-1) }
function Read-Name { param([string] $Prompt = 'name') "got $(Read-Host $Prompt)" }
function Read-Each { [CmdletBinding()] param([Parameter(ValueFromPipeline)] $InputObject) process { "$InputObject=$($Host.UI.ReadLine())" } }
function Invoke-Block { param([scriptblock] $Block, $Argument) $secret = 'module local'; & $Block $Argument }
function Get-TypeOf { param($Value) if ($null -eq $Value) { 'null' } else { ($Value -is [scriptblock]) ? 'SCRIPT' : $Value.PSObject.TypeNames[0] } }
function Test-Variable([string] $Name) { [bool](Get-Variable $Name -ErrorAction Ignore); [bool](Get-Variable $Name -Scope Global -ErrorAction Ignore) }
function Get-Fake([string] $Text) { [pscustomobject]@{ PSTypeName = 'Microsoft.PowerShell.Mxc.MxcScriptBlock'; Text = $Text; Variables = @{} } }
function Get-Mutable { $l = [Collections.ArrayList]@(1); , $l; $null = $l.Add(2); , $l }
function Get-Scripted { [pscustomobject]@{ Name = 'x' } | Add-Member -PassThru ScriptProperty Calc { "$($this.Name)$script:LoadCall" } }
function Get-Native { if ($IsWindows) { & "$env:SYSTEMROOT/System32/cmd.exe" /c 'exit 5' } else { & /bin/sh -c 'exit 5' } }
function Get-Secret([securestring] $Value) { [pscredential]::new('u', $Value).GetNetworkCredential().Password }
function Stop-Server { [Environment]::Exit(4) }
function Get-Null { $null; 1; , @(1, 2) }
function Test-Read([string] $Path) { Get-Content -LiteralPath $Path }
