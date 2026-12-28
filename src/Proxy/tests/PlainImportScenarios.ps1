# Run by PlainImport.Tests.ps1 in fresh processes, once with the built-in Import-Module and once with ours. The output of
# the two must be equal, so everything a caller can observe is written out.
param([string] $Modules, [string] $Ours)
$env:PSModulePath = $Modules + [IO.Path]::PathSeparator + $env:PSModulePath
$PSStyle.OutputRendering = 'PlainText'
if ($Ours) { Microsoft.PowerShell.Core\Import-Module $Ours }
$names = 'W', 'Err', 'Vars', 'Args', 'Outer'
function Reset-All { Get-Module $names | Remove-Module -Force; $global:Error.Clear() }
function S($title, [scriptblock] $sb) {
    Reset-All; "--- $title"
    try {
        $o = & $sb *>&1 | ForEach-Object {
            if ($_ -is [Management.Automation.ErrorRecord]) {
                $i = $_.InvocationInfo
                "E[$($_.FullyQualifiedErrorId)|$($_.CategoryInfo)|$($i.MyCommand)|$($i.ScriptLineNumber):$($i.OffsetInLine)|$($i.Line)|$($i.Statement)|$($i.PositionMessage)|$($_.TargetObject)] $_ $($_.ScriptStackTrace) $($_.Exception.GetType())"
                ($_ | Out-String).Trim()
            }
            elseif ($_ -is [psmoduleinfo]) { "M[$($_.Name) $($_.Version) $(if ($_.Path -and (Test-Path $_.Path)) { $_.Path })]" }
            else { "$($_.GetType().Name): $_" }
        }
        $o
    } catch { "THROWN $($_.FullyQualifiedErrorId) $_ | $($_.InvocationInfo.MyCommand)" }
    "   errors=$($global:Error.Count) loaded=$((Get-Module $names).Name -join ',') Get-W global=$([bool](Test-Path function:global:Get-W))"
}
S 'plain in block' { Import-Module W; "$? $(Get-W) $exported"; (Get-Command Get-W).ModuleName; Get-Module W }
S 'function scope' { function f { Import-Module W; Get-W; (Get-ChildItem function: | Where-Object Name -eq Get-W).Count }; f; Test-Path function:Get-W; Get-Module W }
S 'scope local' { function f { Import-Module W -Scope Local; Get-W; Test-Path function:global:Get-W }; f; Test-Path function:Get-W }
S 'global from function' { function f { Import-Module W -Global }; f; Get-W; Test-Path function:global:Get-W }
S 'scope global+Global' { Import-Module W -Scope Global -Global; Import-Module W -Scope Local -Global }
S 'passthru force' { Import-Module W -PassThru; Import-Module W -Force -PassThru; Import-Module W -PassThru -AsCustomObject | ForEach-Object { $_.GetType().Name } }
S 'not found' { Import-Module Nope; "after $?" }
S 'not found 2 + W' { Import-Module Nope, W, Nope2; "after $? $(Get-W)" }
S 'not found stop' { try { Import-Module Nope -ErrorAction Stop; 'no' } catch { "caught $($_.FullyQualifiedErrorId) $($_.Exception.GetType().Name)" } }
S 'EAP pref stop' { $ErrorActionPreference = 'Stop'; try { Import-Module Nope; 'no' } catch { "caught $($_.FullyQualifiedErrorId) $($_.Exception.GetType().Name)" } }
S 'silently' { Import-Module Nope -ErrorAction SilentlyContinue; "after $? $($Error.Count)" }
S 'ignore' { Import-Module Nope -ErrorAction Ignore; "after $? $($Error.Count)" }
S 'errorvariable' { Import-Module Nope, Nope2 -ErrorVariable ev -ErrorAction SilentlyContinue; "ev=$($ev.Count) $($ev[0].GetType().Name)" }
S '+errorvariable, warningvariable' { $wv = @(1); Import-Module Vars -WarningVariable +wv -WarningAction SilentlyContinue; "wv=$($wv.Count)" }
S 'outvariable' { $null = Import-Module W -PassThru -OutVariable ov; "ov=$($ov.Count) $($ov[0].GetType().Name)" }
S 'pipelinevariable' { Import-Module W -PassThru -PipelineVariable pv | ForEach-Object { "$($pv.Name)" } }
S 'module throws' { Import-Module Err; "after $?" }
S 'warn+verbose+output' { Import-Module Vars -Verbose; "after $?" }
S 'disable name check' { Import-Module Vars -DisableNameChecking }
S 'verbose pref' { $VerbosePreference = 'Continue'; Import-Module W }
S 'args' { Import-Module Args -ArgumentList 1, 2; Get-X; Import-Module Args -Force -Args 3; Get-X }
S 'pipeline names' { 'W', 'Args' | Import-Module -PassThru }
S 'pipeline with a miss' { 'W', 'Nope', 'Args' | Import-Module -PassThru; "after $?" }
S 'pipeline moduleinfo' { Get-Module W, Args -ListAvailable | Import-Module -PassThru }
S 'pipeline empty' { @() | Import-Module; "after $?" }
S 'pipeline spec' { [Microsoft.PowerShell.Commands.ModuleSpecification]@{ ModuleName = 'W'; ModuleVersion = '1.0' } | Import-Module -PassThru }
S 'pipeline bad' { $null | Import-Module; "after $?" }
S 'fqn' { Import-Module -FullyQualifiedName @{ ModuleName = 'W'; RequiredVersion = '9.0' }; Import-Module -FullyQualifiedName @{ ModuleName = 'W'; ModuleVersion = '1.0' } -PassThru }
S 'fqn positional' { Import-Module @{ ModuleName = 'W'; ModuleVersion = '1.0' } -PassThru }
S 'assembly' { Import-Module ([psobject].Assembly) -PassThru | ForEach-Object Name }
S 'moduleinfo dynamic' { New-Module -Name Dyn { function Get-Dyn { 'dyn' } } | Import-Module -PassThru; Get-Dyn }
S 'versions' { Import-Module W -Version 1.1 -PassThru; Import-Module W -RequiredVersion 1.1; Import-Module W -MaximumVersion 1.* -Force -PassThru }
S 'prefix' { Import-Module W -Prefix Zz; Get-ZzW }
S 'select' { Import-Module W -Function Get-W -Alias gw -Variable exported; [bool](Get-Command Set-W2 -ea Ignore -Module W) }
S 'noclobber' { function Get-W { 'mine' }; Import-Module W -NoClobber; Get-W }
S 'abbrev' { Import-Module W -Al gw -No -Pa -Fo }
S 'bad set' { Import-Module W -Assembly ([psobject].Assembly) }
S 'empty name' { Import-Module '' }
S 'null name' { Import-Module $null }
S 'wildcard' { Import-Module W* -PassThru }
S 'path' { Import-Module (Join-Path $Modules 'W/W.psm1') -PassThru; Push-Location $Modules; Import-Module ./Args/Args.psm1 -PassThru; Pop-Location }
S 'from module' { Import-Module Outer; Get-Outer; Test-Path function:Get-W; Import-Inside; [bool](Get-Module Args); Import-InsideG; Get-X }
S 'alias ipmo' { ipmo W; Get-W }
S 'splat' { $h = @{ Name = 'W'; PassThru = $true }; Import-Module @h }
S 'break in caller loop' { foreach ($i in 1..3) { Import-Module W -PassThru | Select-Object -First 1; "i$i" } }
S 'variables left' { $before = (Get-Variable).Name; Import-Module Args; (Get-Variable).Name | Where-Object { $_ -notin $before } }
S 'winps' { Import-Module W -UseWindowsPowerShell -MinimumVersion 99.0 }
S 'dollar qmark in module' { Import-Module W; $LASTEXITCODE; $? }
S 'callstack' { Import-Module Args; Get-Caller }

S 'direct 3>&1' { Import-Module Vars 3>&1 | ForEach-Object { "got $($_.GetType().Name)" } }
S 'direct *>&1' { Import-Module Vars -Verbose *>&1 | ForEach-Object { "got $($_.GetType().Name)" } }
S 'direct 6>&1' { Import-Module Vars 6>&1 | ForEach-Object { "got $($_.GetType().Name)" } }
S 'direct 3>null' { Import-Module Vars 3>$null }
S 'direct 2>&1 err' { Import-Module Err 2>&1 | ForEach-Object { "got $($_.GetType().Name) $($_.InvocationInfo.MyCommand) $($_.InvocationInfo.ScriptLineNumber)" } }
S 'direct 2>null' { Import-Module Nope 2>$null; "$?" }
S 'inner pref' { $WarningPreference = 'SilentlyContinue'; Import-Module Vars }
S 'WarningAction silent' { Import-Module Vars -WarningAction SilentlyContinue }
S 'WarningAction stop' { Import-Module Vars -WarningAction Stop; 'after' }
S 'err position' { Import-Module Err; $Error | ForEach-Object { "$($_.InvocationInfo.MyCommand) $([IO.Path]::GetFileName("$($_.InvocationInfo.ScriptName)")):$($_.InvocationInfo.ScriptLineNumber):$($_.InvocationInfo.OffsetInLine)" } }
S 'position, several on a line' { $null = 1; Import-Module Nope, Nope2 -Force }
S 'position, several lines' {
    Import-Module `
        -Name Nope `
        -Force
}
S 'position in a pipeline' { 'Nope' | Import-Module }
S 'position in Invoke-Expression' { Invoke-Expression 'Import-Module Nope' }
S 'position in a created block' { & ([scriptblock]::Create("`nImport-Module Nope")) }
S 'job' { (Start-ThreadJob { param($n) Import-Module $n -PassThru } -ArgumentList W | Receive-Job -Wait -AutoRemoveJob).Name }
S 'nothing declared' { $before = (Get-Variable).Name; Import-Module W -Function Get-W; @((Get-Variable).Name | Where-Object { $_ -notin $before }) -join ',' }
# The test takes output without this line for a process that ended early.
'=== finished'
