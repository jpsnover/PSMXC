# One test in a real container for each statement of the specification about calls of a proxy (FUN in tests/traceability.md).
BeforeAll {
    . $PSScriptRoot/Common.ps1
    $s = [SpySession]::new((New-RealSession))
    $proxy = Import-TestProxy $s
    . $PSScriptRoot/Status.ps1
    $PSMxcFusionPreference = 'None'
    Push-Location $Work    # a folder the policy grants, so that no call warns about it
    $s.EnsureStarted()
    $bind = [Microsoft.PowerShell.Mxc.MxcProxyBinding]::new($s, 'Widgets', $WidgetsPath)
    $load = 'param($module, $mxc, $bind, $path) Import-Module $mxc; $m = Import-Module $module -PassThru; [Microsoft.PowerShell.Mxc.MxcProxyModules]::Bind($m, $bind); '
    $given = $proxy.Path, $env:MXC_TEST_MODULE, $bind
    function Get-Length([string] $Path) { (Test-Path $Path) ? (Get-Item $Path).Length : 0 }
    function Wait-Growth([string] $Path) {
        $from = Get-Length $Path; $w = [Diagnostics.Stopwatch]::StartNew()
        while ((Get-Length $Path) -lt $from + 3 -and $w.Elapsed.TotalSeconds -lt 20) { Start-Sleep -Milliseconds 20 }
        Get-Length $Path | Should -BeGreaterThan ($from + 2) -Because 'the command must be running'
    }
    function Assert-Still([string] $Path) {
        Start-Sleep -Milliseconds 500; $length = Get-Length $Path
        $length | Should -BeGreaterThan 0 -Because 'the command must have run'
        Start-Sleep -Milliseconds 700; Get-Length $Path | Should -Be $length -Because 'the command must have stopped'
    }
}
AfterAll { Pop-Location; Remove-Module Widgets -Force -ErrorAction Ignore; $s.Dispose() }

Describe 'A call of a contained command' {
    It 'gets path arguments that the host resolved, by parameter name or [MxcPath()]' {
        # The drive exists only here, so the container could not have resolved it.
        $null = New-PSDrive -Name OnlyHere -PSProvider FileSystem -Root $Work -Scope Global
        try {
            foreach ($name in 'Path', 'LiteralPath', 'FilePath', 'File', 'Marked') {
                $value = $name -eq 'File' ? [IO.FileInfo](Join-Path $Work a.json) : 'OnlyHere:/a.json'
                $with = @{ $name = $value }; Resolve-Widget @with | Should -Be (Join-Path $Work a.json) -Because "-$name"
                if ($name -ne 'File') { $with = @{ $name = './a.json' }; Resolve-Widget @with | Should -Be (Join-Path $Work a.json) -Because "-$name" }
            }
            Resolve-Widget -Plain OnlyHere:/a.json | Should -Be OnlyHere:/a.json    # not a path parameter
        } finally { Remove-PSDrive OnlyHere }
    }
    It 'brings every stream back while the command is still running' {
        $ps = [powershell]::Create(); $out = [Management.Automation.PSDataCollection[psobject]]::new(); $in = [Management.Automation.PSDataCollection[psobject]]::new(); $in.Complete()
        try {
            $null = $ps.AddScript($load + 'Write-WidgetSteps -Verbose -Debug'); foreach ($a in $given) { $null = $ps.AddArgument($a) }
            $run = $ps.BeginInvoke($in, $out); $w = [Diagnostics.Stopwatch]::StartNew(); $at = [ordered]@{}
            $streams = [ordered]@{ Output = $out; Error = $ps.Streams.Error; Warning = $ps.Streams.Warning; Verbose = $ps.Streams.Verbose; Debug = $ps.Streams.Debug; Information = $ps.Streams.Information; Progress = $ps.Streams.Progress }
            $texts = @{ Warning = 'a warning'; Verbose = 'a verbose'; Debug = 'a debug'; Progress = 'a progress' }    # loading a module writes to these too
            while (-not $run.IsCompleted -and $w.Elapsed.TotalSeconds -lt 30) {
                foreach ($k in $streams.Keys) { if (-not $at.Contains($k) -and $streams[$k].Count -and (-not $texts[$k] -or "$($streams[$k][$streams[$k].Count - 1])" -like "*$($texts[$k])*")) { $at[$k] = $w.ElapsedMilliseconds } }
                Start-Sleep -Milliseconds 5
            }
            $ended = $w.ElapsedMilliseconds
            @($at.Keys) | Should -Be @($streams.Keys) -Because 'they were written in this order'
            $times = @($at.Values) + $ended
            foreach ($i in 1..7) { $times[$i] - $times[$i - 1] | Should -BeGreaterThan 100 -Because "record $i came 300 ms after the one before: $times" }
        } finally { $ps.Dispose() }
    }
    It 'stops in the container on <Name>' -ForEach @(
        @{ Name = 'Ctrl-C' }, @{ Name = 'Stop-Job' }, @{ Name = 'Select-Object -First' }
    ) {
        $path = Join-Path $Work "$($Name -replace '\W').txt"
        switch ($Name) {
            'Ctrl-C' {
                $ps = [powershell]::Create(); $null = $ps.AddScript($load + 'Watch-Widget -Path $path'); foreach ($a in $given + $path) { $null = $ps.AddArgument($a) }
                try { $null = $ps.BeginInvoke(); Wait-Growth $path; Wait-Growth $path; $ps.Stop() } finally { $ps.Dispose() }
            }
            'Stop-Job' {
                $job = Start-ThreadJob ([scriptblock]::Create($load + 'Watch-Widget -Path $path')) -ArgumentList ($given + $path)
                try { Wait-Growth $path; Wait-Growth $path; Stop-Job $job; $job.State | Should -Be Stopped } finally { Remove-Job $job -Force }
            }
            default { (Watch-Widget -Path $path | Select-Object -First 1).Name | Should -Be w1; if (-not (Test-Path $path)) { [IO.File]::WriteAllText($path, '.') } }    # it may be stopped before its first mark
        }
        Assert-Still $path
        (Get-Widget -Count 1).Name | Should -Be w1
    }
    It 'gives -ErrorAction, -ErrorVariable, -OutVariable and -PipelineVariable the effect they have in process' {
        foreach ($case in @(
            @{ Text = '$r = Get-Widget -FailAt 2 -ErrorAction SilentlyContinue -ErrorVariable own -OutVariable o; "$own+$($o.Name)+$($r.Count)"'; Is = 'widget 2 is broken+w1 w2 w3+3 / widget 2 is broken' }
            @{ Text = '$own = @(1); $o = [Collections.ArrayList]@(1); $null = Get-Widget -FailAt 2 -ErrorAction SilentlyContinue -ErrorVariable +own -OutVariable +o; "$($own.Count) $($o.Count)"'; Is = '2 4 / widget 2 is broken' }
            @{ Text = 'Get-Widget -FailAt 2 -ErrorAction Continue | ForEach-Object Name'; Is = 'w1 widget 2 is broken w2 w3 / widget 2 is broken' }
            @{ Text = 'Get-Widget -FailAt 2 -ErrorAction Ignore | ForEach-Object Name'; Is = 'w1 w2 w3 / ' }
            @{ Text = 'Get-Widget -FailAt 2 -ErrorAction Stop | ForEach-Object Name; "after"'; Is = 'w1 caught widget 2 is broken / widget 2 is broken' }
            @{ Text = 'Get-Widget -PipelineVariable n | Set-Widget | ForEach-Object { "$($n.Name)>$($_.Name)" }'; Is = 'w1>w1 w2>w2 w3>w3 / ' }
        )) {
            Get-Reference $case.Text | Should -Be $case.Is -Because "in process: $($case.Text)"
            Get-Status $case.Text | Should -Be $case.Is -Because $case.Text
        }
    }
    It 'ends with the terminating error, $? and $LASTEXITCODE that it has in process' {
        # A pipeline of its own, because a try statement around the text would end it at every terminating error.
        function Get-End([string] $Text) {
            $p = [powershell]::Create('CurrentRunspace'); $out = [Collections.Generic.List[object]]::new(); $global:LASTEXITCODE = 0
            try { $null = $p.AddScript("`$ErrorActionPreference = 'Continue'; $Text", $true).Invoke($null, $out) } catch { $out.Add("ended: $($_.Exception.InnerException.ErrorRecord)") }
            "$out / $($p.Streams.Error.ReadAll() -join ',')" -replace '-Real', '-'; $p.Dispose()
        }
        foreach ($case in @(
            @{ Text = 'Stop-Widget -How Terminate; "next $?"'; Is = 'before next False / terminated' }
            @{ Text = 'Stop-Widget -How Throw; "next"'; Is = 'before ended: thrown / ' }
            @{ Text = 'try { Stop-Widget -How Terminate } catch { $_.FullyQualifiedErrorId; $_.CategoryInfo.Category; $_.TargetObject; $_.Exception.Message }'; Is = 'before Terminated,Stop-Widget InvalidOperation target terminated / ' }
            @{ Text = 'try { Stop-Widget -How Throw } catch { $_.FullyQualifiedErrorId; $_.CategoryInfo.Category; $_.Exception.Message }'; Is = 'before thrown OperationStopped thrown / ' }
            @{ Text = '$null = Get-Widget | Update-Widget -HardFailSize 2; $?; $null = Get-Widget; $?'; Is = 'False True / hard w2' }
            @{ Text = 'Set-WidgetExitCode 7; $LASTEXITCODE; $null = Get-Widget; $LASTEXITCODE; Set-WidgetExitCode 0; $LASTEXITCODE'; Is = '7 7 0 / ' }
        )) {
            Get-End ($case.Text -replace '-(Widget\w*)', '-Real$1') | Should -Be $case.Is -Because "in process: $($case.Text)"
            Get-End $case.Text | Should -Be $case.Is -Because $case.Text
        }
    }
    It 'runs a script block argument in the container, with captured values, in the language mode of the endpoint' {
        $secret = Join-Path $TestDrive secret.txt; Set-Content $secret TOPSECRET; $min = 5; $hidden = 'not read by name'
        $limited = [SpySession]::new((New-RealSession ConstrainedLanguage Limited)); $null = Import-TestProxy $limited -Module Limited -Prefix Limited
        $closed = [SpySession]::new((New-RealSession NoLanguage Closed)); $null = Import-TestProxy $closed -Module Closed -Prefix Closed
        try {
            $block = { param($w) "$($w.Name) $min $($ExecutionContext.SessionState.LanguageMode) [$(Get-Content -LiteralPath $secret -ErrorAction Ignore)] [$(Get-Variable hid* -ValueOnly)] $PID" }
            $here = & $block ([pscustomobject]@{ Name = 'w1' }); $here | Should -Be "w1 5 FullLanguage [TOPSECRET] [not read by name] $PID"
            $seen = [pscustomobject]@{ Name = 'w1' } | Find-LimitedWidget -Options @{ Filter = $block } 3>$null
            $seen | Should -Match '^options:w1 5 ConstrainedLanguage \[\] \[\] \d+$'; $seen | Should -Not -BeLike "* $PID"
            { [pscustomobject]@{ Name = 'w1' } | Find-ClosedWidget -Options @{ Filter = $block } } | Should -Throw -ErrorId 'MxcScriptBlockNotAllowed,*'
            @($closed.Sent).Count | Should -Be 0
        } finally { Remove-Module Limited, Closed -Force; $limited.Dispose(); $closed.Dispose() }
    }
}
