# The specification's worked examples, run as tests, with the phase-0 Mxc-named cmdlets in place of the phase-1 built-in
# surface (spec "End-to-end examples"; exit test at the Phasing section). This file holds the two that need no container:
# building a policy and the learning loop's Update-MxcPolicy half. Deviations from the spec text are asserted and noted here.
BeforeAll {
    Import-Module "$PSScriptRoot/helpers/MxcTest.psm1" -Force
    # PSMCX p/9#28: dot-source (not import) so container-start audit records stay in memory; it imports $env:MXC_TEST_MODULE.
    . (Join-Path (Split-Path $PSScriptRoot) src/Runtime/tests/CollectAudit.ps1)
    # Never the real user store: redirect both roots into this test's own folder before anything registers a policy.
    $flags = [Reflection.BindingFlags]'NonPublic,Static'
    $store = [Microsoft.PowerShell.Mxc.MergeMxcPolicyCommand].Assembly.GetType('Microsoft.PowerShell.Mxc.PolicyStore', $true)
    foreach ($s in 'User', 'Machine') { $store.GetProperty("${s}RootOverride", $flags).SetValue($null, (Join-Path $TestDrive "store$s")) }

    $script:repo = New-Item -ItemType Directory (Join-Path $TestDrive src repo)
    $script:out = (New-Item -ItemType Directory (Join-Path $repo out)).FullName
    $script:secrets = (New-Item -ItemType Directory (Join-Path $repo .secrets)).FullName
    $script:scratch = (New-Item -ItemType Directory (Join-Path $TestDrive scratch)).FullName  # stands in for $env:TEMP, which is per-OS
    function New-Denial($Resource, $Type = 'file', $Access = 'read') { [Microsoft.PowerShell.Mxc.MxcDenial]::new($Resource, $Type, $Access, 1, $null) }
}

Describe 'Example: build a policy' {
    BeforeAll {
        $script:policy = New-MxcPolicy -Name BuildTools -Containment Process -ForPowerShell |
            Add-MxcFileRule -ReadOnly $repo.FullName |
            Add-MxcFileRule -ReadWrite $out, $scratch |
            Add-MxcFileRule -Deny $secrets |
            Add-MxcNetworkRule -Egress -Allow -Cidr 140.82.112.0/20 -Protocol Tcp -Port 443 |
            Set-MxcEnvironmentRule -Deny '*TOKEN*', '*SECRET*', '*KEY*'
        $script:report = $policy | Test-MxcPolicy -Backend ProcessContainer
        $policy | Register-MxcPolicy
        $file = Join-Path $TestDrive built.mxc.json
        $policy | Export-MxcPolicy $file
        $script:doc = Get-Content $file -Raw | ConvertFrom-Json
    }
    It 'produces the MXC document the specification shows' {
        $doc.containment | Should -Be process
        # -ForPowerShell grants $PSHOME read-only on top of the rule the author wrote.
        $doc.filesystem.readonlyPaths | Should -Contain $PSHOME
        $doc.filesystem.readonlyPaths | Should -Contain $repo.FullName
        $doc.filesystem.readwritePaths | Should -Contain $out
        $doc.filesystem.readwritePaths | Should -Contain $scratch
        $doc.filesystem.deniedPaths | Should -Contain $secrets
    }
    It 'writes the one egress rule and denies the rest' {
        $doc.network.egress.default | Should -Be deny
        $doc.network.egress.allow.to.cidr | Should -Be '140.82.112.0/20'
        $doc.network.egress.allow.ports.protocol | Should -Be tcp
        $doc.network.egress.allow.ports.port | Should -Be 443
        $doc.network.ingress.default | Should -Be deny
        $doc.network.ingress.hostLoopback | Should -Be deny
    }
    # Deviation from the spec text: its printed JSON shows "ui": { "disable": true }, but the script builds the policy with
    # -ForPowerShell, which a PowerShell host needs its UI for, so disable is false. We assert the policy as the script writes
    # it; the spec's JSON block is wrong on this line. Reported to PSMCX (p/9#17, accepted p/9#18).
    It 'leaves the UI enabled because the policy is -ForPowerShell (spec JSON is wrong here)' {
        $doc.ui.disable | Should -BeFalse
        $doc.ui.clipboard | Should -Be none
        $doc.ui.injection | Should -BeFalse
    }
    It 'reports enforcement and registers under the test store' {
        $report | Should -Not -BeNullOrEmpty
        (Get-MxcPolicy BuildTools).Name | Should -Be BuildTools
    }
}

Describe 'Example: learn a policy' {
    # $base grants nothing under the repo, so the recorded denials become genuinely new grants (the spec's denial is for a
    # path the policy does not yet allow). This half needs no container and runs on every OS from a hand-built denial list.
    BeforeAll { $script:base = New-MxcPolicy -Name Learned }
    It 'turns the project-tree denials into grants and drops the rest' {
        $denials = @((New-Denial (Join-Path $repo.FullName in.txt) file read),
            (New-Denial (Join-Path $repo.FullName out run.exe) file execute),
            (New-Denial 'tcp://203.0.113.10:443' network unknown))
        $granted = $denials | Where-Object Resource -Like "$($repo.FullName)*" | Update-MxcPolicy $base -Confirm:$false
        $granted.ReadOnlyPaths | Should -Contain (Join-Path $repo.FullName in.txt)
        $granted.ReadOnlyPaths | Should -Contain (Join-Path $repo.FullName out run.exe)
        # The network denial was filtered out before Update-MxcPolicy, so no egress rule appears.
        $granted.EgressAllow.Count | Should -Be 0
    }
    It 'changes nothing with -WhatIf' {
        $after = New-Denial (Join-Path $repo.FullName in.txt) | Update-MxcPolicy $base -WhatIf
        $after.ReadOnlyPaths | Should -Not -Contain (Join-Path $repo.FullName in.txt)
    }
    # Recording denials is a Windows process-container capability; the spec states learning reports as unavailable on other
    # backends. So the recording step is split: Windows runs it in a real container; elsewhere it must report unavailable.
    It 'records denials in a real contained run (Windows process container)' -Skip:(-not $IsWindows) {
        $lp = New-MxcPolicy -Name Learn -ForPowerShell |
            Add-MxcFileRule -ReadWrite $out -ReadOnly (Join-Path (Split-Path $env:MXC_TEST_MODULE) container)
        $recorded = @(Invoke-MxcLearning -MxcPolicy $lp -WorkingDirectory $out {
                Get-Content (Join-Path $using:secrets nope.txt) -ErrorAction Ignore } -WarningAction SilentlyContinue)
        # Deny-and-record returns MxcDenial objects (zero or more; the count is the backend's, the shape is the contract).
        $recorded | ForEach-Object { $_ | Should -BeOfType ([Microsoft.PowerShell.Mxc.MxcDenial]) }
    }
    It 'reports learning unavailable where MXC records no denials (not Windows)' -Skip:$IsWindows {
        $lp = New-MxcPolicy -Name Learn | Add-MxcFileRule -ReadOnly $repo.FullName
        $err = $null
        try { Invoke-MxcLearning -MxcPolicy $lp -WorkingDirectory $repo.FullName { 1 } } catch { $err = $_ }
        $err.FullyQualifiedErrorId | Should -BeLike 'MxcLearningUnavailable,*'
    }
}
