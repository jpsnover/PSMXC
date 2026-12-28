# What Launch refuses for the MicroVM backend (docs/design.md D59), before anything is started. The policy service is
# the real one and the launcher is a double, so a launch that was not refused would show as one the double received.
BeforeDiscovery {
    $x64 = $IsWindows -and [Runtime.InteropServices.RuntimeInformation]::OSArchitecture -eq 'X64'
}

BeforeAll {
    Import-Module $env:MXC_TEST_MODULE
    $real = [Microsoft.PowerShell.Mxc.MxcServices]::Get[Microsoft.PowerShell.Mxc.IMxcPolicyService]()
    . "$PSScriptRoot/TestSetup.ps1"
    [Microsoft.PowerShell.Mxc.MxcServices]::Register[Microsoft.PowerShell.Mxc.IMxcPolicyService]($real)
    $PSNativeCommandMxcPolicy = $null
    $work = (New-Item -ItemType Directory (Join-Path $TestDrive work)).FullName
    Set-Content (Join-Path $work in.txt) 'x'
}

Describe 'A microVM takes no input (Windows x64)' -Skip:(-not $x64) {
    BeforeAll {
        $policy = New-MxcPolicy -Containment MicroVm | Add-MxcFileRule -ReadWrite $work
        Push-Location $work
    }
    AfterAll { Pop-Location }

    It 'refuses <Name>' -ForEach @(
        @{ Name = 'pipeline input'; Id = 'MxcInputNotSupported'; Call = { 'x' | Invoke-MxcNative -MxcPolicy $policy cat } }
        @{ Name = '-InputObject'; Id = 'MxcInputNotSupported'; Call = { Invoke-MxcNative -MxcPolicy $policy -InputObject x cat } }
        @{ Name = 'a file as standard input'; Id = 'MxcInputNotSupported'; Call = { Start-MxcProcess cat -MxcPolicy $policy -RedirectStandardInput in.txt } }
        @{ Name = 'a program of this computer'; Id = 'MxcCommandNotInContainer'; Call = { Invoke-MxcNative -MxcPolicy $policy C:\Windows\System32\whoami.exe } }
    ) { $Call | Should -Throw -ErrorId "$Id,*" }
}
