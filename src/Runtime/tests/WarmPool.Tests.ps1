BeforeAll {
    . "$PSScriptRoot/Helpers.ps1"
    function Wait-Warm($Policy, [int] $Count = 1, [int] $Seconds = 40) {
        for ($i = 0; $i -lt $Seconds * 20; $i++) { $w = @(Get-MxcContainer -PolicyName "$($Policy.Name)*" | Where-Object Kind -eq Warm); if ($w.Count -eq $Count -and -not (Test-Filling)) { return $w }; Start-Sleep -Milliseconds 50 }
        throw "Not $Count warm containers within $Seconds seconds."
    }
    # A container is listed as soon as it is launched; it is in the pool only once its server has loaded.
    $flags = [Reflection.BindingFlags]'Instance,Static,Public,NonPublic'; $pools = $remoting.GetType().Assembly.GetType('Microsoft.PowerShell.Mxc.Runtime.WarmPool').GetField('s_pools', $flags).GetValue($null)
    function Test-Filling { foreach ($p in @($pools.Values)) { if ($p.GetType().GetField('Filling', $flags).GetValue($p)) { return $true } }; $false }
    function Open-Session($Policy, [hashtable] $Set = @{}) {
        $o = [Microsoft.PowerShell.Mxc.MxcSessionOptions]::new(); $o.Dedicated = $true; foreach ($k in $Set.Keys) { $o.$k = $Set[$k] }
        $s = $sessions.GetOrCreate($Policy, $o); $s.AddModule($Gadgets); $s
    }
}

Describe 'A warm pool' {
    BeforeAll { $p = New-SessionPolicy Warm }
    AfterEach { if ($s) { $s.Dispose() }; Set-MxcWarmPool $p 0 }
    It 'gives a session its container once and starts another in its place' {
        Set-MxcWarmPool -MxcPolicy $p -Count 1; $first = Wait-Warm $p
        $s = Open-Session $p; $s.EnsureStarted(); $s.ProcessId | Should -Be $first.Id
        (Get-MxcContainer | Where-Object Id -eq $first.Id).Kind | Should -Be Session
        (Wait-Warm $p).Id | Should -Not -Be $first.Id
        $id = $s.ProcessId; $s.Dispose(); Wait-Gone $id | Should -BeTrue
    }
    It 'keeps as many as it was told to, and ends them when it is told 0' {
        Set-MxcWarmPool $p 2; $ids = (Wait-Warm $p 2).Id
        Set-MxcWarmPool $p 1; $left = (Wait-Warm $p 1).Id; $left | Should -BeIn $ids
        Set-MxcWarmPool $p 0; foreach ($i in $ids) { Wait-Gone $i | Should -BeTrue }
        $s = Open-Session $p; $s.EnsureStarted(); $s.ProcessId | Should -Not -BeIn $ids
    }
    It 'is waited for when its container is still starting' {
        Set-MxcWarmPool $p 1; $s = Open-Session $p; $s.EnsureStarted(); $s.State | Should -Be Open
        @(Get-MxcContainer -PolicyName Warm | Where-Object Kind -eq Session).Count | Should -Be 1
    }
    It 'gives the session the environment and culture of now' {
        $env:MXC_T_MODE = 'before'; Set-MxcWarmPool $p 1; $id = (Wait-Warm $p).Id
        try { $env:MXC_T_MODE = 'after'; $s = Open-Session $p; $s.AddModule((Join-Path $PSScriptRoot Modules Stateful Stateful.psm1)); (Get-Output $s (New-Stage Get-State @{} Stateful)).Mode | Should -Be after; $s.ProcessId | Should -Be $id }
        finally { $env:MXC_T_MODE = $null }
    }
    It 'starts a session itself when the container in it has gone' {
        Set-MxcWarmPool $p 1; $id = (Wait-Warm $p).Id; Stop-MxcContainer $id; Test-Process $id | Should -BeFalse
        $s = Open-Session $p; $s.EnsureStarted(); $s.State | Should -Be Open; $s.ProcessId | Should -Not -Be $id
    }
    It 'serves no session with another policy' {
        Set-MxcWarmPool $p 1; $id = (Wait-Warm $p).Id
        $q = $p.Clone(); $q.ReadOnlyPaths.Add((New-Work)); $s = Open-Session $q; $s.EnsureStarted(); $s.ProcessId | Should -Not -Be $id
        Test-Process $id | Should -BeTrue
    }
}

Describe 'A warm pool without state sync' {
    It 'does not give out a container whose environment is no longer the caller''s' {
        $p = New-SessionPolicy WarmNone; $p.Sidecar.StateSync = 'None'; $env:MXC_T_MODE = 'before'
        try {
            Set-MxcWarmPool $p 1; $id = (Wait-Warm $p).Id; $env:MXC_T_MODE = 'after'
            $s = Open-Session $p; $s.EnsureStarted(); $s.ProcessId | Should -Not -Be $id; Wait-Gone $id | Should -BeTrue
        }
        finally { $env:MXC_T_MODE = $null; Set-MxcWarmPool $p 0; if ($s) { $s.Dispose() } }
    }
}

Describe 'Set-MxcWarmPool' {
    It 'refuses at once a policy that cannot start, and names the field' {
        $p = New-SessionPolicy Refused; $null = $p.ReadOnlyPaths.Remove($PSHOME)
        $e = $null; try { Set-MxcWarmPool $p 1 } catch { $e = $_ }
        # Where every container can read the system's own folders the test's pwsh is still elsewhere.
        $e.FullyQualifiedErrorId | Should -Match '^MxcPwshNotGranted,'; $e.TargetObject.Name | Should -Be Refused; "$($e.ErrorDetails)$($e.Exception.Message)" | Should -Match 'filesystem.readonlyPaths'
        Get-MxcContainer -PolicyName Refused* | Should -BeNullOrEmpty
    }
    It 'refuses a policy that lets the container change the files this shell trusts' {
        $trusted = New-Work trusted; [Microsoft.PowerShell.Mxc.MxcHostFolders]::Register('a trusted test folder', [Func[string]]$trusted.ToString)
        $p = New-SessionPolicy Trusting; $p.ReadWritePaths.Add($trusted)
        { Set-MxcWarmPool $p 1 -AllowUnenforced } | Should -Throw -ErrorId 'MxcHostFolderWritable*'
    }
    It 'does nothing with -WhatIf' { $p = New-SessionPolicy WhatIfOnly; Set-MxcWarmPool $p 1 -WhatIf; Test-Filling | Should -BeFalse; Get-MxcContainer -PolicyName WhatIfOnly* | Should -BeNullOrEmpty }
    It 'refuses a count below 0' { { Set-MxcWarmPool (New-SessionPolicy) -1 } | Should -Throw -ErrorId 'ParameterArgumentValidationError*' }
}

Describe 'A PowerShell with a warm pool that ends' {
    It 'leaves no container behind after <Name>' -ForEach @{ Name = 'exit'; End = 'exit 0' }, @{ Name = 'removing the module'; End = 'Remove-Module Microsoft.PowerShell.Mxc -Force; "removed"; Start-Sleep 30' }, @{ Name = 'a crash'; End = '"crash"; Start-Sleep 30' } {
        $script = Join-Path (New-Work) pool.ps1; $out = Join-Path (New-Work) out.txt
        Set-Content $script @"
. '$PSScriptRoot/Helpers.ps1'; function New-Work { (New-Item -ItemType Directory ('$TestDrive/' + [guid]::NewGuid().ToString('n').Substring(0, 6))).FullName }
Set-MxcWarmPool (New-SessionPolicy Ending) 1
while (-not (`$c = Get-MxcContainer)) { Start-Sleep -Milliseconds 50 }; Start-Sleep 2
Set-Content '$out' `$c.Id
$End
"@
        $shell = Start-Process $pwsh -ArgumentList '-NoProfile', '-NonInteractive', '-File', "`"$script`"" -PassThru -NoNewWindow -RedirectStandardOutput (Join-Path (New-Work) console.txt)
        try {
            for ($n = 0; $n -lt 800 -and -not (Test-Path $out); $n++) { Start-Sleep -Milliseconds 50 }; Start-Sleep -Milliseconds 300
            $id = [int](Get-Content $out)
            if ($Name -eq 'a crash') { $shell.Kill() }
            Wait-Gone $id 15 | Should -BeTrue
        }
        finally { if (-not $shell.HasExited) { $shell.Kill() } }
    }
}
