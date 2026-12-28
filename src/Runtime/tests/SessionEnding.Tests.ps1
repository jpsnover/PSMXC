
BeforeAll {
    . "$PSScriptRoot/Helpers.ps1"; $flags = [Reflection.BindingFlags]'Instance,Static,Public,NonPublic'
    # Ends the container only after a wait, as a busy computer does.
    Add-Type 'public class SlowEnd : System.Reflection.DispatchProxy { public object Real; public int Wait; public System.Threading.ManualResetEventSlim Ending = new(); protected override object Invoke(System.Reflection.MethodInfo m, object[] a) { if (m.Name == "Dispose") { Ending.Set(); System.Threading.Thread.Sleep(Wait); } return m.Invoke(Real, a); } }'
    # A session whose server has exited with code 4, and whose container is still being ended.
    function New-EndingSession([int] $Wait) {
        $s = New-TestSession; $s.EnsureStarted()
        $server = $s.GetType().GetField('_server', $flags).GetValue($s); $process = $server.GetType().GetProperty('Process', $flags)
        $slow = [Reflection.DispatchProxy]::Create[Microsoft.PowerShell.Mxc.IMxcProcess, SlowEnd](); $slow.Real = $process.GetValue($server); $slow.Wait = $Wait; $process.SetValue($server, $slow)
        $null = Start-Stage $s (New-Stage Stop-Server)
        if (-not $slow.Ending.Wait(20000)) { throw 'The session did not begin to end.' }
        $s
    }
}

Describe 'A call that comes while the container of a broken session is still being ended' {
    It 'says why the session ended' {
        $s = New-EndingSession 2000
        try {
            $s.State | Should -Be Broken; $e = Get-MxcError { Start-Stage $s (New-Stage Get-Simple) }
            $e.ErrorId | Should -Be MxcSessionBroken; $e.Message | Should -BeLike '*Why it ended: *exit code 4*'; $e.InnerException.ErrorId | Should -Be MxcServerFailed
        } finally { $s.Dispose() }
    }
    It 'does not wait for ever, and says that the reason is not known yet' {
        $limit = $sessions.GetType().Assembly.GetType('Microsoft.PowerShell.Mxc.Runtime.MxcSession').GetProperty('EndLimit', $flags); $usual = $limit.GetValue($null); $s = $null
        try {
            $limit.SetValue($null, [TimeSpan]::FromMilliseconds(200)); $s = New-EndingSession 6000
            $watch = [Diagnostics.Stopwatch]::StartNew(); $e = Get-MxcError { Start-Stage $s (New-Stage Get-Simple) }; $watch.Elapsed.TotalSeconds | Should -BeLessThan 5
            $e.ErrorId | Should -Be MxcSessionBroken; $e.Message | Should -BeLike '*still being ended*Get-MxcContainer*'
        } finally { $limit.SetValue($null, $usual); if ($s) { $s.Dispose() } }
    }
}
