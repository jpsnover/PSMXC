BeforeAll {
    . "$PSScriptRoot/Helpers.ps1"; $Stateful = Join-Path $PSScriptRoot Modules Stateful Stateful.psm1
    function New-StateSession([hashtable] $Sidecar = @{}, [hashtable] $Set = @{}, [string] $Name = 'Test') {
        $p = New-SessionPolicy $Name; $p.Sidecar.OnUngrantedLocation = "Warn"; foreach ($k in $Sidecar.Keys) { $p.Sidecar.$k = $Sidecar[$k] }
        $o = [Microsoft.PowerShell.Mxc.MxcSessionOptions]::new(); $o.Dedicated = $true; foreach ($k in $Set.Keys) { if ($k -eq 'ShareVariable') { $o.ShareVariable.AddRange([string[]]$Set[$k]) } else { $o.$k = $Set[$k] } }
        $script:work = $p.ReadWritePaths[0]; $s = $sessions.GetOrCreate($p, $o); $s.AddModule($Stateful); $s
    }
    function Get-State([object] $From = $s) { Get-Output $From (New-Stage Get-State @{} Stateful) }
    function Get-Kinds($Records, [string] $Kind) { , @($Records | Where-Object Kind -eq $Kind) }
}

Describe 'The caller''s location and environment' {
    BeforeAll { $s = New-StateSession; $start = "$PWD" }
    AfterAll { Set-Location $start; $s.Dispose(); $env:MXC_T_MODE = $env:MXC_T_TOKEN = $null }
    It 'go with the next call: the location, also for .NET' {
        $sub = (New-Item -ItemType Directory (Join-Path $work 'a [b]')).FullName
        Set-Location $work; Set-Location -LiteralPath $sub
        $r = Get-State; $r.Location | Should -Be $sub; $r.Cwd | Should -Be $sub
        Set-Location $work; (Get-State).Location | Should -Be $work
    }
    It 'stay when the caller is in another provider' { Set-Location $work; $null = Get-State; Set-Location Env:; (Get-State).Location | Should -Be $work; Set-Location $work }
    It 'follow variables that are set, changed by .NET or removed' {
        $env:MXC_T_MODE = 'fast'; (Get-State).Mode | Should -Be fast
        [Environment]::SetEnvironmentVariable('MXC_T_MODE', 'slow'); (Get-State).Mode | Should -Be slow
        $env:MXC_T_MODE = $null; (Get-State).Mode | Should -BeNullOrEmpty
    }
    It 'leave out what the policy filters' { $env:MXC_T_TOKEN = 'secret'; (Get-State).Token | Should -BeNullOrEmpty }
    It 'do not undo what the module set for itself' {
        $null = Get-Output $s (New-Stage Set-State @{ Variables = @{ MXC_T_OWN = 'mine' } } Stateful); $env:MXC_T_MODE = 'x'; (Get-State).Own | Should -Be mine
        [Environment]::GetEnvironmentVariable('MXC_T_OWN') | Should -BeNullOrEmpty; "$PWD" | Should -Be $work
    }
    It 'warn, once per change, about a location the policy does not grant' {
        Set-Location $work; $null = Get-State; $other = New-Work 'other'; Set-Location $other
        $first = Invoke-Stage $s (New-Stage Get-State @{} Stateful); $second = Invoke-Stage $s (New-Stage Get-State @{} Stateful)
        $w = Get-Kinds $first Warning; $w.Count | Should -Be 1; $w[0].Data.Message | Should -Be "MXC Test: $other is not granted; the contained location remains $work."
        (Get-Kinds $first Output)[0].Data.Location | Should -Be $work; (Get-Kinds $second Warning).Count | Should -Be 0
        Set-Location $work; $null = Get-State; Set-Location $other; (Get-Kinds (Invoke-Stage $s (New-Stage Get-State @{} Stateful)) Warning).Count | Should -Be 1
    }
    It 'warn about a granted location that is gone' {
        $gone = (New-Item -ItemType Directory (Join-Path $work gone)).FullName; Set-Location $gone; [IO.Directory]::Delete($gone)
        $r = Invoke-Stage $s (New-Stage Get-State @{} Stateful); $w = Get-Kinds $r Warning; $w.Count | Should -Be 1; $w[0].Data.Message | Should -BeLike "*$gone cannot be used in the container*"
        Set-Location $work
    }
}

Describe 'A location that is not granted' {
    BeforeAll { $start = "$PWD" }
    AfterEach { Set-Location $start; $s.Dispose() }
    It 'fails the call before it runs, with Error' {
        $s = New-StateSession @{ OnUngrantedLocation = 'Error' }; Set-Location (New-Work 'other')
        $e = Get-MxcError { Get-State }; $e.ErrorId | Should -Be MxcLocationNotGranted; $e.Field | Should -Be filesystem.readonlyPaths; $e.Policy | Should -Not -BeNullOrEmpty; $s.State | Should -Be NotStarted
        Set-Location $work; (Get-State).Location | Should -Be $work
    }
    It 'fails the call when it cannot be used in the container, with Error' {
        $s = New-StateSession @{ OnUngrantedLocation = 'Error' }; $gone = (New-Item -ItemType Directory (Join-Path $work gone)).FullName; Set-Location $gone; [IO.Directory]::Delete($gone)
        1..2 | ForEach-Object { { Get-State } | Should -Throw '*cannot be used in the container*' }
    }
    It 'says nothing with Ignore' {
        $s = New-StateSession @{ OnUngrantedLocation = 'Ignore' }; Set-Location (New-Work 'other'); (Invoke-Stage $s (New-Stage Get-State @{} Stateful)).Kind | Should -Be Output, Completed
    }
}

Describe 'The caller''s preferences' {
    BeforeAll { $start = "$PWD"; $s = New-StateSession; Set-Location $work }
    AfterAll { Set-Location $start; $s.Dispose() }
    It 'are those of the call, and do not show the import of the module' {
        $VerbosePreference = $DebugPreference = 'Continue'
        $r = Invoke-Stage $s (New-Stage Write-Message @{} Stateful); $r.Kind | Should -Be Verbose, Debug, Warning, Error, Output, Completed
        $VerbosePreference = $DebugPreference = $WarningPreference = 'SilentlyContinue'
        $r = Invoke-Stage $s (New-Stage Write-Message @{} Stateful); $r.Kind | Should -Be Error, Output, Completed
    }
    It 'carry ErrorActionPreference <Set> as <Seen>' -ForEach @{ Set = 'Continue'; Seen = 'Continue'; Kinds = 'Warning', 'Error', 'Output', 'Completed' }, @{ Set = 'SilentlyContinue'; Seen = 'Continue'; Kinds = 'Warning', 'Error', 'Output', 'Completed' },
        @{ Set = 'Ignore'; Seen = 'Ignore'; Kinds = 'Warning', 'Output', 'Completed' }, @{ Set = 'Stop'; Seen = 'Stop'; Kinds = 'Warning', 'Completed' } {
        # SilentlyContinue: the host silences, but needs the record for $Error (docs/design.md D29).
        $state = & { $ErrorActionPreference = $Set; Get-State }; $state.Error | Should -Be $Seen
        $r = & { $ErrorActionPreference = $Set; Invoke-Stage $s (New-Stage Write-Message @{} Stateful) }; $r.Kind | Should -Be $Kinds
        if ($Set -eq 'Stop') { $r[-1].Data.StatementOnly | Should -BeFalse }
    }
    It 'carry WhatIf and Confirm' {
        $WhatIfPreference = $true; $r = Invoke-Stage $s (New-Stage Remove-It @{} Stateful); (Get-Kinds $r Output)[0].Data | Should -Be kept
        $WhatIfPreference = $false; Get-Output $s (New-Stage Remove-It @{} Stateful) | Should -Be removed; $ConfirmPreference = 'None'; (Get-State).Confirm | Should -Be None
    }
    It 'stay apart in calls that overlap, and so does the exit code' {
        $VerbosePreference = 'Continue'; $a = Start-Stage $s (New-Stage Write-Each @{} Stateful) -ExpectsInput
        $VerbosePreference = 'SilentlyContinue'; $b = Start-Stage $s (New-Stage Write-Each @{} Stateful) -ExpectsInput
        foreach ($n in 1..3) { $a.WriteInput($n); $b.WriteInput($n) }; $a.CompleteInput(); $b.CompleteInput()
        (Get-Kinds (Read-All $a) Verbose).Count | Should -Be 3; (Get-Kinds (Read-All $b) Verbose).Count | Should -Be 0; $a.Dispose(); $b.Dispose()
        $a = Start-Stage $s (New-Stage Set-Exit @{ Code = 3 } Stateful) -ExpectsInput; $b = Start-Stage $s (New-Stage Set-Exit @{ Code = 5 } Stateful) -ExpectsInput
        $a.WriteInput(1); $b.WriteInput(1); $c = Start-Stage $s (New-Stage Get-State @{} Stateful); $null = Read-All $c; $c.LastExitCode | Should -BeNullOrEmpty
        $a.CompleteInput(); $b.CompleteInput(); $null = Read-All $a; $null = Read-All $b; $a.LastExitCode | Should -Be 3; $b.LastExitCode | Should -Be 5
        $a, $b, $c | ForEach-Object Dispose
    }
}

Describe 'The caller''s culture, console and variables' {
    AfterEach { $s.Dispose() }
    It 'sets the culture and the console size' {
        . "$PSScriptRoot/ScreenHost.ps1"; $s = New-StateSession; $h = [ScreenHost]::new(); $h.Screen.Raw.BufferSize = $h.Screen.Raw.WindowSize = [Management.Automation.Host.Size]::new(77, 33)
        $old = [cultureinfo]::CurrentCulture, [cultureinfo]::CurrentUICulture
        try {
            [cultureinfo]::CurrentCulture = 'de-DE'; [cultureinfo]::CurrentUICulture = 'fr-FR'
            $r = (Get-Kinds (Invoke-Stage $s (New-Stage Get-State @{} Stateful) -TestHost $h) Output)[0].Data
        }
        finally { [cultureinfo]::CurrentCulture, [cultureinfo]::CurrentUICulture = $old }
        $r.Culture | Should -Be de-DE; $r.UICulture | Should -Be fr-FR; $r.Width | Should -Be 77; $r.Height | Should -Be 33
        (Get-State).Culture | Should -Be "$($old[0])"
    }
    It 'copies shared variables by value with every call' {
        $s = New-StateSession -Set @{ ShareVariable = 'mxcShared' }; $mxcShared = @{ a = 1 }; (Get-State).Shared.a | Should -Be 1
        $mxcShared.a = 2; (Get-State).Shared.a | Should -Be 2; $mxcShared = { 1 + 1 }; (Get-State).Shared | Should -Be ' 1 + 1 '
        Remove-Variable mxcShared; (Get-State).HasShared | Should -BeFalse
    }
    It 'sends only the preferences with StateSync None' {
        $start = "$PWD"; $s = New-StateSession @{ StateSync = "None" }; $s.EnsureStarted(); Set-Location $work; $env:MXC_T_MODE = "none"
        try { $WhatIfPreference = $true; $r = Get-State; $r.Location | Should -Not -Be $work; $r.WhatIf | Should -BeTrue; $null = Get-State; (Get-State).Mode | Should -BeNullOrEmpty } finally { Set-Location $start; $env:MXC_T_MODE = $null }
    }
}
