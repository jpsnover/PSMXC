# Objects that only their module can use: a method, a private field and an open stream do not survive a copy.
class Handle {
    [string] $Name; [object] $Inner; hidden [int] $Used
    Handle([string] $n) { $this.Name = $n; $this.Inner = @{ a = 1; list = 1, 2 } }
    [string] Use() { $this.Used++; return "$($this.Name) used $($this.Used)" }
}
function Get-Handle([string[]] $Name = 'h') { foreach ($n in $Name) { [Handle]::new($n) } }
function Use-Handle { [CmdletBinding()] param([Parameter(ValueFromPipeline)] $InputObject, [object[]] $More) process { foreach ($h in @($InputObject) + $More) { if ($null -ne $h) { if ($h -is [Handle]) { $h.Use() } else { "copy $($h.Name)" } } } } }
function Use-Typed { [CmdletBinding()] param([Parameter(ValueFromPipeline)] [Handle] $InputObject) process { $InputObject.Use() } }
function Get-Stream { , [IO.MemoryStream]::new([byte[]](1, 2, 3)) }
function Read-Stream { [CmdletBinding()] param([Parameter(ValueFromPipeline)] $InputObject) process { if ($InputObject -is [IO.Stream]) { $InputObject.ReadByte() } else { 'copy' } } }
function Get-Table { $script:table = @{ a = 1 }; , $script:table }
function Test-Table($Table) { [object]::ReferenceEquals(($Table -is [psobject] ? $Table.PSObject.BaseObject : $Table), $script:table) }
function Get-Bag { [pscustomobject]@{ Name = 'bag' } }
function Get-Many([int] $Count) { for ($i = 0; $i -lt $Count; $i++) { [pscustomobject]@{ N = $i } } }
function Get-Bad { $inner = [pscustomobject]@{ Name = "half" }; $inner.PSObject.TypeNames.Insert(0, "System.Diagnostics.Process"); Get-Handle before; [pscustomobject]@{ Name = "half"; Inner = $inner } }
function Get-Mixed { 'text'; 5; $null; Get-Handle mixed; Write-Warning w; Get-Handle second }
function Wait-Handle { Get-Handle waiting; while ($true) { } }
function Get-Convertible { $o = [pscustomobject]@{ Value = 'x' }; $o.PSObject.TypeNames.Insert(0, 'MxcTestTarget'); $o; [ipaddress]'10.0.0.1'; [version]'1.2'; @{ k = 'v' } }
function Get-Kind { [CmdletBinding()] param([Parameter(ValueFromPipeline)] $InputObject) process { $InputObject.GetType().Name } }
Export-ModuleMember -Function *
