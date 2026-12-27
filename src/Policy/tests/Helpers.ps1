# Shared by the Policy tests. Dot-source it from BeforeAll.
Import-Module $env:MXC_TEST_MODULE
$script:Service = [Microsoft.PowerShell.Mxc.MxcServices]::Get[Microsoft.PowerShell.Mxc.IMxcPolicyService]()

# The named store is redirected so no test touches the real user or machine policies.
function Set-TestStore([string] $Root) {
    $store = [Microsoft.PowerShell.Mxc.MergeMxcPolicyCommand].Assembly.GetType('Microsoft.PowerShell.Mxc.PolicyStore', $true)
    $flags = [Reflection.BindingFlags]'NonPublic,Static'
    $store.GetProperty('UserRootOverride', $flags).SetValue($null, (Join-Path $Root user))
    $store.GetProperty('MachineRootOverride', $flags).SetValue($null, (Join-Path $Root machine))
}

function New-Folder([string] $Path) { (New-Item -ItemType Directory $Path -Force).FullName }

# The real path of a folder: on macOS $TestDrive is reached through a link.
function New-TestRoot([string] $Name) { New-Folder (Join-Path $TestDrive $Name) }

# Test double for the one thing Policy asks of Runtime. It cannot launch anything.
function Register-TestLauncher([string] $Pwsh) {
    $launcher = & ([scriptblock]::Create(@'
param($pwsh)
class MxcTestLauncher : Microsoft.PowerShell.Mxc.IMxcLauncher {
    [string] $Pwsh
    [Microsoft.PowerShell.Mxc.IMxcProcess] Start([Microsoft.PowerShell.Mxc.MxcLaunchRequest] $request) { throw 'The test double never launches.' }
    [string] ResolveContainedPwsh() { return $this.Pwsh }
}
[MxcTestLauncher]@{ Pwsh = $pwsh }
'@)) $Pwsh
    [Microsoft.PowerShell.Mxc.MxcServices]::Register[Microsoft.PowerShell.Mxc.IMxcLauncher]($launcher)
}

# Runs a script with the module seeing a link at $PretendLink, where there is nothing on disk. For targets no real link
# may have, such as a whole disk: a test that is ended early leaves its links behind.
function Invoke-WithPretendLink([string] $PretendLink, [string] $PretendTarget, [scriptblock] $PretendRun) {
    $assembly = [Microsoft.PowerShell.Mxc.MergeMxcPolicyCommand].Assembly
    $flags = [Reflection.BindingFlags]'NonPublic,Public,Static'
    $full = [IO.Path]::GetFullPath($PretendLink)
    # Told by the folder's real path too, which on macOS is not the path that $TestDrive gives.
    $physical = $assembly.GetType('Microsoft.PowerShell.Mxc.PathRules', $true).GetMethod('Physical', $flags)
    $folder = $physical.Invoke($null, [object[]]@([IO.Path]::GetDirectoryName($full), $null))
    $told = [Collections.Generic.Dictionary[string, string]]::new()
    $told[$full] = [IO.Path]::GetFullPath($PretendTarget)
    $told[[IO.Path]::Combine($folder, [IO.Path]::GetFileName($full))] = $told[$full]
    $pretended = $assembly.GetType('Microsoft.PowerShell.Mxc.LinkLookups', $true).GetProperty('Pretended', $flags)
    try { $pretended.SetValue($null, $told); & $PretendRun }
    finally { $pretended.SetValue($null, $null) }
}

function ConvertTo-Hashtable($Json) { $Json | ConvertFrom-Json -AsHashtable -Depth 20 }

# Asserts that a script is refused with this ErrorId and that the message names the field.
function Assert-Refused([scriptblock] $Script, [string] $ErrorId, [string] $Field) {
    $caught = $null
    try { & $Script | Out-Null } catch { $caught = $_ }
    $caught | Should -Not -BeNullOrEmpty -Because 'the input must be refused'
    $exception = $caught.Exception
    while ($exception -and $exception -isnot [Microsoft.PowerShell.Mxc.MxcException]) { $exception = $exception.InnerException }
    $exception | Should -Not -BeNullOrEmpty -Because "an MxcException was expected, not: $caught"
    if ($ErrorId) { $exception.ErrorId | Should -Be $ErrorId }
    if ($Field) { $exception.Message | Should -BeLike "*$([WildcardPattern]::Escape($Field))*" }
}
