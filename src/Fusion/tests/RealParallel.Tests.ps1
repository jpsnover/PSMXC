# Several runspaces that share one real container.
BeforeAll {
    . $PSScriptRoot/Common.ps1
    . $PSScriptRoot/Parallel.ps1
    $s = New-RealSession
    $proxy = Import-TestProxy $s
    $s.EnsureStarted()
}
AfterAll { Remove-Module Widgets -Force -ErrorAction Ignore; $s.Dispose() }

Describe 'Calls from 8 runspaces at once in one real container' {
    It 'write every error and warning, in order, in the runspace it belongs to' {
        Assert-Parallel (Invoke-Parallel (@($s) * 8) $proxy.Path) 8
        $s.State | Should -Be Open
    }
}
