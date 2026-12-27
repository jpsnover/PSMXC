class Part {
    [string] $Name
    Part([string] $n) { $this.Name = $n }
    [string] Describe() { return "part $($this.Name)" }
}
enum Shade { Dark = 3 }
function Get-Part { $p = [Part]::new('p'); $p; "members: $(@($p.PSObject.Properties).Count)" }
function Get-Shade { [Shade]::Dark }
# A live object with members of its own, before and after it is sent.
function Get-Stamped {
    $script:n = 0; $f = [IO.FileInfo]::new('/x/y.txt')
    $f | Add-Member First 1 -PassThru | Add-Member ScriptProperty Next { (++$script:n) } -PassThru | Add-Member Last 9
    $f; "$(@($f.PSObject.Properties | Where-Object { $_.IsInstance -and $_.MemberType -ne "Property" }).Name) $($f.PSObject.Properties['Next'].MemberType) $($f.Next)"
}
function Get-Ordered { [pscustomobject]@{ First = 1 } | Add-Member ScriptProperty Next { 2 } -PassThru | Add-Member Last 9 -PassThru }
