# Pipelines in which something reads a -PipelineVariable behind a contained command. The results, and what is left of the
# variable, must be those of the real module in process. Only names are compared: a contained command changes a copy.
$show = 'ForEach-Object { "$($n.Name)>$($_.Name)" }'
"Get-Widget -PipelineVariable n | Update-Widget | $show; `"after=[`$n]`""
"Get-Widget -Count 60 -pv n | Set-Widget | $show"
'Get-Widget -Count 1500 -PipelineVariable n | Set-Widget | ForEach-Object { if ($n.Name -ne $_.Name) { "$($n.Name)>$($_.Name)" } }; "done"'
"Get-Widget -PipelineVariable n | Set-Widget | Export-Widget | Update-Widget | $show"
'Get-Widget -PipelineVariable n | Set-Widget -PipelineVariable m | Export-Widget | ForEach-Object { "$($n.Name)>$($m.Name)>$($_.Name)" }'
"Get-Widget -PipelineVariable n | Where-Object Size -GT 1 | Set-Widget | $show"
"Get-Widget -Count 5 -Delay 50 -PipelineVariable n | Set-Widget | $show"
# The variable of a host command.
'"a", "bb", "ccc" | ForEach-Object { $_ } -PipelineVariable n | Get-Widget | Set-Widget | ForEach-Object { "$n>$($_.Name)" }'
# No result, and several, for one input.
"Get-Widget -Count 5 -PipelineVariable n | Find-Widget -Filter { param(`$w) `$w.Size % 2 } | $show"
'@(, @("a", "b")) + @(, @("c", "d")) | ForEach-Object { , $_ } -PipelineVariable n | Get-Widget | ForEach-Object { "$($n -join "+")>$($_.Name)" }'
# Results that come only at the end.
'Get-WidgetNumber -PipelineVariable n | Measure-Widget | ForEach-Object { "[$n]$_" }'
# Pipelines that end before every input is finished.
"Get-Widget -Count 50 -PipelineVariable n | Set-Widget | $show | Select-Object -First 2"
"Get-Widget -PipelineVariable n | Stop-Widget -How Terminate | $show"
"Get-Widget -PipelineVariable n | Stop-Widget -How Throw | $show"
"Get-Widget -PipelineVariable n | Update-Widget -FailSize 2 | $show"
"Get-Widget -PipelineVariable n | Update-Widget -FailSize 2 -ErrorAction Stop | $show"
# The parameter is not in the text.
"`$p = @{ PipelineVariable = 'n' }; Get-Widget @p | Set-Widget | $show"
"`$PSDefaultParameterValues = @{ 'Get-Widget:PipelineVariable' = 'n' }; Get-Widget | Set-Widget | $show"
