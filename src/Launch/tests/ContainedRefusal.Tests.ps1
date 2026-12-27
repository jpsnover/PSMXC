BeforeAll {
    . "$PSScriptRoot/RealSetup.ps1"
    $box = New-Sandbox $TestDrive
    $work = $box.Work
    $policy = $box.Policy

    # Writes a marker if it runs at all, contained or not: the folder is one the good policy lets a container write.
    Set-Content "$work/probe.ps1" 'param($Tag) Set-Content "$PSScriptRoot/ran-$Tag.txt" x'
    $cmdlets = [ordered]@{
        'Start-MxcProcess'  = { param($p) Start-MxcProcess pwsh '-NoProfile', '-File', "$work/probe.ps1", 'Process' -MxcPolicy $p -Wait }
        'Invoke-MxcNative'  = { param($p) Invoke-MxcNative -MxcPolicy $p -- pwsh -NoProfile -File "$work/probe.ps1" Native }
        'Invoke-MxcCommand' = { param($p) Invoke-MxcCommand -MxcPolicy $p { Set-Content "$using:work/ran-Command.txt" x } }
        'Start-MxcJob'      = { param($p) Start-MxcJob -MxcPolicy $p { Set-Content "$using:work/ran-Job.txt" x } | Receive-Job -Wait -AutoRemoveJob }
        'Enter-MxcSession'  = { param($p) Enter-MxcSession $p }
    }
    if ($IsWindows) {
        $cmdlets['Invoke-MxcLearning'] = { param($p) Invoke-MxcLearning -MxcPolicy $p { Set-Content "$using:work/ran-Learning.txt" x } }
    }
    function Get-Refusal([scriptblock] $Launch, $Argument) {
        try { $null = & $Launch $Argument } catch { return $_ }
    }
}

Describe 'A launch that cannot be contained' {
    BeforeEach {
        Set-Location $work
        Remove-Item "$work/ran-*.txt" -ErrorAction Ignore
    }

    It 'refuses <Problem> on every launch cmdlet: stable ErrorId, the policy, the field, and nothing starts' -ForEach @(
        @{ Problem = 'a working directory the policy does not grant'; ErrorId = 'MxcWorkingDirectoryNotGranted'; Field = 'filesystem\.readonlyPaths' }
        @{ Problem = 'a network rule MXC cannot express'; ErrorId = 'MxcInvalidPolicy'; Field = 'network\.egress\.allow' }
        @{ Problem = 'a backend this system does not have'; ErrorId = 'Mxc(InvalidPolicy|PolicyNotEnforced)'; Field = 'containment' }
    ) {
        $refused = $policy.Clone()
        switch ($Field) {
            'filesystem\.readonlyPaths' { Set-Location $TestDrive }
            'network\.egress\.allow' { $refused.EgressAllow.Add([Microsoft.PowerShell.Mxc.MxcNetworkRule]::new('nope', 'tcp', 443)) }
            'containment' { $refused.Containment = $IsWindows ? 'seatbelt' : 'processcontainer' }
        }
        foreach ($name in $cmdlets.Keys) {
            $failure = Get-Refusal $cmdlets[$name] $refused
            $failure | Should -Not -BeNullOrEmpty -Because "$name has to refuse"
            # Learning mode says first that it has no denial capture for another backend.
            $expected = $name -eq 'Invoke-MxcLearning' -and $Field -eq 'containment' ? 'MxcLearningUnavailable' : $ErrorId
            $failure.FullyQualifiedErrorId | Should -Match "^($expected)," -Because $name
            $failure.TargetObject | Should -BeOfType ([Microsoft.PowerShell.Mxc.MxcPolicy]) -Because $name
            $failure.TargetObject.Name | Should -Be 'ContainedTest' -Because $name
            "$($failure.ErrorDetails.Message) $($failure.Exception.Message)" | Should -Match $Field -Because $name
        }
        "$work/ran-*.txt" | Should -Not -Exist
        Get-MxcContainer | Should -BeNullOrEmpty
    }

    It 'starts nothing for <Problem>, on every launch cmdlet' -ForEach @(
        @{ Problem = 'a policy name nobody registered' }
        @{ Problem = 'a policy file that does not exist' }
        @{ Problem = 'a policy file that is not JSON' }
    ) {
        $bad = switch ($Problem) {
            'a policy name nobody registered' { "NoSuchPolicy$([guid]::NewGuid().ToString('n').Substring(0, 8))" }
            'a policy file that does not exist' { Join-Path $TestDrive 'no-such.mxc.json' }
            'a policy file that is not JSON' { $file = Join-Path $TestDrive 'broken.mxc.json'; Set-Content $file '{ "version": '; $file }
        }
        foreach ($name in $cmdlets.Keys) {
            $failure = Get-Refusal $cmdlets[$name] $bad
            $failure.FullyQualifiedErrorId | Should -BeLike 'Mxc*' -Because $name
        }
        "$work/ran-*.txt" | Should -Not -Exist
        Get-MxcContainer | Should -BeNullOrEmpty
    }

    It 'starts nothing for a backend this system does not have, even with -AllowUnenforced' {
        $other = $policy.Clone()
        $other.Containment = $IsWindows ? 'seatbelt' : 'processcontainer'
        $failure = $null
        try { Invoke-MxcNative -MxcPolicy $other -AllowUnenforced -- pwsh -NoProfile -File "$work/probe.ps1" Native } catch { $failure = $_ }
        $failure.FullyQualifiedErrorId | Should -BeLike 'Mxc*'
        "$work/ran-*.txt" | Should -Not -Exist
    }

    It 'starts nothing for Start-MxcProcess -<_>' -ForEach 'Verb', 'Credential' {
        $splat = @{ $_ = 'runas' }
        $failure = $null
        try { Start-MxcProcess pwsh '-NoProfile', '-File', "$work/probe.ps1", 'Process' -MxcPolicy $policy -Wait @splat } catch { $failure = $_ }
        $failure.FullyQualifiedErrorId | Should -BeLike 'MxcUnsupportedParameter,*'
        "$work/ran-*.txt" | Should -Not -Exist
    }

    It 'stays contained when the MXC executor is missing' {
        $saved = $env:MXC_EXEC_PATH
        # A folder of its own: one that holds $work would be refused for another reason (the container could write there).
        $env:MXC_EXEC_PATH = Join-Path ([IO.Path]::GetTempPath()) "mxc-none-$([guid]::NewGuid().ToString('n').Substring(0, 8))" no-executor
        try { $out = Invoke-MxcNative -MxcPolicy $policy -- pwsh -NoProfile -Command "Get-Content '$($box.Secret)' -ErrorAction Ignore; 'ran'" }
        finally { $env:MXC_EXEC_PATH = $saved }
        $out | Should -Be 'ran'
    }
}
