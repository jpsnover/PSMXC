# Import-Module of this module against the built-in one (design D51): without a containment parameter, a rule or a module
# that asks for containment, nothing a caller can observe may differ. Checked on the lowest supported PowerShell too.
BeforeDiscovery { $script:engines = @(@{ Engine = 'this PowerShell' }, @{ Engine = 'PowerShell 7.4' }) }
BeforeAll {
    $script:root = (New-Item -ItemType Directory (Join-Path ([IO.Path]::GetTempPath()) "mxcplain-$([guid]::NewGuid().ToString('n').Substring(0, 8))")).FullName
    $mods = Join-Path $root modules
    function New-Mod($Name, $Body, $Manifest) {
        $d = Join-Path $mods $Name; $null = New-Item -ItemType Directory $d -Force
        Set-Content "$d/$Name.psm1" $Body; if ($Manifest) { Set-Content "$d/$Name.psd1" "@{ RootModule = '$Name.psm1'; $Manifest }" }
    }
    New-Mod W '$exported = "ev"; function Get-W { "w" }; function Set-W2 { "w2" }; Set-Alias gw Get-W; Export-ModuleMember -Function * -Alias * -Variable exported' "ModuleVersion = '1.2'; FunctionsToExport = '*'; AliasesToExport = '*'; VariablesToExport = '*'"
    New-Mod Err 'function Get-Err { 1 }; Write-Error "from module"; Write-Warning "warn module"; throw "boom"'
    New-Mod Vars 'function Bad-Verb { 1 }; Write-Warning "hello"; Write-Verbose "verb"; Write-Output "outp"; Write-Information "inf"'
    New-Mod Args 'param($a, $b) $script:x = "$a-$b"; function Get-X { $script:x }; function Get-Caller { (Get-PSCallStack | Select-Object -First 1).Command }'
    New-Mod Outer 'Import-Module W; function Get-Outer { "outer sees $(Get-W)" }; function Import-Inside { Import-Module Args -ArgumentList 7, 8; Get-X }; function Import-InsideG { Import-Module Args -Global -ArgumentList 9 }'
    Set-Content (Join-Path $root metadata.ps1) @'
param([string] $Ours)
if ($Ours) { Microsoft.PowerShell.Core\Import-Module $Ours }
$c = Get-Command Import-Module
"default set: $($c.DefaultParameterSet); output: $($c.OutputType.Name)"
"sets: $($c.ParameterSets.Name -join ', ')"
$added = 'MxcPolicy', 'MxcSession', 'LanguageMode', 'EndpointLanguageMode', 'StateSync', 'OnUngrantedLocation', 'MxcStart', 'ShareVariable', 'AllowEnvironmentBackflow', 'AllowUnenforced', 'NoHostPrompt'
if ($Ours) { foreach ($a in $added) { if (-not $c.Parameters.ContainsKey($a)) { "missing -$a" } } }
foreach ($p in $c.Parameters.Values | Where-Object Name -NotIn $added) {
    "-$($p.Name) [$($p.ParameterType)] aliases: $($p.Aliases)"
    foreach ($a in $p.Attributes) {
        if ($a -is [Parameter]) { "    set $($a.ParameterSetName), position $($a.Position), mandatory $($a.Mandatory), input $($a.ValueFromPipeline) $($a.ValueFromPipelineByPropertyName) $($a.ValueFromRemainingArguments), hidden $($a.DontShow)" }
        elseif ($a -isnot [Alias] -and "$a" -notlike 'System.Runtime.CompilerServices.Nullable*') { "    $a $($a.ValidValues)" }
    }
}
'=== finished'
'@
    $all = foreach ($engine in 'this PowerShell', 'PowerShell 7.4') {
        foreach ($kind in 'scenarios', 'metadata') { foreach ($ours in '', $env:MXC_TEST_MODULE) { @{ Engine = $engine; Kind = $kind; Ours = $ours } } }
    }
    $here = $PSScriptRoot; $root = $script:root
    $this74 = $env:MXC_TEST_PWSH74; $thisExe = [Environment]::ProcessPath
    $run = {
        param($Child, $Exe, $Root, $Here, $Mods)
        $text = if ($Child.Kind -eq 'metadata') { & $Exe -NoProfile -NonInteractive -File (Join-Path $Root metadata.ps1) $Child.Ours 2>&1 }
        else { & $Exe -NoProfile -NonInteractive -File (Join-Path $Here PlainImportScenarios.ps1) $Mods $Child.Ours 2>&1 }
        $code = $LASTEXITCODE; $lines = @($text | ForEach-Object { "$_" })
        $ended = $code -eq 0 -and $lines.Count -and $lines[-1] -ceq '=== finished'
        @{ Key = "$($Child.Engine)/$($Child.Kind)/$([bool]$Child.Ours)"; Child = $Child; Lines = $lines; Ended = $ended
           Problem = $ended ? $null : "exit code $code, $($lines.Count) lines, the last: $(($lines | Select-Object -Last 5) -join ' | ')" }
    }
    $code = "$run"   # a script block can't be passed to another thread
    $done = $all | ForEach-Object -ThrottleLimit 4 -Parallel { & ([scriptblock]::Create($using:code)) $_ ($_.Engine -eq 'PowerShell 7.4' ? $using:this74 : $using:thisExe) $using:root $using:here $using:mods }
    # In a full run a child once gave nothing usable (t/99). One without our module is no evidence about it, so it runs once
    # more, with a warning. One with our module is never repeated: that could hide a fault of ours.
    $script:output = @{}
    foreach ($d in $done) {
        if (-not $d.Ended -and -not $d.Child.Ours) {
            Write-Warning "$($d.Key) did not finish and is run again: $($d.Problem)"
            $d = & $run $d.Child ($d.Child.Engine -eq 'PowerShell 7.4' ? $this74 : $thisExe) $root $here $mods
        }
        $output[$d.Key] = $d
    }
    # Parameter binding names the class of the cmdlet in the error id. Nothing else is evened out.
    function Compare-Runs($Engine, $Kind) {
        foreach ($side in $false, $true) { $d = $output["$Engine/$Kind/$side"]; if (-not $d.Ended) { throw "The process for $($d.Key) did not finish: $($d.Problem)" } }
        $a = $output["$Engine/$Kind/False"].Lines; $b = @($output["$Engine/$Kind/True"].Lines | ForEach-Object { $_.Replace('Microsoft.PowerShell.Mxc.ImportModuleCommand', 'Microsoft.PowerShell.Commands.ImportModuleCommand') })
        @{ BuiltIn = $a; Differences = @(for ($i = 0; $i -lt [Math]::Max($a.Count, $b.Count); $i++) { if ($a[$i] -cne $b[$i]) { "line ${i}: built-in '$($a[$i])', ours '$($b[$i])'" } }) }
    }
}
AfterAll { Remove-Item $root -Recurse -Force -ErrorAction Ignore }

Describe 'Import-Module without containment, on <Engine>' -ForEach $engines {
    It 'has the parameters, sets, positions, aliases and validation of the built-in' {
        $r = Compare-Runs $Engine metadata
        $r.BuiltIn.Count | Should -BeGreaterThan 60
        $r.Differences | Should -BeNullOrEmpty
    }
    It 'gives the same modules, scopes, streams, errors, $? and output in every scenario' {
        $r = Compare-Runs $Engine scenarios
        @($r.BuiltIn -match '^--- ').Count | Should -BeGreaterThan 60
        # The scenarios do what they say, so equal output isn't equal failure.
        $r.BuiltIn -match '^M\[W 1\.2 ' | Should -Not -BeNullOrEmpty
        $r.BuiltIn -match 'Modules_ModuleNotFound' | Should -Not -BeNullOrEmpty
        $r.Differences | Should -BeNullOrEmpty
    }
}
