# In tr-TR and az-Latn-AZ 'i' and 'I' are different letters, which must not change what a pattern matches.
BeforeAll {
    . "$PSScriptRoot/Helpers.ps1"
    Set-TestStore (New-TestRoot store)
}

Describe 'Environment patterns in the culture <_>' -ForEach 'tr-TR', 'az-Latn-AZ' {
    BeforeAll { $script:old = [cultureinfo]::CurrentCulture; [cultureinfo]::CurrentCulture = $_ }
    AfterAll { [cultureinfo]::CurrentCulture = $old }
    It 'applies the default denies' {
        $v = [Collections.Generic.Dictionary[string, string]]::new()
        foreach ($n in 'aws_credential_file', 'gitlab_private_token', 'plain_i') { $v[$n] = 'v' }
        $names = @($Service.FilterEnvironment((New-MxcPolicy), $v).Keys)
        $names | Should -Contain plain_i
        $names | Should -Not -Contain aws_credential_file
        $names | Should -Not -Contain gitlab_private_token
    }
    It 'allows names by case the way this OS compares them' {
        $v = [Collections.Generic.Dictionary[string, string]]::new(); $v['INPUT'] = 'v'
        $p = New-MxcPolicy | Set-MxcEnvironmentRule -Allow 'input'
        @($Service.FilterEnvironment($p, $v).Keys) -ccontains 'INPUT' | Should -Be $IsWindows
    }
    It 'keeps only what both allow lists match when merging' {
        $a = New-MxcPolicy | Set-MxcEnvironmentRule -Allow 'i*'
        $b = New-MxcPolicy | Set-MxcEnvironmentRule -Allow 'INPUT'
        $allowed = @(($a, $b | Merge-MxcPolicy).Sidecar.EnvironmentAllow)
        $allowed -ccontains 'INPUT' | Should -Be $IsWindows
    }
}
