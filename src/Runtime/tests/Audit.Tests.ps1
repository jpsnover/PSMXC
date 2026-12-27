# Every container that starts is recorded once, with the hash of its policy (docs/design.md D46). Real containers.
BeforeAll {
    . "$PSScriptRoot/Helpers.ps1"; $flags = [Reflection.BindingFlags]'Static, NonPublic'
    $policies = [Microsoft.PowerShell.Mxc.MxcServices]::Get[Microsoft.PowerShell.Mxc.IMxcPolicyService](); $collector = $auditWriter.GetValue($null)
    $old = $env:XDG_CACHE_HOME, $env:XDG_CONFIG_HOME, $env:LOCALAPPDATA; $store = New-Work store
    if ($IsWindows) { $env:LOCALAPPDATA = $store } else { $env:XDG_CACHE_HOME = $env:XDG_CONFIG_HOME = $store }
    # A name of its own for each test, which tells its records from those of a container that another one left to the pool.
    function New-Named { New-SessionPolicy "Audit$([guid]::NewGuid().ToString('n').Substring(0, 8))" }
    function Get-Records($Policy) { , @($auditRecords.ToArray() -like "*policy=`"$($Policy.Name)`"*") }
    function Get-Line([string] $Kind, $Policy, $Id, [string] $Executable = $pwsh, [string] $More = '') { "MXC launch: kind=$Kind policy=`"$($Policy.Name)`" hash=$($policies.GetHash($Policy)) containment=$($Policy.Containment) pid=$Id executable=`"$Executable`"$More" }
    function Get-Exit($Process) { try { $Process.WaitForExitAsync().Wait(30000) | Should -BeTrue; $Process.WaitForExitAsync().Result } finally { $Process.Dispose() } }
    function New-Exit($Policy, [hashtable] $Set = @{}) { New-Request $Policy "`"$pwsh`" -NoProfile -NonInteractive -Command `"exit 7`"" $Policy.ReadWritePaths[0] 60000 $Set }
}
AfterAll { $env:XDG_CACHE_HOME, $env:XDG_CONFIG_HOME, $env:LOCALAPPDATA = $old }

Describe 'One record is written for' {
    BeforeEach { $p = New-Named }
    It 'a session, when it starts and not before, however often it is used' {
        $s = New-MxcSession $p; $s.AddModule($Gadgets); (Get-Records $p).Count | Should -Be 0
        try { 1..3 | ForEach-Object { $null = Get-Output $s (New-Stage Get-Simple) }; Get-Records $p | Should -BeExactly (Get-Line Session $s.Policy $s.ProcessId) } finally { $s.Dispose() }
    }
    It 'a contained import' {
        $m = Import-MxcModule $Gadgets -MxcPolicy $p -PassThru -WarningAction SilentlyContinue
        try { $null = Get-Simple; $null = Get-Simple; Get-Records $p | Should -BeExactly (Get-Line Session $m.MxcSession.Policy $m.MxcSession.ProcessId) } finally { Remove-Module Gadgets -Force }
    }
    It 'each container of a warm pool, and none for the session that takes it' {
        function Wait-Records([int] $Count) { for ($n = 0; $n -lt 400 -and (Get-Records $p).Count -lt $Count; $n++) { Start-Sleep -Milliseconds 50 } }
        Set-MxcWarmPool $p 1; Wait-Records 1
        try {
            $s = New-MxcSession $p; $s.AddModule($Gadgets); $null = Get-Output $s (New-Stage Get-Simple); Wait-Records 2; Start-Sleep 1
            $r = Get-Records $p; $r.Count | Should -Be 2; $r[0] | Should -BeExactly (Get-Line Warm $p $s.ProcessId); $r[1] | Should -BeLike 'MXC launch: kind=Warm *'; $r[1] | Should -Not -Be $r[0]
        } finally { Set-MxcWarmPool $p 0; $s.Dispose() }
    }
    It 'each of the two containers that Measure-MxcStartup starts' {
        $null = Measure-MxcStartup $p -Count 1; $r = Get-Records $p; $r.Count | Should -Be 2; $r | Should -BeLike "MXC launch: kind=Measure * hash=$($policies.GetHash($p)) * executable=`"$pwsh`""; $r[0] | Should -Not -Be $r[1]
    }
    It 'a process, without its arguments' {
        $q = New-MxcPolicy -Name $p.Name -ForPowerShell | Add-MxcFileRule -ReadWrite $p.ReadWritePaths[0]
        Start-MxcProcess pwsh '-NoProfile', '-Command', '"SECRET-ARGUMENT"' -MxcPolicy $q -Wait -WorkingDirectory $p.ReadWritePaths[0] -RedirectStandardOutput (Join-Path $p.ReadWritePaths[0] out.txt)
        Get-Content (Join-Path $p.ReadWritePaths[0] out.txt) | Should -Be SECRET-ARGUMENT
        $r = Get-Records $p; $r.Count | Should -Be 1; $r[0] | Should -BeLike "MXC launch: kind=Process * hash=$($policies.GetHash($q)) * executable=`"$pwsh`""; "$auditRecords" | Should -Not -Match SECRET
    }
    It 'a caller that says neither what it is for nor which program it is' {
        $x = $launcher.Start((New-Exit $p)); $id = $x.Id; Get-Exit $x | Should -Be 7; Get-Records $p | Should -BeExactly (Get-Line - $p $id -)
    }
    It 'a launch that is not fully enforced, and says so' {
        $x = $launcher.Start((New-Exit $p @{ AllowUnenforced = $true; Kind = 'Mine'; Executable = 'it' })); $id = $x.Id; Get-Exit $x | Should -Be 7; Get-Records $p | Should -BeExactly (Get-Line Mine $p $id it ' allowUnenforced=true')
    }
}

Describe 'No record is written for' {
    It 'a launch that is refused by <Name>' -ForEach @(
        @{ Name = 'this module'; Id = 'MxcWorkingDirectoryNotGranted'; Do = { $launcher.Start((New-ServerRequest $p (New-Work other))) } }
        @{ Name = 'MXC'; Id = 'MxcPolicyRejected'; Do = { $p.ExtensionJson['runtimeConfig'] = '{"a":5}'; $launcher.Start((New-ServerRequest $p $p.ReadWritePaths[0] @{ AllowUnenforced = $true })) } }
        @{ Name = 'a session'; Id = 'MxcPwshNotGranted'; Do = { $null = $p.ReadOnlyPaths.Remove($PSHOME); (New-MxcSession $p).EnsureStarted() } }) {
        $p = New-Named; $before = $auditRecords.Count; (Get-MxcError $Do).ErrorId | Should -Be $Id; (Get-Records $p).Count | Should -Be 0; $auditRecords.Count | Should -Be $before
    }
}

Describe 'A record that cannot be written' {
    BeforeEach { $p = New-Named; $told = [Collections.Generic.List[string]]::new(); $tell = [Action[string]] { param($m) $told.Add("$([Threading.Thread]::CurrentThread.ManagedThreadId) $m") } }
    AfterEach { $auditWriter.SetValue($null, $collector) }
    It 'is reported to the caller on its own thread, and the launch goes on' {
        $auditWriter.SetValue($null, [Action[string]] { throw 'log is down' }); Get-Exit $launcher.Start((New-Exit $p @{ AuditFailed = $tell })) | Should -Be 7
        $told.Count | Should -Be 1; $told[0] | Should -BeLike "$([Threading.Thread]::CurrentThread.ManagedThreadId) *could not be written to the system log*log is down*"
    }
    It 'does not stop a launch whose caller asks for no report, or fails itself when it is told' {
        $auditWriter.SetValue($null, [Action[string]] { throw 'log is down' }); foreach ($set in @{}, @{ AuditFailed = [Action[string]] { throw 'cannot tell either' } }) { Get-Exit $launcher.Start((New-Exit $p $set)) | Should -Be 7 }
    }
    It 'for want of the hash is written without it, and that is reported' {
        Add-Type 'public class NoHash : System.Reflection.DispatchProxy { protected override object Invoke(System.Reflection.MethodInfo m, object[] a) => throw new System.InvalidOperationException("no hash"); }'
        $auditLog.GetMethod('Write', $flags).Invoke($null, @((New-Exit $p @{ AuditFailed = $tell; Kind = 'Mine' }), [Reflection.DispatchProxy]::Create[Microsoft.PowerShell.Mxc.IMxcPolicyService, NoHash](), 5))
        $r = Get-Records $p; $r.Count | Should -Be 1; $r[0] | Should -BeLike 'MXC launch: kind=Mine * hash=- * pid=5 *'; $told.Count | Should -Be 1; $told[0] | Should -BeLike '*could not be hashed*'
    }
    It 'for want of a syslog is reported, and the launch goes on (syslog exists on Linux and macOS only)' -Skip:$IsWindows {
        $path = $auditLog.GetProperty('SyslogPath', $flags); $usual = $path.GetValue($null); $path.SetValue($null, '/nonexistent/log')
        try { $auditWriter.SetValue($null, [Delegate]::CreateDelegate([Action[string]], $auditLog.GetMethod('WriteToOperatingSystem', $flags))); Get-Exit $launcher.Start((New-Exit $p @{ AuditFailed = $tell })) | Should -Be 7; $told.Count | Should -Be 1 } finally { $path.SetValue($null, $usual) }
    }
}

Describe 'The text of a record' {
    It 'is one line, in which no name can imitate a field' {
        $p = New-Named; $name = $p.Name; $p.Name = "$name`" hash=0`r`nMXC launch:$([char]27)[2K"
        $auditLog.GetMethod('Write', $flags).Invoke($null, @((New-Exit $p @{ Kind = "a`nb"; Executable = 'c"d'; Permissive = $true }), $policies, 5))
        $r = @($auditRecords.ToArray() -like "*$name*"); $r.Count | Should -Be 1; $r[0] | Should -Not -Match '[\x00-\x1f\x7f]'
        $r[0] | Should -BeExactly "MXC launch: kind=a?b policy=`"${name}? hash=0??MXC launch:?[2K`" hash=$($policies.GetHash($p)) containment=$($p.Containment) pid=5 executable=`"c?d`" permissive=true"
    }
}

# The only test that writes to the log of this computer.
Describe 'The log of the operating system' {
    BeforeAll { $auditWriter.SetValue($null, [Delegate]::CreateDelegate([Action[string]], $auditLog.GetMethod('WriteToOperatingSystem', $flags))) }
    AfterAll { $auditWriter.SetValue($null, $collector) }
    It 'gets the record: <Log>' -ForEach @{ Log = $IsWindows ? 'the Windows PowerShell event log' : 'syslog' } {
        $p = New-Named; $told = [Collections.Generic.List[string]]::new(); $x = $launcher.Start((New-Exit $p @{ Kind = 'Mine'; Executable = $pwsh; AuditFailed = [Action[string]] { param($m) $told.Add($m) } })); $line = Get-Line Mine $p $x.Id; $null = Get-Exit $x
        $told | Should -BeNullOrEmpty
        for ($n = 0; $n -lt 50 -and -not $found; $n++) {
            # Windows has no message template for this id, so the text is in the event's data and not in its message.
            $found = if ($IsWindows) { Get-WinEvent -FilterHashtable @{ LogName = 'Windows PowerShell'; Id = 4200 } -MaxEvents 50 -ErrorAction Ignore | ForEach-Object { "$($_.Properties.Value)" } | Where-Object { $_ -match $p.Name } }
            elseif ($IsMacOS) { /usr/bin/log show --last 1m --predicate "eventMessage CONTAINS '$($p.Name)'" --style compact | Where-Object { $_ -match 'MXC launch' } }
            else { journalctl -q --no-pager -o cat -t powershell-mxc --since '-1min' 2>$null | Where-Object { $_ -match $p.Name } }
            if (-not $found) { Start-Sleep -Milliseconds 100 }
        }
        @($found).Count | Should -Be 1; "$found" | Should -BeLike "*$line*"
    }
}
