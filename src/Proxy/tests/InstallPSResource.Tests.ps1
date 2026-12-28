# Install-PSResource -MxcPolicy (design D51), with doubles for the policy and session services and a stand-in for the
# original. InstallPSResource.Container.Tests.ps1 uses the original itself where its folders can be redirected.
BeforeDiscovery { $script:engines = @(@{ Engine = 'this PowerShell' }, @{ Engine = 'PowerShell 7.4' }) }
BeforeAll {
    . $PSScriptRoot/ProxyTest.ps1; . $PSScriptRoot/ContainedAsk.ps1
    $script:installFrom = $mods; $script:installTo = (New-Item -ItemType Directory (Join-Path $TestRoot installed)).FullName
    # The modules are found only where they are installed.
    $env:PSModulePath = Join-Path $PSHOME Modules
    . $PSScriptRoot/StandInInstaller.ps1 (Join-Path $TestRoot standin) $installFrom $installTo
    foreach ($n in 'AskPlain', 'AskOther') { New-AskModule $n -Version 1.0.0 }
    Set-Content (Join-Path $installFrom AskOther needs.txt) AskPlain
    function Reset-Install { Reset-Ask; Get-ChildItem $installTo | Remove-Item -Recurse -Force; Get-ChildItem (Join-Path $TestRoot cache) -ErrorAction Ignore | Remove-Item -Recurse -Force }
    function Get-Queries { [int]($Sessions.Ever | Measure-Object MetadataQueries -Sum).Sum }
    function Test-Ours { (Install-PSResource AskMissing -MxcPolicy Mine 2>&1).FullyQualifiedErrorId -like 'InstallPackageFailure*' }
}
AfterAll { Remove-Ask }

Describe 'Install-PSResource -MxcPolicy' {
    BeforeEach { Reset-Install }
    It 'makes the proxy, so the first import asks no container' {
        $before = Get-Queries
        Install-PSResource AskPlain -MxcPolicy Mine | Should -BeNullOrEmpty
        Get-Queries | Should -Be ($before + 1)
        $Sessions.All.Count | Should -Be 0 -Because 'the container that was asked ends again'
        (Import-Module AskPlain -MxcPolicy Mine -PassThru).MxcPolicy.Name | Should -Be Mine
        Get-Queries | Should -Be ($before + 1)
        $MxcRanInHost | Should -BeNullOrEmpty
    }
    It 'returns what was installed only with -PassThru, and makes no proxy for a module that came along' {
        $before = Get-Queries
        (Install-PSResource AskOther -MxcPolicy Mine -PassThru).Name | Should -Be AskPlain, AskOther
        Get-Queries | Should -Be ($before + 1)
    }
    It 'takes pipeline input, by value and by property' {
        $before = Get-Queries
        Find-PSResource AskPlain | Install-PSResource -MxcPolicy Mine
        'AskOther' | Install-PSResource -MxcPolicy Mine
        [pscustomobject]@{ Name = 'AskYes'; Version = '1.0' } | Install-PSResource -MxcPolicy Mine -Verbose 4>&1 | Out-String | Should -BeLike '*installs AskYes 1.0*'
        Get-Queries | Should -Be ($before + 3)
    }
    It 'installs nothing with a policy that can''t be used: <Case>' -ForEach @(@{ Case = 'unknown'; Policy = { 'NoSuchPolicy' }; Id = 'MxcPolicyNotFound' }, @{ Case = 'permissive'; Policy = { $p = New-TestPolicy Loose; $p.Capabilities.Add('permissiveLearningMode'); $p }; Id = 'MxcPermissivePolicy' }) {
        $policy = & $Policy
        Get-MxcErrorId { Install-PSResource AskPlain -MxcPolicy $policy } | Should -Be $Id
        Get-ChildItem $installTo | Should -BeNullOrEmpty
    }
    It 'installs nothing when part of the policy is not enforced, unless -AllowUnenforced' {
        $Policies.Gaps.Add([Microsoft.PowerShell.Mxc.MxcEnforcementGap]::new('network.egress', 'fake', 'not here'))
        try {
            Get-MxcErrorId { Install-PSResource AskPlain -MxcPolicy Mine } | Should -Be MxcUnenforcedPolicy
            Get-ChildItem $installTo | Should -BeNullOrEmpty
            Install-PSResource AskPlain -MxcPolicy Mine -AllowUnenforced -WarningAction Ignore
            Join-Path $installTo AskPlain | Should -Exist
        }
        finally { $Policies.Gaps.Clear() }
    }
    It 'says so when the module is installed but its proxy can''t be made' {
        $good = $Sessions.Metadata['AskPlain']; $Sessions.Metadata['AskPlain'] = '{'
        try { Install-PSResource AskPlain -MxcPolicy Mine -ErrorAction SilentlyContinue -ErrorVariable e } finally { $Sessions.Metadata['AskPlain'] = $good }
        "$($e[0])" | Should -BeLike 'AskPlain 1.0.0 was installed, but its proxy could not be made:*'
        $e[0].FullyQualifiedErrorId | Should -BeLike 'Mxc*'
        $MxcRanInHost | Should -BeNullOrEmpty
    }
    It 'sums up at the end which of several modules have no proxy' {
        $good = $Sessions.Metadata['AskPlain']; $Sessions.Metadata['AskPlain'] = '{'
        try { Install-PSResource AskPlain, AskYes -MxcPolicy Mine -ErrorAction SilentlyContinue -ErrorVariable e -WarningAction SilentlyContinue -WarningVariable w } finally { $Sessions.Metadata['AskPlain'] = $good }
        $e.Count | Should -Be 1
        "$($w[-1])" | Should -Be '1 of 2 installed modules have no proxy yet: AskPlain 1.0.0 (MxcMetadataInvalid). The errors above say why.'
    }
    It 'passes on what the original reports, also when the caller merges the streams' {
        Install-PSResource AskMissing -MxcPolicy Mine -ErrorVariable e -ErrorAction SilentlyContinue
        $? | Should -BeFalse
        $e.Count | Should -Be 1
        $e[0].FullyQualifiedErrorId | Should -Be 'InstallPackageFailure,StandIn.Install'
        $all = @(Install-PSResource AskMissing, AskPlain -MxcPolicy Mine -Verbose -PassThru *>&1)
        ($all | Where-Object { $_ -is [Management.Automation.ErrorRecord] }).FullyQualifiedErrorId | Should -Be 'InstallPackageFailure,StandIn.Install'
        "$($all | Where-Object { $_ -is [Management.Automation.VerboseRecord] })" | Should -BeLike '*the original installs AskPlain*'
        ($all | Where-Object Type -EQ Module).Name | Should -Be AskPlain
        $w = Install-PSResource AskPlain -MxcPolicy Mine 3>&1
        "$w" | Should -Be 'AskPlain is already installed'
        # Every entry once, added to what is there, from the original and from us.
        $w = [Collections.ArrayList]@('before'); $good = $Sessions.Metadata['AskOther']; $Sessions.Metadata['AskOther'] = '{'
        try { 'AskMissing', 'AskPlain', 'AskOther' | Install-PSResource -MxcPolicy Mine -WarningVariable +w -WarningAction SilentlyContinue -ErrorVariable e -ErrorAction SilentlyContinue } finally { $Sessions.Metadata['AskOther'] = $good }
        "$w" | Should -Be 'before AskPlain is already installed AskPlain is already installed'
        $e.Count | Should -Be 2
        "$($e[1])" | Should -BeLike 'AskOther 1.0.0 was installed, but*'
    }
    It 'makes nothing with -WhatIf, or when the original fails' {
        $before = Get-Queries
        Install-PSResource AskPlain -MxcPolicy Mine -WhatIf
        Install-PSResource AskMissing -MxcPolicy Mine -ErrorAction SilentlyContinue
        Get-Queries | Should -Be $before
        Get-ChildItem $installTo | Should -BeNullOrEmpty
    }
}

Describe 'Install-PSResource without -MxcPolicy' {
    BeforeEach { Reset-Install }
    It 'only installs, with the original''s output, streams, errors and $?' {
        $before = Get-Queries
        $r = Install-PSResource AskPlain -PassThru -Verbose *>&1
        @($r | Where-Object { $_ -is [Management.Automation.VerboseRecord] })[0] | Should -BeLike 'the original installs AskPlain*'
        ($r | Where-Object { $_ -isnot [Management.Automation.VerboseRecord] }).Name | Should -Be AskPlain
        Install-PSResource AskPlain -WarningVariable w -WarningAction SilentlyContinue
        "$w" | Should -Be 'AskPlain is already installed'
        Install-PSResource AskMissing -ErrorVariable e -ErrorAction SilentlyContinue
        $? | Should -BeFalse
        $e.Count | Should -Be 1
        $e[0].FullyQualifiedErrorId | Should -Be 'InstallPackageFailure,StandIn.Install'
        $e[0].InvocationInfo.ScriptName | Should -Be $PSCommandPath
        (Find-PSResource AskOther, AskYes | Install-PSResource -PassThru).Name | Should -Be AskOther, AskYes
        ([pscustomobject]@{ Name = 'AskNeeds' }, [pscustomobject]@{ Name = 'AskNests' } | Install-PSResource -PassThru).Name | Should -Be AskNeeds, AskNests
        Get-Queries | Should -Be $before
    }
    It 'refuses -AllowUnenforced' { Get-MxcErrorId { Install-PSResource AskPlain -AllowUnenforced } | Should -Be MxcPolicyRequired }
}

Describe 'Which Install-PSResource runs' {
    It 'is ours, also after the original''s module was loaded, by name and through its alias' {
        Import-Module Microsoft.PowerShell.PSResourceGet -Force
        Test-Ours | Should -BeTrue
        $null = Find-PSResource AskPlain
        Test-Ours | Should -BeTrue
        Set-Alias isres Install-PSResource
        (isres AskMissing -MxcPolicy Mine 2>&1).FullyQualifiedErrorId | Should -BeLike 'InstallPackageFailure*'
    }
    It 'is the original by its full name' {
        { Microsoft.PowerShell.PSResourceGet\Install-PSResource AskPlain -MxcPolicy Mine } | Should -Throw '*MxcPolicy*'
    }
    It 'is a function of the user''s, when there is one' {
        function Install-PSResource { 'mine' }
        Install-PSResource | Should -Be mine
    }
    It 'is the original again after our module is removed' {
        $r = & ([Environment]::ProcessPath) -NoProfile -NonInteractive -Command "Microsoft.PowerShell.Core\Import-Module '$env:MXC_TEST_MODULE'; Import-Module Microsoft.PowerShell.PSResourceGet; Remove-Module Microsoft.PowerShell.Mxc; (Get-Command Install-PSResource).Source; try { Install-PSResource x -MxcPolicy y } catch { `$_.FullyQualifiedErrorId }"
        $r | Should -Be 'Microsoft.PowerShell.PSResourceGet', 'NamedParameterNotFound,StandIn.Install'
    }
}

Describe 'The parameters of Install-PSResource, on <Engine>' -ForEach $engines {
    # The engine adds [Credential] to a run-time parameter of type PSCredential: a user name asks for the password, where the original refuses it.
    It 'are those of the original, and ours; only -Credential also takes a user name' {
        $file = Join-Path $TestRoot parameters.ps1
        Set-Content $file @'
param($Module)
function Show($c) {
    "$($c.DefaultParameterSet): $(($c.ParameterSets.Name | Sort-Object) -join ', ')"
    foreach ($p in $c.Parameters.Values | Where-Object Name -NotIn MxcPolicy, AllowUnenforced | Sort-Object Name) {
        "-$($p.Name) [$($p.ParameterType)] $($p.Aliases)"
        foreach ($a in $p.Attributes) { if ($a -is [Parameter]) { "  $($a.ParameterSetName) $($a.Position) $($a.Mandatory) $($a.ValueFromPipeline) $($a.ValueFromPipelineByPropertyName)" } elseif ("$a" -notlike '*Nullable*') { "  $a" } }
    }
}
$original = Get-Command Microsoft.PowerShell.PSResourceGet\Install-PSResource
Import-Module $Module
$ours = Get-Command Microsoft.PowerShell.Mxc\Install-PSResource
"$($ours.Parameters.ContainsKey('MxcPolicy'))"; "$($original.Version)"
$a = @(Show $original); $b = @(Show $ours); "$($a.Count -gt 40)"
# In order, once the one line is gone that may differ.
$extra = [Collections.Generic.List[string]]$b; "$($extra.Remove('  System.Management.Automation.CredentialAttribute'))"
foreach ($i in 0..([Math]::Max($a.Count, $extra.Count) - 1)) { if ($a[$i] -cne $extra[$i]) { "$($a[$i]) => $($extra[$i])" } }
'@
        $exe = $Engine -eq 'PowerShell 7.4' ? $env:MXC_TEST_PWSH74 : [Environment]::ProcessPath
        # The real original here: only its parameters are looked at.
        $old = $env:PSModulePath; $env:PSModulePath = ''
        try { $r = & $exe -NoProfile -NonInteractive -File $file $env:MXC_TEST_MODULE 2>&1 } finally { $env:PSModulePath = $old }
        $r[0] | Should -Be True
        $r[1] | Should -Not -Be 9.9
        $r[2] | Should -Be True
        $r[3] | Should -Be True
        $r | Select-Object -Skip 4 | Should -BeNullOrEmpty
    }
}
