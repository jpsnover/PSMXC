BeforeAll { Import-Module "$PSScriptRoot/helpers/MxcTest.psm1" -Force }

Describe 'Test helpers' {
    It 'times a child pwsh out' {
        { Invoke-MxcTestPwsh { Start-Sleep 60 } -TimeoutSeconds 2 } | Should -Throw '*did not finish*'
    }
    It 'returns values from a child pwsh' {
        Invoke-MxcTestPwsh { param($a) $a * 2; $PID } -ArgumentList 21 | Select-Object -First 1 | Should -Be 42
    }
    It 'waits for a condition, and says when it never came' {
        $script:n = 0
        Wait-MxcTestUntil { (++$script:n) -ge 3 } | Should -BeTrue
        Wait-MxcTestUntil { $false } -TimeoutSeconds 0.2 | Should -BeFalse
    }
    It 'finds descendants of a process and marked processes, and nothing after they end' {
        $marker = [guid]::NewGuid().ToString('n')
        $exe = Join-Path $PSHOME ($IsWindows ? 'pwsh.exe' : 'pwsh')
        $p = Start-Process $exe -ArgumentList '-NoProfile', '-Command', "'$marker'; Start-Sleep 60" -PassThru -RedirectStandardOutput (Join-Path $TestDrive o.txt)
        try {
            (Get-MxcTestProcess).Id | Should -Contain $p.Id
            (Get-MxcTestProcess -Marker $marker).Id | Should -Contain $p.Id
        }
        finally { $p.Kill($true); $p.WaitForExit() }
        Wait-MxcTestUntil { -not (Get-MxcTestProcess -Marker $marker) } | Should -BeTrue
    }
    It 'sees a connection to its listener' {
        $l = Start-MxcTestListener
        try {
            $l.Pending() | Should -BeFalse
            $c = [Net.Sockets.TcpClient]::new('127.0.0.1', $l.Port); $c.Dispose()
            Wait-MxcTestUntil { $l.Pending() } | Should -BeTrue
        }
        finally { $l.Stop() }
    }
    It 'computes the median and the 95th percentile' {
        $m = Measure-MxcTestSample { Start-Sleep -Milliseconds 5 } -Count 5 -Warmup 1
        $m.Count | Should -Be 5; $m.Median | Should -BeGreaterThan 4; $m.P95 | Should -BeLessOrEqual $m.Max; $m.Min | Should -BeLessOrEqual $m.Median
    }
    It 'captures every stream, and reports each kind of difference' {
        $make = { param($x) Get-MxcTestCapture { "o$x"; Write-Warning "w$x"; Write-Error "e$x"; Write-Verbose "v$x" -Verbose; Write-Information "i$x" -Tags t; throw "t$x" }.GetNewClosure() }
        $a = & $make 1
        $a.Output[0].String, $a.Warning[0], $a.Error[0].Message, $a.Verbose[0], $a.Information[0], $a.Thrown.Message | Should -Be 'o1', 'w1', 'e1', 'v1', 'i1 [t]', 't1'
        Compare-MxcTestCapture $a (& $make 1) | Should -BeNullOrEmpty
        (Compare-MxcTestCapture $a (& $make 2)) -replace ':.*' | Should -Be 'Output', 'Text', 'Error', 'Warning', 'Verbose', 'Information', 'Thrown'
    }
    It 'treats a deserialized object as the same as its original' {
        $o = [pscustomobject]@{ PSTypeName = 'T.One'; A = 1 }
        $copy = [Management.Automation.PSSerializer]::Deserialize([Management.Automation.PSSerializer]::Serialize($o))
        $copy.PSObject.TypeNames[0] | Should -Be 'Deserialized.T.One'
        Compare-MxcTestCapture (Get-MxcTestCapture { $o }) (Get-MxcTestCapture { $copy }) -Ignore Text | Should -BeNullOrEmpty
    }
}
