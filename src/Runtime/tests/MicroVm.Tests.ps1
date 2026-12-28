# A microVM takes no standard input, so it holds no contained PowerShell session (docs/design.md D59). Each way of
# asking for one is refused before anything is started, on every operating system.
BeforeAll {
    Import-Module $env:MXC_TEST_MODULE
    $work = (New-Item -ItemType Directory (Join-Path $TestDrive work)).FullName
    $policy = New-MxcPolicy -Containment MicroVm | Add-MxcFileRule -ReadWrite $work
}

Describe 'A session in a microVM' {
    It 'is refused by <Name>' -ForEach @(
        @{ Name = 'New-MxcSession'; Call = { New-MxcSession -MxcPolicy $policy } }
        @{ Name = 'Set-MxcWarmPool'; Call = { Set-MxcWarmPool -MxcPolicy $policy 1 } }
    ) { $Call | Should -Throw -ErrorId 'MxcSessionNotSupported,*' }
}
