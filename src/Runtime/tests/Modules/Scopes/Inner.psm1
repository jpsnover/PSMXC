$value = 'inner'
function Get-InnerValue { "$value$InnerLeak" }
function Write-InnerPaused { $InnerLeak = 'leaked too'; foreach ($i in 1..2500) { $i } }
