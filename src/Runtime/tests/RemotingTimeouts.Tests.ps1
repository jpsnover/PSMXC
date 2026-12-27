BeforeAll {
    . "$PSScriptRoot/Helpers.ps1"
    $service = $remoting.GetType()
    function Set-OpenTimeout([int] $Seconds) { $service.GetProperty('OpenTimeout', [Reflection.BindingFlags]'Static,NonPublic').SetValue($null, [timespan]::FromSeconds($Seconds)) }
    $started = [Action[Microsoft.PowerShell.Mxc.IMxcProcess]] { param($p) $script:process = $p }
}

Describe 'A server that never becomes ready leaves nothing behind' {
    BeforeAll { $work = New-Work; $policy = New-TestPolicy $work }
    BeforeEach { $script:process = $null }
    AfterEach { Set-OpenTimeout 60 }

    It 'times out when the server <Name>' -ForEach @(
        @{ Name = 'never answers'; Script = 'Start-Sleep 300' }
        @{ Name = 'sends only noise'; Script = 'while ($true) { [Console]::Out.WriteLine("noise " * 100) }' }
        @{ Name = 'sends a line that never ends'; Script = '$s = "x" * 65536; while ($true) { [Console]::Out.Write($s) }' }
    ) {
        Set-OpenTimeout 4
        $before = [GC]::GetTotalMemory($true)
        (Get-MxcError { $remoting.OpenRunspace((New-ScriptRequest $policy $work $Script 0), $null, $started) }).ErrorId | Should -Be 'MxcServerNotResponding'
        $process.HasExited | Should -BeTrue
        Test-Process $process.Id | Should -BeFalse
        [GC]::GetTotalMemory($true) - $before | Should -BeLessThan 50MB
    }
}
