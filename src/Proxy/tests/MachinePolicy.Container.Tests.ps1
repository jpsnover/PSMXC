# The machine's ModuleContainment against a caller who brings a wider policy, in a real container. The setting is read from the
# engine's own folder, which tests must not touch, so this runs in a hard-linked copy of the engine, as MachinePolicy.Tests.ps1 does.
BeforeAll {
    . $PSScriptRoot/RealTest.ps1
    function Copy-Engine([string] $To) {
        $null = New-Item -ItemType Directory $To
        foreach ($d in Get-ChildItem $PSHOME -Recurse -Directory -Name) { $null = New-Item -ItemType Directory (Join-Path $To $d) -Force }
        foreach ($f in Get-ChildItem $PSHOME -Recurse -File -Name | Where-Object { $_ -ne 'powershell.config.json' }) { $null = New-Item -ItemType HardLink (Join-Path $To $f) -Target ([WildcardPattern]::Escape((Join-Path $PSHOME $f))) -ErrorAction Stop }
    }
    function Remove-Engine { if ($engine -and (Split-Path $engine -Leaf) -match '^(engine|mxcproxy-test-\w{8})$') { Remove-Item -LiteralPath $engine -Recurse -Force -ErrorAction Ignore } }
    $script:engine = Join-Path $root engine
    # A hard link needs the same volume; beside the original always is.
    try { Copy-Engine $engine }
    catch { Remove-Engine; $script:engine = Join-Path (Split-Path $PSHOME) "mxcproxy-test-$([guid]::NewGuid().ToString('n').Substring(0, 8))"; Copy-Engine $engine }

    $scenario = Join-Path $root scenario.ps1
    Set-Content $scenario @'
param($Setup, $Out)
$ErrorActionPreference = 'Stop'; $WarningPreference = 'SilentlyContinue'
. $Setup
try {
    $folder = New-RealModule Reader 'function Read-Any { [CmdletBinding()] param([string] $File) try { Get-Content -LiteralPath $File -ErrorAction Stop } catch { "denied" } }' Read-Any
    $data = New-Item -ItemType Directory (Join-Path $root data); $file = Join-Path $data f.txt; Set-Content $file 'only the caller grants this'
    $store = New-Item -ItemType Directory (Join-Path $root store)
    $type = [Microsoft.PowerShell.Mxc.MergeMxcPolicyCommand].Assembly.GetType('Microsoft.PowerShell.Mxc.PolicyStore', $true); $flags = [Reflection.BindingFlags]'NonPublic, Static'
    $type.GetProperty('MachineRootOverride', $flags).SetValue($null, "$store"); $type.GetProperty('UserRootOverride', $flags).SetValue($null, (Join-Path $store user))
    New-RealPolicy Machine | Export-MxcPolicy (Join-Path $store Machine.mxc.json)
    $wide = New-RealPolicy Wide "$data"
    $r = [ordered]@{ PSHome = $PSHOME }
    foreach ($override in 'false', 'true') {
        Set-Content (Join-Path $PSHOME powershell.config.json) "{ `"ModuleContainment`": { `"Rules`": [{ `"MxcPolicy`": `"Machine`" }], `"AllowUserOverride`": $override } }"
        Import-MxcModule $folder -MxcPolicy $wide
        $r["Override_$override"] = "$(Read-Any $file)"
        Remove-Module Reader
    }
    $r | ConvertTo-Json | Set-Content $Out
}
finally { Remove-RealRoot }
'@
    $out = Join-Path $root result.json
    $log = & (Join-Path $engine ($IsWindows ? 'pwsh.exe' : 'pwsh')) -NoProfile -File $scenario (Join-Path $PSScriptRoot RealTest.ps1) $out 2>&1 | Out-String
    if (-not (Test-Path $out)) { throw "The scenario did not finish: $log" }
    $script:r = Get-Content $out -Raw | ConvertFrom-Json
}
AfterAll { Remove-Engine; Remove-RealRoot }

Describe 'ModuleContainment against a caller with a wider policy' {
    It 'ran in the linked engine, not the shared one' { $r.PSHome | Should -Not -Be $PSHOME }
    It 'keeps the container to the machine policy' { $r.Override_false | Should -Be denied }
    It 'lets the caller''s policy apply when the machine allows it' { $r.Override_true | Should -Be 'only the caller grants this' }
}
