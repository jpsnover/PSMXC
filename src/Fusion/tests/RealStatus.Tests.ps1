# $? as a real container reports it, with the real module in process as the reference.
BeforeAll {
    . $PSScriptRoot/Common.ps1
    $s = New-RealSession
    $null = Import-TestProxy $s
    . $PSScriptRoot/Status.ps1
    Push-Location $Work    # a folder the policy grants, so that no call warns about it
}
AfterAll { Pop-Location; Remove-Module Widgets -Force -ErrorAction Ignore; $s.Dispose() }

Describe 'Status reported by a real container' {
    It 'matches the module in process, unfused and fused, for <_>' -ForEach (& $PSScriptRoot/StatusCases.ps1) {
        $expected = Get-Reference $_
        Get-Status $_ | Should -Be $expected
        Get-Status $_ Proxies | Should -Be $expected
    }
    It 'is false after an early stop with a silent error, which is recorded' {
        foreach ($p in 'None', 'Proxies') {
            Get-Status '$null = Get-Widget -Endless | Update-Widget -FailSize 1 -ErrorAction SilentlyContinue | Select-Object -First 1; $?' $p | Should -Be 'False / cannot update w1'
        }
    }
    It 'works inside a function that has its own $name and $ErrorActionPreference' {
        function Use-Own($name, [string] $PSMxcFusionPreference) {
            $ErrorActionPreference = 'SilentlyContinue'
            $null = Get-Widget | Update-Widget -HardFailSize 1; $?
            $null = Invoke-MxcPipeline -Module Widgets { Get-Widget | Update-Widget -HardFailSize 1 }; $?
            $null = Get-Widget -FailAt 1 | Set-Widget; $?
            "$name $ErrorActionPreference"
        }
        foreach ($p in 'None', 'Proxies') { Use-Own mine $p | Should -Be $false, $false, $true, 'mine SilentlyContinue' }
    }
    It 'is right for Invoke-MxcPipeline' {
        Get-Status '$null = Invoke-MxcPipeline { Get-Widget -FailAt 1 | Set-Widget }; $?' | Should -Be 'widget 1 is broken True / widget 1 is broken'
        Get-Status '$null = Invoke-MxcPipeline { Get-Widget | Update-Widget -HardFailSize 2 | Set-Widget }; $?' | Should -Be 'hard w2 False / hard w2'
        Get-Status '$null = Invoke-MxcPipeline { Get-Widget -FailAt 1, 2 } -ErrorAction SilentlyContinue -ErrorVariable own; $?; "own=$own"' |
            Should -Be 'True own=widget 1 is broken widget 2 is broken / widget 2 is broken,widget 1 is broken'
        Get-Status '$null = Invoke-MxcPipeline { Get-Widget | Update-Widget -HardFailSize 2 } -ErrorAction SilentlyContinue; $?' | Should -Be 'False / hard w2'
    }
}
