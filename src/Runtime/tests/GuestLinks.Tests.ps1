# Which link targets cannot lead out of the writable grant the link is in (docs/design.md D61). Removing the links is
# tried with real guests in tests/MicroVm.Confinement.Tests.ps1.
BeforeAll {
    . "$PSScriptRoot/Helpers.ps1"
    $type = $sessions.GetType().Assembly.GetType('Microsoft.PowerShell.Mxc.Runtime.GuestLinks')
    $stays = $type.GetMethod('Stays', [Reflection.BindingFlags]'Static,NonPublic')
}

Describe 'A link a Linux guest left (Windows paths are split the same on every OS)' {
    It 'keeps <Target> in <Folder>' -ForEach @(
        @{ Folder = '.'; Target = 'a' }
        @{ Folder = '.'; Target = './a/b' }
        @{ Folder = 'node_modules\.bin'; Target = '../pkg/bin/run.js' }
        @{ Folder = 'a\b'; Target = '../../c' }
    ) { $stays.Invoke($null, @($Folder, $Target)) | Should -BeTrue }

    It 'does not keep <Target> in <Folder>' -ForEach @(
        @{ Folder = '.'; Target = '..' }
        @{ Folder = '.'; Target = '../secret' }
        @{ Folder = 'a'; Target = '../../secret' }
        @{ Folder = '.'; Target = '/mnt/c/Users' }
        @{ Folder = '.'; Target = '\Windows' }
        @{ Folder = '.'; Target = 'C:/Windows' }
        @{ Folder = 'a\b'; Target = 'x/../../..' }
        @{ Folder = 'a'; Target = 'x/..' }
        @{ Folder = '.'; Target = '..\secret' }
        @{ Folder = '.'; Target = '' }
    ) { $stays.Invoke($null, @($Folder, $Target)) | Should -BeFalse }
}
