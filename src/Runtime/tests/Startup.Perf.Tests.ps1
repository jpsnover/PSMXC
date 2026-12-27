# What a start and a call cost under a real container. The specification's target for a call is 5 ms; the numbers are
# reported whatever they are.
BeforeAll {
    . "$PSScriptRoot/Helpers.ps1"
    function Write-Perf([string] $Text) { if ($env:MXC_PERF_REPORT) { Add-Content $env:MXC_PERF_REPORT $Text } else { Write-Host "PERF $Text" } }
    $m = Measure-MxcStartup (New-SessionPolicy Perf) -Count 5
}

Describe 'Starts and calls' {
    It 'reports a cold and a warm start' {
        Write-Perf ('{0}: cold start {1:n0} ms (launch {2:n0}, connect {3:n0}, load {4:n0}, ready {5:n0}); from the warm pool {6:n0} ms' -f $m.Backend, $m.ColdStart, $m.Launch, $m.Connect, $m.Load, $m.Ready, $m.WarmStart)
        $m.WarmStart | Should -BeLessThan ($m.ColdStart / 2)
    }
    It 'reports a call that does nothing' {
        Write-Perf ('{0}: a call that does nothing: median {1:n2} ms, 95% within {2:n2} ms (target 5 ms)' -f $m.Backend, $m.Call, $m.Call95)
        $m.Call | Should -BeLessThan 5
    }
    It 'reports a first call with a warm pool against its parts' {
        $p = New-SessionPolicy PerfPool; Set-MxcWarmPool $p 1; for ($i = 0; $i -lt 800 -and -not (Get-MxcContainer PerfPool | Where-Object StartTime -lt ([datetime]::Now.AddSeconds(-4))); $i++) { Start-Sleep -Milliseconds 50 }
        try {
            $s = New-MxcSession $p; $s.AddModule($Gadgets); $w = [Diagnostics.Stopwatch]::StartNew(); $null = Get-Output $s (New-Stage Get-Simple); $first = $w.Elapsed.TotalMilliseconds
            Write-Perf ('{0}: first call with a warm pool, module import included: {1:n0} ms' -f $m.Backend, $first); $first | Should -BeLessThan $m.ColdStart
        }
        finally { Set-MxcWarmPool $p 0; if ($s) { $s.Dispose() } }
    }
    It 'reports output objects per second' {
        $s = New-MxcSession (New-SessionPolicy PerfOutput); $s.AddModule($Gadgets)
        try {
            $null = Get-Output $s (New-Stage Write-Many @{ Count = 3000 }); $i = Start-Stage $s (New-Stage Write-Many @{ Count = 20000 }); $r = $null; $n = 0; $w = [Diagnostics.Stopwatch]::StartNew()
            while ($i.TryRead([ref] $r, 20000) -and $r.Kind -eq 'Output') { $n++ }
            Write-Perf ('{0}: {1:n0} small output objects a second' -f $m.Backend, ($n / $w.Elapsed.TotalSeconds)); $n | Should -Be 20000; $i.Dispose()
        }
        finally { $s.Dispose() }
    }
}
