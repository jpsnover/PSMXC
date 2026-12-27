# Dot-source this instead of importing the module in any test that starts a container. The launcher writes a record of
# every start to the system log, and this process then keeps them in $auditRecords instead. Only Audit.Tests.ps1 writes to
# the real log.
Import-Module $env:MXC_TEST_MODULE
$auditLog = [Microsoft.PowerShell.Mxc.MxcServices]::Get[Microsoft.PowerShell.Mxc.IMxcLauncher]().GetType().Assembly.GetType('Microsoft.PowerShell.Mxc.Runtime.AuditLog')
$auditWriter = $auditLog.GetProperty('Writer', [Reflection.BindingFlags]'Static, NonPublic')
$auditRecords = $auditWriter.GetValue($null).Target -as [Collections.Concurrent.ConcurrentQueue[string]]
if (-not $auditRecords) {
    $auditRecords = [Collections.Concurrent.ConcurrentQueue[string]]::new()
    # Not a script block: containers are started on threads that have no runspace to run one.
    $auditWriter.SetValue($null, [Delegate]::CreateDelegate([Action[string]], $auditRecords, 'Enqueue'))
}
