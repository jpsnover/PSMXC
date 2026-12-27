BeforeAll {
    . "$PSScriptRoot/TestSetup.ps1"
    $type = (Get-Command Start-MxcProcess).ImplementingType.Assembly.GetType('Microsoft.PowerShell.Mxc.ContainedCommandLine')
    # The batch form is only chosen on Windows; calling it directly covers its text on every OS.
    function Get-BatchLine([string[]] $Argument) {
        $type.GetMethod('Batch', [Reflection.BindingFlags]'Static, NonPublic, Public').Invoke($null,
            @('C:\Windows\System32\cmd.exe', 'C:\tools\x.cmd', $Argument))
    }
    function Get-Line($Containment, $Program, [string[]] $Argument) {
        $policy = [Microsoft.PowerShell.Mxc.MxcPolicy]::new()
        $policy.Containment = $Containment
        $type.GetMethod('Build').Invoke($null, @($policy, $Program, $Argument))
    }
}

Describe 'Batch file command lines' {
    It 'wraps the whole line for cmd /s and quotes all but plain words' {
        Get-BatchLine 'run', 'a b', 'x&y', 'a=b', '', 'trail\' |
            Should -BeExactly '"C:\Windows\System32\cmd.exe" /d /e:ON /v:OFF /s /c ""C:\tools\x.cmd" run "a b" "x&y" "a=b" "" trail\"'
        Get-BatchLine 'a dir\' | Should -BeExactly '"C:\Windows\System32\cmd.exe" /d /e:ON /v:OFF /s /c ""C:\tools\x.cmd" "a dir\\""'
    }

    It 'refuses <Name>, which cmd.exe would interpret' -ForEach @(
        @{ Name = 'a quote'; Value = 'a"&whoami&"' }
        @{ Name = 'a percent sign'; Value = '%PATH%' }
        @{ Name = 'a line feed'; Value = "a`nwhoami" }
        @{ Name = 'a carriage return'; Value = "a`rwhoami" }
        @{ Name = 'NUL'; Value = "a`0b" }
    ) {
        $failure = $null
        try { $null = Get-BatchLine $Value } catch { $failure = $_.Exception.InnerException }
        $failure.ErrorId | Should -Be 'MxcUnsafeBatchArgument'
        $failure.Field | Should -Be 'process.commandLine'
    }
}

Describe 'Command lines by backend' {
    It 'quotes for a shell where the backend is a shell (every backend on Linux and macOS)' -Skip:$IsWindows {
        Get-Line 'process' '/bin/tool.cmd' 'a b' | Should -BeExactly "'/bin/tool.cmd' 'a b'"
    }

    It 'quotes for a shell for a Linux container on Windows (wslc exists only on Windows)' -Skip:(-not $IsWindows) {
        Get-Line 'wslc' 'tool' "a'b" | Should -BeExactly "'tool' 'a'\''b'"
        Get-Line 'process' 'C:\t.exe' 'a b' | Should -BeExactly '"C:\t.exe" "a b"'
    }
}
