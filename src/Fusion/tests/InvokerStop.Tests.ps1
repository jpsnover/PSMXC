BeforeAll {
    . $PSScriptRoot/Common.ps1
    $PSMxcFusionPreference = 'None'
    $s = [TestSession]::new('BuildTools', $WidgetsPath)
    $proxy = Import-TestProxy $s
}
AfterAll { Remove-Module Widgets -Force -ErrorAction Ignore; $s.Dispose() }

Describe 'Stopping' {
    BeforeEach { $s.Reset() }

    It 'stops an endless command when Select-Object has enough' {
        (Get-Widget -Endless | Select-Object -First 2).Name | Should -Be w1, w2
        $i = @($s.Invocations)[0]; $i.Stopped, $i.Disposed | Should -Be $true, $true
    }
    It 'stops the container when the caller''s pipeline is stopped (Ctrl-C)' {
        $rs = [runspacefactory]::CreateRunspace([initialsessionstate]::CreateDefault2()); $rs.Open()
        $ps = [powershell]::Create($rs)
        $bind = [Microsoft.PowerShell.Mxc.MxcProxyBinding]::new($s, 'Widgets', $WidgetsPath)
        $null = $ps.AddScript('param($module, $mxc, $bind) Import-Module $mxc; $m = Import-Module $module -PassThru; [Microsoft.PowerShell.Mxc.MxcProxyModules]::Bind($m, $bind); Measure-Widget -Number 1 | Out-Null; Get-Widget -Endless | Out-Null').AddArgument($proxy.Path).AddArgument($env:MXC_TEST_MODULE).AddArgument($bind)
        $run = $ps.BeginInvoke()
        $deadline = [datetime]::Now.AddSeconds(20)
        while ($s.Sent -notcontains 'Get-Widget' -and [datetime]::Now -lt $deadline) { Start-Sleep -Milliseconds 20 }
        $ps.Stop()
        $i = @($s.Invocations)[-1]; $i.Stopped, $i.Disposed | Should -Be $true, $true
        $ps.Dispose(); $rs.Dispose()
    }
    It 'can be stopped while it waits for an input that never finishes (-PipelineVariable)' {
        $seen = [Collections.Concurrent.ConcurrentQueue[object]]::new()
        $ps = [powershell]::Create()
        $bind = [Microsoft.PowerShell.Mxc.MxcProxyBinding]::new($s, 'Widgets', $WidgetsPath)
        $null = $ps.AddScript('param($module, $mxc, $bind, $seen) Import-Module $mxc; $m = Import-Module $module -PassThru; [Microsoft.PowerShell.Mxc.MxcProxyModules]::Bind($m, $bind); 1..3 | ForEach-Object { $seen.Enqueue($_); $_ } -PipelineVariable n | Wait-Widget').AddArgument($proxy.Path).AddArgument($env:MXC_TEST_MODULE).AddArgument($bind).AddArgument($seen)
        $null = $ps.BeginInvoke()
        $deadline = [datetime]::Now.AddSeconds(20)
        while ($seen.Count -eq 0 -and [datetime]::Now -lt $deadline) { Start-Sleep -Milliseconds 20 }
        Start-Sleep -Milliseconds 300
        $seen.Count | Should -Be 1    # the second one has to wait
        $sw = [Diagnostics.Stopwatch]::StartNew(); $ps.Stop()
        $sw.ElapsedMilliseconds | Should -BeLessThan 4000
        $ps.InvocationStateInfo.State | Should -Be Stopped
        $ps.Dispose()
    }
    It 'can be stopped while the container is still starting' {
        $slow = [TestSession]::new('Slow', $WidgetsPath); $slow.StartDelay = 8000
        $ps = [powershell]::Create()
        $bind = [Microsoft.PowerShell.Mxc.MxcProxyBinding]::new($slow, 'Widgets', $WidgetsPath)
        $null = $ps.AddScript('param($module, $mxc, $bind) Import-Module $mxc; $m = Import-Module $module -PassThru; [Microsoft.PowerShell.Mxc.MxcProxyModules]::Bind($m, $bind); $ready.Set(); Get-Widget').AddArgument($proxy.Path).AddArgument($env:MXC_TEST_MODULE).AddArgument($bind)
        $ready = [Threading.ManualResetEventSlim]::new(); $ps.Runspace.SessionStateProxy.SetVariable('ready', $ready)
        $null = $ps.BeginInvoke(); $ready.Wait(15000) | Should -BeTrue; Start-Sleep -Milliseconds 200
        $sw = [Diagnostics.Stopwatch]::StartNew(); $ps.Stop()
        $sw.ElapsedMilliseconds | Should -BeLessThan 4000
        $slow.Sent.Count | Should -Be 0
    }
}
