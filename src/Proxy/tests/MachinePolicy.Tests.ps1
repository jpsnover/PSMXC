# ModuleContainment is read from the engine's own folder, which tests must not touch. So the engine is hard-linked
# into a scratch folder, given a powershell.config.json there, and the scenarios run in that engine.
BeforeAll {
    . $PSScriptRoot/ProxyTest.ps1
    function Copy-Engine([string] $To) {
        $null = New-Item -ItemType Directory $To
        foreach ($d in Get-ChildItem $PSHOME -Recurse -Directory -Name) { $null = New-Item -ItemType Directory (Join-Path $To $d) -Force }
        foreach ($f in Get-ChildItem $PSHOME -Recurse -File -Name | Where-Object { $_ -ne 'powershell.config.json' }) { $null = New-Item -ItemType HardLink (Join-Path $To $f) -Target ([WildcardPattern]::Escape((Join-Path $PSHOME $f))) -ErrorAction Stop }
    }
    $script:engine = Join-Path $TestRoot engine
    # A hard link needs the same volume; beside the original always is.
    try { Copy-Engine $engine } catch { Remove-Item $engine -Recurse -Force -ErrorAction Ignore; $script:engine = Join-Path (Split-Path $PSHOME) "mxcproxy-test-$([guid]::NewGuid().ToString('n').Substring(0, 8))"; Copy-Engine $engine }

    $scenarios = Join-Path $TestRoot scenarios.ps1
    Set-Content $scenarios @'
param($Setup, $Out)
. $Setup
$ErrorActionPreference = 'Stop'; $WarningPreference = 'SilentlyContinue'
$r = [ordered]@{ PSHome = $PSHOME }
$Sessions.Metadata['Widgets'] = New-Metadata
$f = New-TestModule
function Policy($n, $path, $mode = 'FullLanguage') { $p = New-TestPolicy $n; $p.ReadOnlyPaths.Add($path); $p.Sidecar.LanguageMode = $mode; $p }
$Policies.Machine['Untrusted'] = Policy Untrusted machine-only
$Policies.User['Untrusted'] = Policy Untrusted user-lookalike
$mine = Policy Mine mine; $mine.EgressDefaultAllow = $true
function Config($override, $rules = '[{ "Match": { "Signed": false }, "MxcPolicy": "Untrusted", "LanguageMode": "ConstrainedLanguage" }]') {
    Set-Content (Join-Path $PSHOME powershell.config.json) "{ `"ModuleContainment`": { `"Rules`": $rules, `"AllowUserOverride`": $override } }"
}
function Try-Import([hashtable] $With) {
    Get-Module Widgets | Remove-Module
    try { $m = Import-MxcModule $f -PassThru @With; $p = $m.MxcPolicy; @{ Policy = $p.Name; Paths = @($p.ReadOnlyPaths); Egress = $p.EgressDefaultAllow; Mode = "$($p.Sidecar.LanguageMode)" } }
    catch { @{ Error = $_.FullyQualifiedErrorId.Split(',')[0]; Text = "$_" } }
}
Config false
$r.Default = Try-Import @{}
$r.OwnPolicy = Try-Import @{ MxcPolicy = $mine }
$r.Lookalike = Try-Import @{ MxcPolicy = 'Untrusted' }
$r.FullLanguage = Try-Import @{ LanguageMode = 'FullLanguage' }
$r.Stricter = Try-Import @{ LanguageMode = 'NoLanguage' }
$r.Endpoint = Try-Import @{ EndpointLanguageMode = 'FullLanguage' }
$r.Unenforced = Try-Import @{ AllowUnenforced = $true }
$r.StateSync = Try-Import @{ StateSync = 'Bidirectional' }
$r.Backflow = Try-Import @{ AllowEnvironmentBackflow = 'PATH' }
$r.Location = Try-Import @{ OnUngrantedLocation = 'Ignore' }
$r.Session = Try-Import @{ MxcSession = $Sessions.GetOrCreate($mine, [Microsoft.PowerShell.Mxc.MxcSessionOptions]@{ Dedicated = $true }) }
$global:PSModuleMxcPolicy = @{ MxcPolicy = $mine }
$r.Preference = Try-Import @{}
Remove-Variable PSModuleMxcPolicy -Scope Global
Config true
$r.Override = Try-Import @{ MxcPolicy = $mine }
$r.OverrideDefault = Try-Import @{}
$path = ConvertTo-Json (Join-Path $TestRoot '*')
Config false "[{ `"Match`": { `"Path`": $path }, `"MxcPolicy`": null }]"
$r.Exempt = Try-Import @{}
$r.ExemptOwn = Try-Import @{ MxcPolicy = $mine }
# Signature rules, with an unsigned module and a caller who brings a policy.
$signedRule = '{ "Match": { "Signed": true }, "MxcPolicy": "Untrusted" }'
Config false "[$signedRule]"
$r.SignedOnly = Try-Import @{ MxcPolicy = $mine }
Config false "[$signedRule, { `"MxcPolicy`": null }]"
$r.SignedThenExempt = Try-Import @{ MxcPolicy = $mine }
Config false "[$signedRule, { `"MxcPolicy`": `"Untrusted`" }]"
$r.SignedThenContain = Try-Import @{ MxcPolicy = $mine }
Config true "[$signedRule]"
$r.SignedOverride = Try-Import @{ MxcPolicy = $mine }
Config false '[{ "MxcPolicy": "Missing" }]'
$r.Missing = Try-Import @{ MxcPolicy = $mine }
Config false '[{ "Oops": 1 }]'
$r.Malformed = Try-Import @{ MxcPolicy = $mine }
$r | ConvertTo-Json -Depth 6 | Set-Content $Out
Remove-TestRoot
'@
    $out = Join-Path $TestRoot result.json
    $log = & (Join-Path $engine ($IsWindows ? 'pwsh.exe' : 'pwsh')) -NoProfile -File $scenarios (Join-Path $PSScriptRoot ProxyTest.ps1) $out 2>&1 | Out-String
    if (-not (Test-Path $out)) { throw "The scenarios did not finish: $log" }
    $script:r = Get-Content $out -Raw | ConvertFrom-Json
}
AfterAll { if ($engine -and (Split-Path $engine -Leaf) -match '^(engine|mxcproxy-test-)') { Remove-Item $engine -Recurse -Force -ErrorAction Ignore }; Remove-TestRoot }

Describe 'ModuleContainment with AllowUserOverride false' {
    It 'ran in the linked engine, not the shared one' { $r.PSHome | Should -Not -Be $PSHOME }
    It 'contains the module with the machine''s policy and mode' {
        $r.Default.Policy | Should -Be Untrusted
        $r.Default.Paths | Should -Contain 'machine-only'
        $r.Default.Mode | Should -Be ConstrainedLanguage
    }
    It 'narrows the caller''s own policy instead of using it' {
        $r.OwnPolicy.Paths | Should -Contain 'machine-only'
        $r.OwnPolicy.Egress | Should -BeFalse
        $r.OwnPolicy.Mode | Should -Be ConstrainedLanguage
    }
    It 'is not fooled by a user policy with the same name' { $r.Lookalike.Paths | Should -Contain 'machine-only' }
    It 'ignores $PSModuleMxcPolicy' { $r.Preference.Policy | Should -Be Untrusted }
    It 'refuses <_>' -ForEach 'FullLanguage', 'Endpoint', 'Unenforced', 'StateSync', 'Backflow', 'Location' { $r.$_.Error | Should -Be MxcMachinePolicyOverride }
    It 'refuses a looser session' { $r.Session.Error | Should -Be MxcSessionMismatch }
    It 'allows a stricter mode' { $r.Stricter.Mode | Should -Be NoLanguage }
    It 'fails closed when its policy is missing or its rules are malformed' {
        $r.Missing.Error | Should -Be MxcPolicyNotFound
        $r.Malformed.Error | Should -Be MxcMachinePolicyInvalid
    }
}
Describe 'ModuleContainment by signature' {
    It 'refuses a module that a signature rule may contain, except on Windows, where the module is known to be unsigned' {
        foreach ($x in $r.SignedOnly, $r.SignedThenExempt) {
            if ($IsWindows) { $x.Policy | Should -Be Mine } else { $x.Error | Should -Be MxcMachinePolicyUnverifiable; $x.Text | Should -Match 'rule 1 \(Signed: true' }
        }
    }
    It 'uses a later rule that contains' { $r.SignedThenContain.Paths | Should -Contain 'machine-only' }
    It 'leaves the choice to a caller who may override' { $r.SignedOverride.Policy | Should -Be Mine }
}
Describe 'ModuleContainment otherwise' {
    It 'lets the caller choose with AllowUserOverride true, and applies when they don''t' {
        $r.Override.Policy | Should -Be Mine
        $r.OverrideDefault.Policy | Should -Be Untrusted
    }
    It 'leaves an exempt module to the caller' {
        $r.Exempt.Error | Should -Be MxcPolicyRequired
        $r.ExemptOwn.Policy | Should -Be Mine
    }
}
