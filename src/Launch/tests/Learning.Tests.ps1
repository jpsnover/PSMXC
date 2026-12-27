BeforeAll {
    . "$PSScriptRoot/TestSetup.ps1"
    $work = (New-Item -ItemType Directory (Join-Path $TestDrive work)).FullName
    $policy = New-TestPolicy $work
    Set-Location $work
}

Describe 'Invoke-MxcLearning' {
    BeforeEach {
        Set-Location $work
        $mxc.Remoting.Denials.Clear()
        $mxc.Remoting.Denials.Add((New-TestDenial 'C:\data\in.txt'))
        $started = $mxc.Remoting.Requests.Count
    }

    Context 'on Windows' -Skip:(-not $IsWindows) {
        It 'emits only MxcDenial objects and records them without loosening containment (Windows records denials)' {
            $value = 'from-host'
            $r = @(Invoke-MxcLearning -MxcPolicy $policy { "output $using:value"; Write-Error 'denied!' } `
                    -InformationVariable info -WarningVariable warnings -WarningAction SilentlyContinue)
            $r.Count | Should -Be 1
            $r[0] | Should -BeOfType ([Microsoft.PowerShell.Mxc.MxcDenial])
            "$($info | Where-Object Tags -contains MxcLearningOutput)" | Should -Match 'output from-host'
            "$warnings" | Should -Match 'denied!'
            $request = $mxc.Remoting.Requests[-1]
            $request.Permissive | Should -BeFalse
            $request.DenialsPath | Should -Not -BeNullOrEmpty
        }

        It 'still reports the denials when the script throws (Windows records denials)' {
            $r = @(Invoke-MxcLearning -MxcPolicy $policy { throw 'blocked' } -WarningVariable warnings -WarningAction SilentlyContinue)
            $r.Count | Should -Be 1
            "$warnings" | Should -Match 'blocked'
        }

        It 'needs -Force for -Permissive (Windows records denials)' {
            $e = Get-TerminatingError { Invoke-MxcLearning -MxcPolicy $policy { 1 } -Permissive }
            $e.FullyQualifiedErrorId | Should -BeLike 'MxcPermissiveRequiresForce,*'
            $mxc.Remoting.Requests.Count | Should -Be $started
            $null = Invoke-MxcLearning -MxcPolicy $policy { 1 } -Permissive -Force -WarningVariable warnings -WarningAction SilentlyContinue
            $mxc.Remoting.Requests[-1].Permissive | Should -BeTrue
            "$warnings" | Should -Match 'OFF'
        }

        It 'is unavailable for containment <_> (Windows records denials for process containers only)' -ForEach 'wslc', 'isolation_session' {
            $other = $policy.Clone()
            $other.Containment = $_
            $e = Get-TerminatingError { Invoke-MxcLearning -MxcPolicy $other { 1 } }
            $e.FullyQualifiedErrorId | Should -BeLike 'MxcLearningUnavailable,*'
            $mxc.Remoting.Requests.Count | Should -Be $started
        }
    }

    It 'reports itself unavailable where MXC records no denials (not Windows)' -Skip:$IsWindows {
        foreach ($permissive in $false, $true) {
            $e = Get-TerminatingError { Invoke-MxcLearning -MxcPolicy $policy { 1 } -Permissive:$permissive -Force }
            $e.FullyQualifiedErrorId | Should -BeLike 'MxcLearningUnavailable,*'
        }
        $mxc.Remoting.Requests.Count | Should -Be $started
    }
}
