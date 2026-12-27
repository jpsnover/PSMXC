# Every row of the specification's table "In-process behaviours and how each is emulated", through Import-MxcModule and
# its generated proxy into a real container. The details of each have tests of their own.
BeforeAll {
    . "$PSScriptRoot/Helpers.ps1"; . "$PSScriptRoot/ScreenHost.ps1"
    # The proxy cache and the policy store follow these.
    $old = $env:XDG_CACHE_HOME, $env:XDG_CONFIG_HOME, $env:LOCALAPPDATA; $store = New-Work store
    if ($IsWindows) { $env:LOCALAPPDATA = $store } else { $env:XDG_CACHE_HOME = $env:XDG_CONFIG_HOME = $store }
    $module = Join-Path $PSScriptRoot Modules Emulated Emulated.psd1; $policy = New-SessionPolicy Emulated; $policy.ReadOnlyPaths.Add((Split-Path $module)); $work = $policy.ReadWritePaths[0]
    $global:EmulatedShared = 'shared'; $global:EmulatedOther = 'not shared'
    Import-MxcModule $module -MxcPolicy $policy -ShareVariable EmulatedShared -EndpointLanguageMode ConstrainedLanguage -WarningAction SilentlyContinue
    # Runs script in a runspace of its own whose host records what the user would see.
    function Invoke-Seen([string] $Script) {
        $screen = [ScreenHost]::new(); $rs = [runspacefactory]::CreateRunspace($screen); $rs.Open(); $ps = [powershell]::Create($rs)
        try {
            $null = $ps.AddScript({ param($m, $module, $policy) Import-Module $m; Import-MxcModule $module -MxcPolicy $policy -WarningAction SilentlyContinue }).AddArgument($env:MXC_TEST_MODULE).AddArgument($module).AddArgument($policy).Invoke()
            if ($ps.HadErrors) { throw $ps.Streams.Error[0] }
            $screen.Screen.Log.Clear(); $ps.Commands.Clear(); $out = $ps.AddScript($Script).Invoke(); [pscustomobject]@{ Out = @($out); Log = @($screen.Screen.Log); Errors = @($ps.Streams.Error) }
        } finally { $ps.Dispose(); $rs.Dispose() }
    }
}
AfterAll {
    Remove-Module Emulated -Force -ErrorAction Ignore; Get-MxcContainer | Stop-MxcContainer
    Remove-Variable EmulatedShared, EmulatedOther -Scope Global -ErrorAction Ignore; $env:XDG_CACHE_HOME, $env:XDG_CONFIG_HOME, $env:LOCALAPPDATA = $old
}

Describe 'A contained module behaves as in-process:' {
    It 'every stream arrives as itself' {
        $all = Write-Streams -Verbose -Debug *>&1
        $all.ForEach({ $_.GetType().Name }) | Should -Be String, ErrorRecord, WarningRecord, VerboseRecord, DebugRecord, InformationRecord
        $all[1].FullyQualifiedErrorId | Should -BeLike 'Mine*'; $all[2].Message | Should -Be warn; $all[3].Message | Should -Be verb; $all[4].Message | Should -Be dbg; $all[5].Tags | Should -Contain t
        @(Write-Streams -ErrorAction Ignore -WarningAction Ignore 6>$null) | Should -Be out
    }
    It 'Write-Progress reaches the host' { $r = Invoke-Seen 'Write-Steps'; $r.Out | Should -Be 1, 2, 3; ($r.Log -match '^step') | Should -Be 'step 1', 'step 2', 'step 3' }
    It 'ShouldProcess and ShouldContinue ask here, under the module''s name' {
        foreach ($case in @('Remove-Thing it', 'removed it'), @('Test-Continue', 'continue True')) { $r = Invoke-Seen $case[0]; $r.Out | Should -Be $case[1]; $r.Log | Should -Contain '(read)'; "$($r.Log)" | Should -BeLike '*`[MXC Emulated: Emulated`]*' }
    }
    It '-WhatIf and -Confirm:$false are obeyed' {
        $r = Invoke-Seen 'Remove-Thing it -WhatIf'; $r.Out | Should -Be 'kept it'; "$($r.Log)" | Should -BeLike '*What if:*'; $r.Log | Should -Not -Contain '(read)'
        'a', 'b' | Remove-Thing -Confirm:$false | Should -Be 'removed a', 'removed b'
    }
    It 'Read-Host and Get-Credential ask here, under the module''s name' {
        foreach ($case in @('Read-Something', 'read typed'), @('Get-Login', 'login u')) { $r = Invoke-Seen $case[0]; $r.Out | Should -Be $case[1]; "$($r.Log)" | Should -BeLike '*`[MXC Emulated: Emulated`]*' }
    }
    It 'Select-Object -First stops the command in the container' {
        $mark = Join-Path $work first.txt; Get-Endless -Mark $mark | Select-Object -First 3 | Should -Be 1, 2, 3
        for ($n = 0; $n -lt 100 -and -not (Test-Path $mark); $n++) { Start-Sleep -Milliseconds 50 }; $mark | Should -Exist; Get-Numbers | Should -Be 1, 2, 3
    }
    It 'Stop-Job stops the command, and no process stays' {
        $mark = Join-Path $work job.txt; $started = Join-Path $work job.pid
        $job = Start-Job { param($m, $module, $collect, $work, $mark, $started, $modules)
            $env:MXC_TEST_MODULE = $m; . $collect; $p = [Microsoft.PowerShell.Mxc.MxcPolicy]@{ Name = 'Job'; UiDisable = $false }; $p.ReadWritePaths.Add($work); foreach ($r in $modules) { $p.ReadOnlyPaths.Add($r) }
            Import-MxcModule $module -MxcPolicy $p -WarningAction SilentlyContinue; Get-Endless -Mark $mark | ForEach-Object { if ($_ -eq 3) { Set-Content $started (Get-MxcContainer).Id }; $_ }
        } -ArgumentList $env:MXC_TEST_MODULE, $module, "$PSScriptRoot/CollectAudit.ps1", $work, $mark, $started, @($policy.ReadOnlyPaths)
        try {
            for ($n = 0; $n -lt 400 -and -not ((Test-Path $started) -and (Get-Content $started)); $n++) { Start-Sleep -Milliseconds 50 }
            $id = [int]@(Get-Content $started)[0]; Test-Process $id | Should -BeTrue; Stop-Job $job; $job.State | Should -Be Stopped; Remove-Job $job -Force; Wait-Gone $id 15 | Should -BeTrue
        } finally { Remove-Job $job -Force -ErrorAction Ignore }
    }
    It '-ErrorAction, -ErrorVariable and -OutVariable work' {
        $null = Write-Streams -ErrorAction SilentlyContinue -ErrorVariable e -OutVariable o -WarningAction Ignore -InformationAction Ignore; "$e" | Should -Be err; $o | Should -Be out
        { Write-Streams -ErrorAction Stop } | Should -Throw err
    }
    It '-PipelineVariable works in the next command, and after another contained one, fused or not' {
        Get-Numbers -PipelineVariable n | ForEach-Object { "$n>$($_ + 1)" } | Should -Be '1>2', '2>3', '3>4'
        foreach ($PSMxcFusionPreference in 'None', 'Proxies', 'ProxiesAndPureFilters') { Get-Numbers -PipelineVariable n | Add-One | ForEach-Object { "$n>$_" } | Should -Be '1>2', '2>3', '3>4' -Because "with $PSMxcFusionPreference" }
    }
    It 'terminating errors, $? and $LASTEXITCODE work' {
        $e = try { Stop-Here -Statement } catch { $_ }; $e[0] | Should -Be before; $e[1].FullyQualifiedErrorId | Should -BeLike 'MyId*'; $e[1].Exception.Message | Should -Be ended
        { Stop-Here } | Should -Throw thrown; $null = Write-Failure -ErrorAction SilentlyContinue; $? | Should -BeFalse; $null = Get-Numbers; $? | Should -BeTrue
        $global:LASTEXITCODE = 0; Set-Exit 7; $global:LASTEXITCODE | Should -Be 7
    }
    It 'a script block runs in the container with the variables it reads' { $mine = 'mine'; Use-Block { param($n) "$n $mine $PID" } | Should -Match '^5 mine \d+$'; Use-Block { $PID } | Should -Not -Be $PID }
    It 'an object has its properties here and is live again there' {
        $t = New-Thing; $t.Name | Should -Be one; $t.Child.A | Should -Be 1; $t.PSObject.TypeNames | Should -Contain Deserialized.Emulated.Thing; $t.PSObject.Methods['Tell'] | Should -BeNullOrEmpty; $t | Use-Thing | Should -Be 'live one'
    }
    It 'engine events arrive in the event queue' { try { Send-Event | Should -Be sent; $e = Get-Event -SourceIdentifier Emulated.Event; $e.Sender | Should -Be me; $e.MessageData | Should -Be data; $e.SourceArgs | Should -Be 1, 2 } finally { Get-Event | Remove-Event } }
    It 'dynamic parameters bind and complete' {
        Get-Dynamic -Mode extra -Extra 5 | Should -Be 'extra 5'; { Get-Dynamic -Mode other -Extra 5 } | Should -Throw -ErrorId 'NamedParameterNotFound*'
        $line = 'Get-Dynamic -Mode extra -Ex'; (TabExpansion2 $line $line.Length).CompletionMatches.CompletionText | Should -Contain '-Extra'
    }
    It '$PSDefaultParameterValues are applied here' { Get-Numbers | Should -Be 1, 2, 3; $PSDefaultParameterValues = @{ 'Get-Numbers:Count' = 2 }; Get-Numbers | Should -Be 1, 2; Get-Numbers -Count 1 | Should -Be 1 }
    It 'only variables that are shared by name are seen' { Get-Shared | Should -Be 'shared|' }
    It 'classes and drives of the module do not exist here, as documented' {
        Get-Drives | Should -Contain Inside; Get-PSDrive Inside -ErrorAction Ignore | Should -BeNullOrEmpty
        $c = Get-Class; $c.Size | Should -Be 3; $c.PSObject.Methods['Tell'] | Should -BeNullOrEmpty; ('Local' -as [type]) | Should -BeNullOrEmpty
    }
}
