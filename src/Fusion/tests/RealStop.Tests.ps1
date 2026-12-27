# Ctrl-C, and what the policy forbids, with a real container.
BeforeAll {
    . $PSScriptRoot/Common.ps1
    $s = New-RealSession
    $proxy = Import-TestProxy $s
    $bind = [Microsoft.PowerShell.Mxc.MxcProxyBinding]::new($s, 'Widgets', $WidgetsPath)
}
AfterAll { Remove-Module Widgets -Force -ErrorAction Ignore; $s.Dispose() }

Describe 'Stopping in a real container' {
    It 'stops <Name> on Ctrl-C and leaves the session usable' -ForEach @(
        @{ Name = 'an unfused call'; Preference = 'None'; Text = 'Get-Widget -Endless' }
        @{ Name = 'a fused run'; Preference = 'Proxies'; Text = 'Get-Widget -Endless | Set-Widget' }
        @{ Name = 'a call that waits for each input'; Preference = 'None'; Text = 'Get-Widget -Endless -PipelineVariable n | Set-Widget' }
        @{ Name = 'Invoke-MxcPipeline'; Preference = 'None'; Text = 'Invoke-MxcPipeline { Get-Widget -Endless | Set-Widget }' }
    ) {
        $s.EnsureStarted()
        $seen = [Collections.Concurrent.ConcurrentQueue[object]]::new()
        $ps = [powershell]::Create()
        $null = $ps.AddScript("param(`$module, `$mxc, `$bind, `$seen, `$PSMxcFusionPreference) Import-Module `$mxc; `$m = Import-Module `$module -PassThru; [Microsoft.PowerShell.Mxc.MxcProxyModules]::Bind(`$m, `$bind); $Text | ForEach-Object { `$seen.Enqueue(1) }")
        foreach ($a in $proxy.Path, $env:MXC_TEST_MODULE, $bind, $seen, $Preference) { $null = $ps.AddArgument($a) }
        $run = $ps.BeginInvoke()
        $deadline = [datetime]::Now.AddSeconds(20)
        while ($seen.Count -lt 5 -and [datetime]::Now -lt $deadline) { Start-Sleep -Milliseconds 20 }
        $seen.Count | Should -BeGreaterThan 4 -Because "$($ps.Streams.Error.ReadAll())"
        $sw = [Diagnostics.Stopwatch]::StartNew(); $ps.Stop()
        $sw.ElapsedMilliseconds | Should -BeLessThan 4000
        $ps.InvocationStateInfo.State | Should -Be Stopped
        $ps.Dispose()
        (Get-Widget -Count 1).Name | Should -Be w1
        $s.State | Should -Be Open
    }
}

Describe 'An input that never finishes in a real container' {
    It 'can be stopped with Ctrl-C while the caller waits for it' {
        $s.EnsureStarted()
        $seen = [Collections.Concurrent.ConcurrentQueue[object]]::new()
        $ps = [powershell]::Create()
        $null = $ps.AddScript('param($module, $mxc, $bind, $seen) Import-Module $mxc; $m = Import-Module $module -PassThru; [Microsoft.PowerShell.Mxc.MxcProxyModules]::Bind($m, $bind); 1..3 | ForEach-Object { $seen.Enqueue($_); $_ } -PipelineVariable n | Wait-Widget')
        foreach ($a in $proxy.Path, $env:MXC_TEST_MODULE, $bind, $seen) { $null = $ps.AddArgument($a) }
        $null = $ps.BeginInvoke()
        $deadline = [datetime]::Now.AddSeconds(20)
        while ($seen.Count -eq 0 -and [datetime]::Now -lt $deadline) { Start-Sleep -Milliseconds 20 }
        Start-Sleep -Milliseconds 300
        $seen.Count | Should -Be 1    # the second one has to wait
        $sw = [Diagnostics.Stopwatch]::StartNew(); $ps.Stop()
        $sw.ElapsedMilliseconds | Should -BeLessThan 4000
        $ps.Dispose()
        (Get-Widget -Count 1).Name | Should -Be w1    # the session is usable again
        $s.State | Should -Be Open
    }
}

Describe 'A slow command with -PipelineVariable in a real container' {
    It 'can be stopped with Ctrl-C while the next command waits for its turn' {
        $s.EnsureStarted()
        $seen = [Collections.Concurrent.ConcurrentQueue[object]]::new()
        $ps = [powershell]::Create()
        # The first command keeps the session busy for 100 seconds, so the second one cannot start on its first input.
        $null = $ps.AddScript('param($module, $mxc, $bind, $seen) Import-Module $mxc; $m = Import-Module $module -PassThru; [Microsoft.PowerShell.Mxc.MxcProxyModules]::Bind($m, $bind); Get-Widget -Count 500 -Delay 200 -PipelineVariable n | ForEach-Object { $seen.Enqueue(1); $_ } | Set-Widget; $seen.Enqueue("after")')
        foreach ($a in $proxy.Path, $env:MXC_TEST_MODULE, $bind, $seen) { $null = $ps.AddArgument($a) }
        $null = $ps.BeginInvoke()
        $deadline = [datetime]::Now.AddSeconds(20)
        while ($seen.Count -eq 0 -and [datetime]::Now -lt $deadline) { Start-Sleep -Milliseconds 20 }
        Start-Sleep -Milliseconds 700
        $seen.Count | Should -Be 1    # the stall that design.md D45 accepts
        $sw = [Diagnostics.Stopwatch]::StartNew(); $ps.Stop()
        $sw.ElapsedMilliseconds | Should -BeLessThan 4000
        $ps.InvocationStateInfo.State | Should -Be Stopped
        $seen.Count | Should -Be 1
        $ps.Dispose()
        (Get-Widget -Count 1).Name | Should -Be w1    # the session is usable again
        $s.State | Should -Be Open
    }
}

Describe 'The policy applies to fused stages' {
    It 'does not let a built-in stage read a file the policy does not grant' {
        $granted = Join-Path $Work granted.txt; Set-Content $granted yes
        $secret = Join-Path $TestDrive secret.txt; Set-Content $secret TOPSECRET
        Invoke-MxcPipeline -Module Widgets { Get-Content -LiteralPath $granted } | Should -Be yes
        $r = Invoke-MxcPipeline -Module Widgets { Get-Content -LiteralPath $secret } -ErrorAction SilentlyContinue -ErrorVariable e
        $r | Should -BeNullOrEmpty; $e.Count | Should -BeGreaterThan 0
    }
}
