# Dot-sourced by the Contained*.Tests.ps1 files. No test double: the real Policy and Runtime components and real MXC
# containers. CollectAudit.ps1 imports the module and keeps the audit records in $auditRecords, off this computer's log.
. "$PSScriptRoot/../../Runtime/tests/CollectAudit.ps1"
. "$PSScriptRoot/TypedHost.ps1"

# A folder for the test, with a secret outside it that no policy grants.
function New-Sandbox([string] $Root) {
    $work = (New-Item -ItemType Directory (Join-Path $Root "work-$([guid]::NewGuid().ToString('n').Substring(0, 6))")).FullName
    $secret = Join-Path $Root "secret-$([guid]::NewGuid().ToString('n').Substring(0, 6)).txt"
    Set-Content $secret 'TOPSECRET'
    $policy = New-MxcPolicy -Name ContainedTest -ForPowerShell | Add-MxcFileRule -ReadWrite $work
    [pscustomobject]@{ Work = $work; Secret = $secret; Policy = $policy }
}
$pwshExe = Join-Path $PSHOME ($IsWindows ? 'pwsh.exe' : 'pwsh')
