function New-Widget([string] $Name = 'w') { New-Object PSObject -Property @{ Name = $Name } | Add-Member -TypeName Widget -PassThru }
function Get-Widget { param([int] $Count = 1) for ($i = 1; $i -le $Count; $i++) { New-Widget "w$i" } }
function Get-Other { New-Object PSObject -Property @{ Name = 'other' } }
# Whether the object it wrote was changed by sending it.
function Test-Untouched { $w = New-Widget; $w; $w; "members: $(@($w.PSObject.Properties).Count)" }
function Get-Title($Widget) { "<$($Widget.Name)>" }
function Send-Back { param([Parameter(ValueFromPipeline)] $InputObject) process { $InputObject } }
function Get-Secret { 'secret' }
Export-ModuleMember Get-Widget, Get-Other, Test-Untouched, Get-Title, Send-Back
