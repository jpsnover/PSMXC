function Get-State {
    [pscustomobject]@{
        Location = "$PWD"; Cwd = [Environment]::CurrentDirectory; Mode = $env:MXC_T_MODE; Token = $env:MXC_T_TOKEN; Own = $env:MXC_T_OWN
        Culture = "$([cultureinfo]::CurrentCulture)"; UICulture = "$([cultureinfo]::CurrentUICulture)"; Width = $Host.UI.RawUI.BufferSize.Width; Height = $Host.UI.RawUI.WindowSize.Height
        Shared = $global:mxcShared; HasShared = Test-Path variable:global:mxcShared; WhatIf = $WhatIfPreference; Confirm = "$ConfirmPreference"; Error = "$ErrorActionPreference"
    }
}
function Write-Message { Write-Verbose v; Write-Debug d; Write-Warning w; Write-Error e; 'after' }
function Write-Each { [CmdletBinding()] param([Parameter(ValueFromPipeline)] $InputObject) process { Write-Verbose "$InputObject" } }
function Set-Exit { [CmdletBinding()] param([Parameter(ValueFromPipeline)] $InputObject, [int] $Code) process { $global:LASTEXITCODE = $Code } }
function Set-State([string] $Path, [hashtable] $Variables = @{}) { if ($Path) { Set-Location $Path }; foreach ($k in $Variables.Keys) { [Environment]::SetEnvironmentVariable($k, $Variables[$k]) }; 'set' }
function Remove-It { [CmdletBinding(SupportsShouldProcess)] param() if ($PSCmdlet.ShouldProcess('it')) { 'removed' } else { 'kept' } }
function Wait-Forever { 'started'; while ($true) { } }
# The process goes away while the engine is interrupting the command.
function Wait-AndDie { 'started'; try { while ($true) { } } finally { [Environment]::Exit(7) } }

function Set-LinkedLocation([string] $Link, [string] $Target) { if (-not (Test-Path $Link)) { $null = New-Item -ItemType SymbolicLink -Path $Link -Value $Target }; Set-Location $Link; "$PWD" }
function Write-Tagged { [CmdletBinding()] param([string[]] $Tag, [string] $Source) $r = [Management.Automation.InformationRecord]::new('the location is now /x.', $Source); $r.Tags.AddRange($Tag); $PSCmdlet.WriteInformation($r) }
