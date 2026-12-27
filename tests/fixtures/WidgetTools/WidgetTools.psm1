function Measure-Widget {
    [CmdletBinding()] param([Parameter(Mandatory, ValueFromPipeline)] $InputObject)
    begin { $total = 0 } process { $total += $InputObject.Size } end { [pscustomobject]@{ TotalSize = $total; ProcessId = $PID } }
}
# Calls the required module from inside this one.
function Get-WidgetSize { [CmdletBinding()] param([string] $Name) (Get-Widget -Name $Name).Size }
