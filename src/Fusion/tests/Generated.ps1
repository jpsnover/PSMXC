# Generates pipelines and compares them fused and unfused. Dot-sourced after Common.ps1; $s is the session.
$proxies = 'Update-Widget', 'Update-Widget -Size $n', 'Set-Widget -Color Blue', 'Set-Widget -Color $color', 'Export-Widget -Path x.json', 'Find-Widget',
    'Find-Widget -Filter { param($w) $w.Size -ne $n }', 'Update-Widget -FailSize 2 -ErrorAction SilentlyContinue', 'Set-Widget -OutVariable seen', 'Export-Widget 6>$null',
    'Update-Widget -FailSize 3', 'Update-Widget -HardFailSize 2', 'Update-Widget -FailSize 2 -ErrorAction Ignore', 'Set-Widget -ErrorAction Stop', 'Export-Widget -ErrorAction SilentlyContinue'
$filters = 'Where-Object Size -gt 1', 'Where-Object { $_.Size -lt $limit }', 'Where-Object Name -like w*', 'ForEach-Object { $_ }', 'ForEach-Object { if ($_.Size % 2) { $_ } }',
    'Sort-Object Size -Descending', 'Sort-Object @{ e = { -$_.Size } }', 'Select-Object -First 3', 'Select-Object -Skip 1', 'Select-Object -Last 2', 'Select-Object *', 'Get-Unique -AsString',
    'Where-Object { $_.Name.StartsWith("w") }', '? Size -gt 0', '& { process { $_ } }', 'Tee-Object -Variable tee', 'ForEach-Object { $count++; $_ }'
$sources = 'Get-Widget -Count 5', 'Get-Widget', '1..4 | Get-Widget', '"a", "bbb", "cc" | Get-Widget', '@() | Get-Widget', 'Get-Widget -Count 4 | Sort-Object Size',
    'Get-Widget -FailAt 2', 'Get-Widget -FailAt 1 -ErrorAction SilentlyContinue'
# How the caller learns whether the pipeline had an error.
$checks = '; "ok=$?"', ' && "and"', ' || "or"', ' && "and" || "or"'
$ends = '', '', ' | Select-Object -First 2', ' | Measure-Object Size -Sum | ForEach-Object Sum', ' | ForEach-Object { "$($_.Name)" }'
function New-Pipeline([Random] $r) {
    $parts = @($sources[$r.Next($sources.Count)])
    foreach ($i in 1..$r.Next(2, 6)) { $parts += if ($r.Next(3)) { $proxies[$r.Next($proxies.Count)] } else { $filters[$r.Next($filters.Count)] } }
    ($parts -join ' | ') + $ends[$r.Next($ends.Count)]
}
# What a user sees of the results, without marks that show whether an object was live.
function Show($objects) {
    foreach ($o in $objects) {
        if ($o -is [string] -or $o -is [ValueType]) { "$o"; continue }
        ($o.PSObject.Properties | Where-Object MemberType -eq NoteProperty | ForEach-Object { "$($_.Name)=$("$($_.Value)" -replace 'updateTrue|updateFalse', 'update')" }) -join ';'
    }
}
function Compare-Generated([int] $Seed, [int] $Count = 60) {
    $r = [Random]::new($Seed * 7919); $double = $s.GetType().Name -eq 'TestSession'; $fused = $failed = 0
    foreach ($i in 1..$Count) {
        $text = New-Pipeline $r
        # After an early stop, whether an error came before it depends on timing.
        if ($text -notlike '*-First*') { $text += $checks[$r.Next($checks.Count)] }
        $results = foreach ($PSMxcFusionPreference in 'None', 'Proxies', 'ProxiesAndPureFilters') {
            if ($double) { $s.Reset() }
            $Error.Clear(); $n = 7; $color = 'Green'; $limit = 4; $count = 0; $seen = $tee = $null
            $out = . ([scriptblock]::Create($text)) 2>$null
            if ($double -and $s.Sent -like '*|*') { $fused++; if ($Error.Count) { $failed++ } }
            # After an early stop, how far the earlier commands got depends on timing, fused or not.
            $effects = if ($text -notlike '*-First*') { "count=$count seen=$(@($seen).Count) tee=$(@($tee).Count) errors=$(($Error | ForEach-Object { "$_" } | Sort-Object) -join ',')" }
            (@(Show $out) + $effects) -join "`n"
        }
        $results[1] | Should -Be $results[0] -Because "Proxies must not change: $text"
        $results[2] | Should -Be $results[0] -Because "ProxiesAndPureFilters must not change: $text"
    }
    [pscustomobject]@{ Fused = $fused; Failed = $failed }
}
