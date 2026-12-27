# The generated pipelines of Equivalence.Tests.ps1, which checks that enough of them fuse, in a real container.
BeforeAll {
    . $PSScriptRoot/Common.ps1
    $s = New-RealSession
    $null = Import-TestProxy $s
    . $PSScriptRoot/Generated.ps1
}
AfterAll { Remove-Module Widgets -Force -ErrorAction Ignore; $s.Dispose() }

Describe 'Fused and unfused output is the same in a real container' {
    It 'for 60 generated pipelines from seed <_>' -ForEach 1, 2, 3 { $null = Compare-Generated $_; $s.State | Should -Be Open }
}
