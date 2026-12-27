BeforeAll {
    . $PSScriptRoot/Common.ps1
    $PSMxcFusionPreference = 'None'
    $s = [TestSession]::new('BuildTools', $WidgetsPath)
    $proxy = Import-TestProxy $s
}
AfterAll { Remove-Module Widgets -Force -ErrorAction Ignore; $s.Dispose() }

Describe 'Unfused proxy calls' {
    BeforeEach { $s.Reset(); $Error.Clear() }

    It 'returns output and starts the session once, on the first call' {
        (Get-Widget).Name | Should -Be w1, w2, w3
        (Get-Widget -Count 1).Name | Should -Be w1
        $s.Starts | Should -Be 1
    }
    It 'sends named parameters as values, and switches as booleans' {
        Get-WidgetParameter -Flag -Any 5 | Should -Be 'Any=5,Flag=True'
        ($s.Stages[0][0].Parameters | Where-Object Name -eq Flag).Value | Should -BeOfType bool
        $s.Stages[0][0].Module | Should -Be Widgets
    }
    It 'applies $PSDefaultParameterValues in the host' {
        $PSDefaultParameterValues = @{ 'Get-Widget:Count' = 2 }
        (Get-Widget).Count | Should -Be 2
    }
    It 'sends pipeline input once, not again as a bound parameter' {
        ('a', 'bbb' | Get-Widget).Name | Should -Be a, bbb
        $s.Stages[0][0].Parameters.Count | Should -Be 0
        $s.Crossings | Should -Be 4
    }
    It 'passes $null and collections through the pipeline as single objects' {
        (, (1, 2) | Invoke-WidgetCallback).Count | Should -Be 2
        @($null | Invoke-WidgetCallback).Count | Should -Be 1
    }
    It 'runs with empty pipeline input' { @() | Get-WidgetNumber | Should -BeNullOrEmpty; $s.Sent | Should -Be 'Get-WidgetNumber' }
    It 'streams results before the input ends' {
        $seen = [Collections.Generic.List[string]]::new()
        1..40 | ForEach-Object { $seen.Add("in$_"); Start-Sleep -Milliseconds 10; $_ } | Get-Widget | ForEach-Object { $seen.Add("out$($_.Name)") }
        $seen.IndexOf('out1') | Should -BeLessThan $seen.IndexOf('in40')
    }
    It 'runs a proxy inside a ForEach-Object fed by another proxy that still waits for input' {
        (1..3 | Get-Widget | ForEach-Object { Update-Widget -InputObject $_ }).Name | Should -Be 1, 2, 3
    }
    It 'counts 5N crossings for three stages' {
        $null = Get-Widget -Count 7 | Update-Widget | Export-Widget
        $s.Crossings | Should -Be 35
    }
}

Describe 'Streams' {
    BeforeEach { $s.Reset(); $Error.Clear() }

    It 'writes each record to its own stream' {
        $all = Write-WidgetStreams -Verbose -Debug *>&1
        ($all | ForEach-Object { $_.GetType().Name }) | Should -Be WarningRecord, VerboseRecord, DebugRecord, InformationRecord, InformationRecord, ErrorRecord, String
        $all[3].Tags | Should -Be t1
        "$($all[4])" | Should -Be 'to the host'
    }
    It 'fills the variables named by common parameters' {
        $null = Write-WidgetStreams -ErrorVariable e -WarningVariable w -InformationVariable i -OutVariable o -ErrorAction SilentlyContinue -WarningAction SilentlyContinue 6>$null
        $e.Count, $w.Count, $i.Count, "$o" | Should -Be 1, 1, 2, 'out'
        $Error.Count | Should -Be 1
        $s.Stages[0][0].Parameters.Name | Should -Not -Contain ErrorVariable
    }
    It 'drops errors with -ErrorAction Ignore' {
        $null = Get-Widget -FailAt 1 -ErrorAction Ignore
        $Error.Count | Should -Be 0
    }
    It 'reports a non-terminating error at the caller''s line, with its id and target, and goes on' {
        $r = Get-Widget -FailAt 2 -ErrorVariable e -ErrorAction SilentlyContinue
        $r.Count | Should -Be 3
        $e[0].FullyQualifiedErrorId | Should -Be 'WidgetBroken,Get-Widget'
        $e[0].TargetObject | Should -Be 2
        $e[0].InvocationInfo.Line | Should -BeLike '*-FailAt 2*'
    }
    It 'stops with -ErrorAction Stop' {
        { Get-Widget -FailAt 2 -ErrorAction Stop } | Should -Throw -ErrorId 'WidgetBroken,Get-Widget'
    }
    It 'follows the caller''s preference variables' {
        & { $VerbosePreference = 'Continue'; Write-WidgetStreams -ErrorAction Ignore 4>&1 3>$null 6>$null } | Where-Object { $_ -is [Management.Automation.VerboseRecord] } | Should -HaveCount 1
        { $ErrorActionPreference = 'Stop'; Get-Widget -FailAt 1 } | Should -Throw -ErrorId 'WidgetBroken,Get-Widget'
    }
    It 'binds -PipelineVariable' {
        Get-Widget -PipelineVariable p | ForEach-Object { $p.Name } | Should -Be w1, w2, w3
    }
    It 'runs host calls on the pipeline thread' {
        $script:thread = $null
        $s.Inject = [Microsoft.PowerShell.Mxc.MxcRecord]::new('HostCall', [Action] { $script:thread = [Environment]::CurrentManagedThreadId }, -1)
        $null = Get-Widget
        $script:thread | Should -Be ([Environment]::CurrentManagedThreadId)
    }
    It 'sets $LASTEXITCODE' { $global:LASTEXITCODE = 0; Set-WidgetExitCode -Code 7; $LASTEXITCODE | Should -Be 7 }
}

Describe 'Terminating errors' {
    It 'returns what came before the error' {
        $got = @(); try { Stop-Widget -OutVariable got } catch { $_.Exception.Message | Should -Be thrown }
        "$got" | Should -Be before
    }
    It 'ends the script for throw, and only the statement for ThrowTerminatingError' {
        $ps = { param($how) $p = [powershell]::Create('CurrentRunspace'); try { $p.AddScript("`$ErrorActionPreference = 'Continue'; Stop-Widget -How $how; 'next'", $true).Invoke() } catch { 'ended' } }
        & $ps Throw | Should -Be ended
        & $ps Terminate | Should -Be before, next
    }
    It 'keeps the id and target of a terminating error' {
        $e = { Stop-Widget -How Terminate } | Should -Throw -ErrorId 'Terminated,Stop-Widget' -PassThru
        $e.TargetObject | Should -Be target
    }
}
