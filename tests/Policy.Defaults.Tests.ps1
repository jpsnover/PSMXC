# A policy nobody widened must grant nothing, in the object and in the document MXC gets.
BeforeAll {
    Import-Module $env:MXC_TEST_MODULE
    $script:file = Join-Path $TestDrive 'empty.mxc.json'
}

Describe 'Defaults' {
    It 'has the parameters the spec names' {
        (Get-Command New-MxcPolicy).Parameters.Keys | Should -Contain 'Containment'
        foreach ($p in 'Name', 'ForPowerShell', 'ForModule') { (Get-Command New-MxcPolicy).Parameters.Keys | Should -Contain $p }
    }
    It 'grants nothing in a new policy' {
        $p = New-MxcPolicy
        foreach ($list in 'ReadOnlyPaths', 'ReadWritePaths', 'EgressAllow', 'Capabilities') { $p.$list.Count | Should -Be 0 -Because $list }
        foreach ($flag in 'EgressDefaultAllow', 'IngressDefaultAllow', 'HostLoopbackAllow', 'UiInjection') { $p.$flag | Should -BeFalse -Because $flag }
        $p.UiDisable | Should -BeTrue
        $p.Clipboard | Should -Be None
        $p | Export-MxcPolicy $file
        $j = Get-Content $file -Raw | ConvertFrom-Json -AsHashtable
        $j.network.egress.default | Should -Be deny
        $j.network.ingress.default | Should -Be deny
        $j.network.ingress.hostLoopback | Should -Be deny
        $j.ui.disable | Should -BeTrue
        $j.ui.clipboard | Should -Be none
        $j.ui.injection | Should -BeFalse
    }
    It 'keeps loopback and the clipboard closed when -ForPowerShell opens what pwsh needs' {
        $p = New-MxcPolicy -ForPowerShell
        $p.HostLoopbackAllow | Should -BeFalse
        $p.Clipboard | Should -Be None
        $p.UiInjection | Should -BeFalse
        $p.EgressAllow.Count | Should -Be 0
        $p.ReadWritePaths.Count | Should -Be 0
    }
}
