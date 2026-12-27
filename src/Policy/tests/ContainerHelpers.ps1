# Runs a pwsh script in a real container with the JSON this module writes. $work must be granted read-write.
function Invoke-Contained($Policy, [string] $Script, [scriptblock] $Edit) {
    Set-Content "$work/t.ps1" $Script
    $environment = [Collections.Generic.Dictionary[string, string]]::new()
    foreach ($e in Get-ChildItem Env:) { $environment[$e.Name] = $e.Value }
    foreach ($name in ($IsWindows ? @('TEMP', 'TMP') : @('TMPDIR', 'HOME'))) { $environment[$name] = $work }
    $filtered = $Service.FilterEnvironment($Policy, $environment)
    $block = [Collections.Generic.Dictionary[string, string]]::new()
    foreach ($k in $filtered.Keys) { $block[$k] = $filtered[$k] }
    $exe = Join-Path $PSHOME ($IsWindows ? 'pwsh.exe' : 'pwsh')
    $spec = [Microsoft.PowerShell.Mxc.MxcProcessSpec]::new("`"$exe`" -NoProfile -ExecutionPolicy Bypass -File `"$work/t.ps1`"", $work, $block, 90000)
    $json = $Service.ToMxcJson($Policy, $spec)
    if ($Edit) {
        $request = ConvertTo-Hashtable $json
        & $Edit $request
        $json = $request | ConvertTo-Json -Depth 20
    }
    Set-Content "$root/request.json" $json
    & $env:MXC_EXEC_PATH --config "$root/request.json" 2>&1 | Out-String
}
