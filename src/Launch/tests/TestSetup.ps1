# Dot-sourced by the Launch tests: imports the staged module and replaces the other components with test doubles.
$module = Import-Module $env:MXC_TEST_MODULE -PassThru
$contracts = Join-Path (Split-Path $env:MXC_TEST_MODULE) 'Microsoft.PowerShell.Mxc.Contracts.dll'
if (-not ('MxcLaunchTests.TestLauncher' -as [type])) {
    # -IgnoreWarnings: CS1701, because the module targets .NET 8 and the test pwsh runs a newer one.
    Add-Type -IgnoreWarnings -WarningAction SilentlyContinue -Path "$PSScriptRoot/TestDoubles.cs" -ReferencedAssemblies @($contracts, 'System.Management.Automation',
        'System.Diagnostics.Process', 'System.ComponentModel.Primitives', 'System.Linq', 'System.Collections',
        'System.Runtime', 'System.Security.Cryptography', 'System.Text.Encoding.Extensions', 'System.IO.FileSystem',
        'System.Collections.Specialized', 'System.Threading', 'System.Threading.Tasks', 'System.Memory')
}
$mxc = [pscustomobject]@{
    Policies = [MxcLaunchTests.TestPolicyService]::new()
    Launcher = [MxcLaunchTests.TestLauncher]::new()
    Remoting = [MxcLaunchTests.TestRemoting]::new()
}
$mxc.Launcher.Pwsh = Join-Path $PSHOME ($IsWindows ? 'pwsh.exe' : 'pwsh')
[Microsoft.PowerShell.Mxc.MxcServices]::Register[Microsoft.PowerShell.Mxc.IMxcPolicyService]($mxc.Policies)
[Microsoft.PowerShell.Mxc.MxcServices]::Register[Microsoft.PowerShell.Mxc.IMxcLauncher]($mxc.Launcher)
[Microsoft.PowerShell.Mxc.MxcServices]::Register[Microsoft.PowerShell.Mxc.IMxcRemotingService]($mxc.Remoting)

# A policy granting $Path, with UI allowed so that pwsh may start.
function New-TestPolicy([string[]] $Path, [string[]] $ReadOnly, [string] $Name = 'TestPolicy') {
    $policy = [Microsoft.PowerShell.Mxc.MxcPolicy]::new()
    $policy.Name = $Name
    $policy.UiDisable = $false
    foreach ($p in $Path) { if ($p) { $policy.ReadWritePaths.Add((Get-Item -LiteralPath $p).FullName) } }
    foreach ($p in $ReadOnly) { if ($p) { $policy.ReadOnlyPaths.Add((Get-Item -LiteralPath $p).FullName) } }
    $policy
}

function New-TestDenial([string] $Resource, [string] $Type = 'file', [string] $Access = 'read') {
    [Microsoft.PowerShell.Mxc.MxcDenial]::new($Resource, $Type, $Access, 42, $null)
}

# Returns the terminating error of a script block, or fails the test when there is none.
function Get-TerminatingError([scriptblock] $Script) {
    try { $null = & $Script } catch { return $_ }
    throw "Expected a terminating error from: $Script"
}

. "$PSScriptRoot/TypedHost.ps1"
