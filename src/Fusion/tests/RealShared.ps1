# One half of the cases in SharedVariableCases.ps1 in a real container. Two test files run them side by side.
param([int] $Half)
BeforeAll {
    . $PSScriptRoot/Common.ps1
    $s = New-RealSession
    $null = Import-TestProxy $s
    . $PSScriptRoot/Status.ps1
    Push-Location $Work    # a folder the policy grants, so that no call warns about it
}
AfterAll { Pop-Location; Remove-Item env:MXC_TEST_SHARED -ErrorAction Ignore; Remove-Module Widgets -Force -ErrorAction Ignore; $s.Dispose() }

$i = 0
$cases = & $PSScriptRoot/SharedVariableCases.ps1 | Where-Object { $i++ % 2 -eq $Half }
Describe 'A variable shared across commands in a real container' {
    It 'matches the module in process, unfused and fused, for <_>' -ForEach $cases {
        $expected = Get-Reference $_
        $expected | Should -Match '60'    # both sides failing alike would prove nothing
        foreach ($p in 'None', 'Proxies') { Get-Status $_ $p | Should -Be $expected -Because $p }
    }
}
