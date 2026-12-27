# Pipelines in which script on one side of contained commands sets a variable that script on the other side reads. In
# process each object goes through the whole pipeline before the next one starts, and so it must be here. Wait-Host makes
# the first block slow: without waiting, nearly every result is then read together with the next object's value.
$to = '| Get-Widget | Set-Widget |'
function Set-By([string] $Set, [string] $Read = '$x', [string] $First = '') {
    "$First; 1..60 | ForEach-Object { Wait-Host; $Set; `$_ } $to ForEach-Object { `"`$($Read)>`$(`$_.Name)`" }"
}
# Ways to set it.
Set-By '$x = $_'
Set-By '[string] $x = $_'
Set-By '$y, $x = 1, $_'
Set-By '$script:sharedX = $_' '$sharedX'
Set-By '$x += $_' -First '$x = 0'
Set-By '$x++' -First '$x = 0'
Set-By '$h.x = $_' '$h.x' '$h = @{}'
Set-By '$h["x"] = $_' '$h.x' '$h = @{}'
Set-By '[void] $list.Add($_)' '$list.Count' '$list = [Collections.Generic.List[object]]::new()'
Set-By '[void] $h.list.Add($_)' '$h.list.Count' '$h = @{ list = [Collections.ArrayList]::new() }'
Set-By '[void] $variable:list.Add($_)' '$list.Count' '$list = [Collections.ArrayList]::new()'
Set-By '[Array]::Reverse($a)' '$a -join ","' '$a = 1, 2, 3'
Set-By '$null = [int]::TryParse("$_", [ref] $x)' -First '$x = 0'
Set-By 'foreach ($x in $_) { }'
Set-By 'Set-Variable x $_'
Set-By 'Microsoft.PowerShell.Utility\Set-Variable -Force -Value $_ -Name x'
Set-By 'New-Variable -Force x $_'
Set-By '$name = "x"; Set-Variable $name $_'
Set-By 'Set-Item variable:x $_'
Set-By '$ExecutionContext.SessionState.PSVariable.Set("x", $_)'
Set-By 'Invoke-Expression "`$x = $_"'
Set-By '$null = "$_" -match "\d+"' '$Matches[0]'
Set-By '$env:MXC_TEST_SHARED = $_' '$env:MXC_TEST_SHARED'
Set-By '$null = "a" | ForEach-Object { . { $x = "$_$($list.Count)"; $list += $x } }' -First '$list = @()'
# Ways to read it.
Set-By '$x = $_' '& { "$(${x})" }'
Set-By '$x = $_' 'Get-Variable x -ValueOnly'
Set-By '$x = $_' 'Get-Variable $name -ValueOnly' '$name = "x"'
Set-By '$x = $_' 'Get-Content variable:x'
Set-By '$x = @{ Object = $_ }' '(Write-Output @x)' -First 'function Write-Output($Object) { $Object }'
# The setting or the reading is not in the text of the statement.
"`$set = { Wait-Host; `$x = `$_; `$_ }; 1..60 | ForEach-Object `$set $to ForEach-Object { `"`$x>`$(`$_.Name)`" }"
"`$show = 'Name', @{ n = 'X'; e = { `$x } }; 1..60 | ForEach-Object { Wait-Host; `$x = `$_; `$_ } $to Select-Object `$show | ForEach-Object { `"`$(`$_.X)>`$(`$_.Name)`" }"
# Parameters that set a variable.
"1..60 | ForEach-Object { Wait-Host; `$_ } -OutVariable o $to ForEach-Object { `"`$(`$o.Count)>`$(`$_.Name)`" }"
"`$with = @{ OutVariable = 'o' }; 1..60 | ForEach-Object { Wait-Host; `$_ } @with $to ForEach-Object { `"`$(`$o.Count)>`$(`$_.Name)`" }"
# The reader stands outside the block that has the contained commands.
". { 1..60 | ForEach-Object { Wait-Host; `$x = `$_; `$_ } $($to.TrimEnd(' |')) } | ForEach-Object { `"`$x>`$(`$_.Name)`" }"
# From the later script back to the earlier one, and both to one list.
"`$last = 0; 1..60 | ForEach-Object { Wait-Host; `"`$_-`$last`" } $to ForEach-Object { `$last = `$_.Size; `$_.Name }"
"`$list = [Collections.ArrayList]::new(); 1..60 | ForEach-Object { Wait-Host; [void] `$list.Add(`"in`$_`"); `$_ } $to ForEach-Object { [void] `$list.Add(`"out`$(`$_.Name)`") }; `"`$list`""
