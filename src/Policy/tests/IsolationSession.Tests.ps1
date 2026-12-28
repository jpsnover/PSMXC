# MXC's isolation session backend takes no file rules, no limits on the network and no ui section. What it refuses is
# asked of the real executor's validation (--dry-run), which starts nothing; what it accepts is also run, where the
# machine has session containers. An executor of another architecture than the machine's says it has none.
BeforeDiscovery {
    $hasSessions = $IsWindows -and (& $env:MXC_EXEC_PATH --probe 2>$null | ConvertFrom-Json).probes.isolationSessionAvailable
}

BeforeAll {
    . "$PSScriptRoot/Helpers.ps1"
    Set-TestStore (New-TestRoot store)
    $script:root = New-TestRoot session

    # A policy that asks for nothing a session container lacks.
    function New-OpenPolicy {
        $p = New-MxcPolicy -Containment IsolationSession
        $p.EgressDefaultAllow = $p.IngressDefaultAllow = $p.HostLoopbackAllow = $true
        $p.UiDisable = $false; $p.UiInjection = $true; $p.Clipboard = 'All'
        $p
    }
    function New-Spec {
        $environment = [Collections.Generic.Dictionary[string, string]]::new()
        $filtered = $Service.FilterEnvironment((New-MxcPolicy), $environment)
        foreach ($k in $filtered.Keys) { $environment[$k] = $filtered[$k] }
        # No working directory: the backend takes no grant that could cover one.
        [Microsoft.PowerShell.Mxc.MxcProcessSpec]::new('cmd.exe /c exit 0', [NullString]::Value, $environment, 60000)
    }
}

Describe 'What the module says about a session container' {
    It 'lists it as taking no file rules, no network rules and no UI policy' {
        $backend = Get-MxcBackend -All | Where-Object Name -eq isolation_session
        $backend.FileRules, $backend.DenyPaths, $backend.NetworkRules, $backend.Ui | Should -Be $false, $false, $false, $false
        $backend.Notes | Should -Match 'No file rules'
        $backend.Notes | Should -Match 'cannot start'
    }
    It 'reports <Field> as a gap' -ForEach @(
        @{ Field = 'filesystem.readonlyPaths'; Parameter = 'ReadOnly' }
        @{ Field = 'filesystem.readwritePaths'; Parameter = 'ReadWrite' }
        @{ Field = 'filesystem.deniedPaths'; Parameter = 'Deny' }
    ) {
        $rule = @{ $Parameter = $root }
        $p = New-OpenPolicy | Add-MxcFileRule @rule
        @($Service.GetEnforcementGaps($p).Field | Where-Object { $_ -like 'filesystem.*' }) | Should -Be @($Field)
    }
    It 'reports no file or network gap for a policy that asks for neither' {
        @($Service.GetEnforcementGaps((New-OpenPolicy)).Field | Where-Object { $_ -match '^(filesystem|network|ui)' }) | Should -BeNullOrEmpty
    }
}

Describe 'A session container request (Windows: the backend exists only there)' {
    BeforeAll {
        if (-not $IsWindows) { return }
        . "$PSScriptRoot/../../Runtime/tests/CollectAudit.ps1"
        function Test-WithMxc([string] $Json) {
            $file = Join-Path $root 'request.json'
            Set-Content $file $Json
            $out = & $env:MXC_EXEC_PATH --config $file --dry-run 2>&1 | Out-String
            [pscustomobject]@{ Code = $LASTEXITCODE; Text = $out }
        }
    }

    It 'passes MXC''s validation, with no ui section, when the policy asks for nothing it lacks (Windows)' -Skip:(-not $IsWindows) {
        $json = $Service.ToMxcJson((New-OpenPolicy), (New-Spec))
        (ConvertTo-Hashtable $json).Keys | Should -Not -Contain ui
        $check = Test-WithMxc $json
        $check.Code | Should -Be 0 -Because $check.Text
    }
    It 'runs as another user, with the variables given and none of the host''s own (Windows with session containers)' -Skip:(-not $hasSessions) {
        $spec = New-Spec
        $spec.Environment['MXC_GIVEN'] = 'GIVEN-VALUE'
        $env:MXC_HOST_ONLY = 'HOST-ONLY-VALUE'
        $json = $Service.ToMxcJson((New-OpenPolicy), $spec) -replace 'cmd\.exe /c exit 0', 'cmd.exe /c whoami & set & echo RAN-TO-END'
        $file = Join-Path $root 'run.json'
        Set-Content $file $json
        $out = & $env:MXC_EXEC_PATH --config $file 2>&1 | Out-String
        $LASTEXITCODE | Should -Be 0 -Because $out
        $out | Should -Match 'RAN-TO-END'
        $out | Should -Match 'MXC_GIVEN=GIVEN-VALUE'
        $out | Should -Not -Match 'HOST-ONLY-VALUE'
        $out | Should -Not -Match ([regex]::Escape((whoami)))
    }
    It 'leaves UI restrictions out of the request and reports them as gaps (Windows)' -Skip:(-not $IsWindows) {
        $p = New-OpenPolicy
        $p.UiDisable = $true
        @($Service.GetEnforcementGaps($p).Field) | Should -Contain 'ui.disable'
        $check = Test-WithMxc $Service.ToMxcJson($p, (New-Spec))
        $check.Code | Should -Be 0 -Because $check.Text
    }
    It 'is what MXC refuses with <Name> in it (Windows)' -Skip:(-not $IsWindows) -ForEach @(
        @{ Name = 'a read-only path'; Section = 'filesystem'; Value = @{ readonlyPaths = @('C:\x') }; Says = 'filesystem policy is not supported' }
        @{ Name = 'a denied path'; Section = 'filesystem'; Value = @{ deniedPaths = @('C:\x') }; Says = 'filesystem policy is not supported' }
        @{ Name = 'an open ui section'; Section = 'ui'; Value = @{ disable = $false; clipboard = 'all'; injection = $true }; Says = 'UI policy is not supported' }
        @{ Name = 'egress denied'; Section = 'network'; Value = @{ egress = @{ default = 'deny' }; ingress = @{ default = 'allow'; hostLoopback = 'allow' } }; Says = 'requires an explicit network policy' }
    ) {
        $request = ConvertTo-Hashtable $Service.ToMxcJson((New-OpenPolicy), (New-Spec))
        $request[$Section] = $Value
        $check = Test-WithMxc ($request | ConvertTo-Json -Depth 10)
        $check.Code | Should -Not -Be 0
        $check.Text | Should -Match $Says
    }
    It 'is refused by this module, naming <Field> (Windows)' -Skip:(-not $IsWindows) -ForEach @(
        @{ Field = 'filesystem.readonlyPaths'; Change = { param($p) $p.ReadOnlyPaths.Add($root) } }
        @{ Field = 'filesystem.readwritePaths'; Change = { param($p) $p.ReadWritePaths.Add($root) } }
        @{ Field = 'filesystem.deniedPaths'; Change = { param($p) $p.DeniedPaths.Add($root) } }
        @{ Field = 'network.egress.default'; Change = { param($p) $p.EgressDefaultAllow = $false } }
        @{ Field = 'network.ingress.hostLoopback'; Change = { param($p) $p.HostLoopbackAllow = $false } }
    ) {
        $p = New-OpenPolicy
        & $Change $p
        Assert-Refused { $Service.ToMxcJson($p, (New-Spec)) } MxcInvalidPolicy $Field
    }
    It 'fails Test-MxcPolicy with the gap and this module''s reason (Windows)' -Skip:(-not $IsWindows) {
        $p = New-OpenPolicy
        $p.ReadOnlyPaths.Add($root)
        $result = Test-MxcPolicy $p -Backend IsolationSession -WarningAction SilentlyContinue
        @($result.Gaps.Field) | Should -Contain 'filesystem.readonlyPaths'
        $result.IsValid | Should -BeFalse
        $result.Error | Should -Match 'takes no file rules'
        $result.MxcCheck | Should -Match 'this module already refuses'
    }
    It 'is not launched, with or without -AllowUnenforced (Windows)' -Skip:(-not $IsWindows) {
        $p = New-OpenPolicy
        $p.ReadOnlyPaths.Add($root)
        $launcher = [Microsoft.PowerShell.Mxc.MxcServices]::Get[Microsoft.PowerShell.Mxc.IMxcLauncher]()
        foreach ($case in @(@($false, 'MxcPolicyNotEnforced'), @($true, 'MxcInvalidPolicy'))) {
            $request = [Microsoft.PowerShell.Mxc.MxcLaunchRequest]::new($p, (New-Spec))
            $request.AllowUnenforced = $case[0]
            Assert-Refused { $launcher.Start($request) } $case[1] 'filesystem.readonlyPaths'
        }
        $auditRecords.Count | Should -Be 0
    }
}
