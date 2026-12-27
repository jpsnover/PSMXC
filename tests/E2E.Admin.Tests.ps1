# Spec end-to-end example E2E-06: an administrator requires containment through a machine powershell.config.json
# "ModuleContainment" block. Enforcing that on a plain Import-Module is phase-1 engine work; in phase 0 Import-MxcModule
# honours the machine policy, which is what this asserts, in a real container. Two rules, as the spec shows: a path rule
# that leaves a module in-process, and a Signed:false rule that contains the rest under a constrained policy. ModuleContainment
# is read from the engine's own folder, which other agents share, so the scenario runs in a hard-linked copy of the engine
# with its own config (Proxy's MachinePolicy.Tests uses the same technique). Runs on Windows and Linux.
#
# Spec fidelity note: the spec exempts "C:\Program Files\*", which holds signed modules; signatures are unverifiable on
# Linux and no test may be signed, so the exempt rule here names a test-controlled "trusted" folder and precedes the
# Signed:false rule, so an unsigned module placed there is genuinely left in-process.
BeforeAll {
    Import-Module "$PSScriptRoot/helpers/MxcTest.psm1" -Force
    # PSMCX p/9#28: dot-source (not import) so container-start audit records stay in memory; it imports $env:MXC_TEST_MODULE.
    . (Join-Path (Split-Path $PSScriptRoot) src/Runtime/tests/CollectAudit.ps1)
    $script:root = (New-Item -ItemType Directory (Join-Path ([IO.Path]::GetTempPath()) "e2e06-$([guid]::NewGuid().ToString('n').Substring(0,8))")).FullName
    $script:widgets = Split-Path (Install-MxcTestFixture Widgets -Destination (Join-Path $root modules))
    $script:trusted = Join-Path $root trusted
    $script:cooltools = Split-Path (Install-MxcTestFixture CoolTools -Destination $trusted)   # under the exempt path
    $script:work = (New-Item -ItemType Directory (Join-Path $root work)).FullName
    $script:server = Join-Path (Split-Path $env:MXC_TEST_MODULE) container
    $script:store = Join-Path $root store

    function Copy-Engine([string] $To) {
        $null = New-Item -ItemType Directory $To
        foreach ($d in Get-ChildItem $PSHOME -Recurse -Directory -Name) { $null = New-Item -ItemType Directory (Join-Path $To $d) -Force }
        foreach ($f in Get-ChildItem $PSHOME -Recurse -File -Name | Where-Object { $_ -ne 'powershell.config.json' }) {
            $null = New-Item -ItemType HardLink (Join-Path $To $f) -Target ([WildcardPattern]::Escape((Join-Path $PSHOME $f))) -ErrorAction Stop
        }
    }
    $script:engine = Join-Path $root engine
    try { Copy-Engine $engine } catch { Remove-Item $engine -Recurse -Force -ErrorAction Ignore; $script:engine = Join-Path (Split-Path $PSHOME) "e2e06-engine-$([guid]::NewGuid().ToString('n').Substring(0,8))"; Copy-Engine $engine }

    $trustedGlob = ConvertTo-Json (Join-Path $trusted '*')
    Set-Content (Join-Path $engine powershell.config.json) @"
{
  "ModuleContainment": {
    "Rules": [
      { "Match": { "Path": $trustedGlob },      "MxcPolicy": null },
      { "Match": { "Signed": false },           "MxcPolicy": "Untrusted", "LanguageMode": "ConstrainedLanguage" }
    ],
    "AllowUserOverride": false
  }
}
"@
    $scenario = Join-Path $root scenario.ps1
    Set-Content $scenario @'
param($ModulePath, $Widgets, $CoolTools, $Server, $Work, $Store, $Out)
$ErrorActionPreference = 'Stop'; $WarningPreference = 'SilentlyContinue'
Import-Module $ModulePath
$flags = [Reflection.BindingFlags]'NonPublic,Static'
$ps = [Microsoft.PowerShell.Mxc.MergeMxcPolicyCommand].Assembly.GetType('Microsoft.PowerShell.Mxc.PolicyStore', $true)
$null = New-Item -ItemType Directory $Store -Force
$ps.GetProperty('MachineRootOverride', $flags).SetValue($null, $Store)
$ps.GetProperty('UserRootOverride', $flags).SetValue($null, (Join-Path $Store user))
# The administrator's "Untrusted" policy in the machine store, granting both test modules, the server and a work folder.
New-MxcPolicy -Name Untrusted -ForPowerShell | Add-MxcFileRule -ReadOnly $Widgets, $CoolTools, $Server -ReadWrite $Work |
    Export-MxcPolicy (Join-Path $Store 'Untrusted.mxc.json')
function Import-Reported([string] $Folder, $With = @{}) {
    try {
        $m = Import-MxcModule $Folder -PassThru @With
        Push-Location $Work
        try { $call = $Folder -eq $Widgets ? (Get-Widget w-beta).Name : (Convert-Thing -Path (Join-Path $Work i.txt)).Text }
        finally { Pop-Location }
        @{ Policy = $m.MxcPolicy.Name; Mode = "$($m.MxcPolicy.Sidecar.LanguageMode)"; Call = $call }
    } catch { @{ Error = $_.FullyQualifiedErrorId.Split(',')[0]; Text = "$_" } }
}
Set-Content (Join-Path $Work i.txt) 'hi'
$caller = New-MxcPolicy -Name Mine -ForPowerShell | Add-MxcFileRule -ReadOnly $CoolTools, $Server -ReadWrite $Work
$r = [ordered]@{ PSHome = $PSHOME }
$r.Contained = Import-Reported $Widgets                       # unsigned, not under trusted -> contained
Get-Module Widgets | Remove-Module
$r.Exempt = Import-Reported $CoolTools                         # under trusted -> left to the caller (no policy -> refused)
Get-Module CoolTools | Remove-Module -ErrorAction Ignore
$r.ExemptOwn = Import-Reported $CoolTools @{ MxcPolicy = $caller }   # the caller may still contain it themselves
$r | ConvertTo-Json -Depth 6 | Set-Content $Out
'@
    $out = Join-Path $root result.json
    $exe = Join-Path $engine ($IsWindows ? 'pwsh.exe' : 'pwsh')
    $log = & $exe -NoProfile -File $scenario $env:MXC_TEST_MODULE $widgets $cooltools $server $work $store $out 2>&1 | Out-String
    if (-not (Test-Path $out)) { throw "The scenario did not finish: $log" }
    $script:r = Get-Content $out -Raw | ConvertFrom-Json
}
AfterAll {
    if ($engine -and (Split-Path $engine -Leaf) -match '^(engine|e2e06-engine-)') { Remove-Item $engine -Recurse -Force -ErrorAction Ignore }
    Remove-Item $root -Recurse -Force -ErrorAction Ignore
}

Describe 'E2E-06: an administrator requires containment' {
    It 'ran in the hard-linked engine, not the shared one' { $r.PSHome | Should -Not -Be $PSHOME }
    It 'contains an unsigned module under the machine policy and mode, in a real container' {
        $r.Contained.Error | Should -BeNullOrEmpty -Because $r.Contained.Text
        $r.Contained.Policy | Should -Be Untrusted
        $r.Contained.Mode | Should -Be ConstrainedLanguage
        $r.Contained.Call | Should -Be w-beta
    }
    It 'leaves a module under the exempt path in-process: the machine does not force a policy' {
        $r.Exempt.Error | Should -Be MxcPolicyRequired
    }
    It 'still lets the caller contain an exempt module if they choose to' {
        $r.ExemptOwn.Error | Should -BeNullOrEmpty -Because $r.ExemptOwn.Text
        $r.ExemptOwn.Policy | Should -Be Mine
        $r.ExemptOwn.Call | Should -Be HI
    }
}
