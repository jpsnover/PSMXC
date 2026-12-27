# Contained text must not drive the terminal (D32).
BeforeAll {
    Import-Module $env:MXC_TEST_MODULE
    $e = [string][char]27; $bel = [string][char]7
}
Describe 'MxcTerminalText' {
    It 'Output keeps colours, line breaks and tabs' {
        $text = "$e[31mred$e[0m`tb`r`nc`nd"
        [Microsoft.PowerShell.Mxc.MxcTerminalText]::Output($text) | Should -BeExactly $text
    }
    It 'Output removes <Name>' -ForEach @(
        @{ Name = 'an erase';                      Text = 'a<E>[2Kb';                 Want = 'ab' }
        @{ Name = 'a clipboard write';             Text = 'a<E>]52;c;QUJD<B>b';       Want = 'ab' }
        @{ Name = 'one ended by a string end';     Text = 'a<E>]52;c;QUJD<E>\b';      Want = 'ab' }
        @{ Name = 'one that never ends';           Text = 'a<E>]52;c;QUJD';           Want = 'a' }
        @{ Name = 'one hidden in another';         Text = 'a<E><E>[2K[2Kb';           Want = 'a[2Kb' }
        @{ Name = 'a cut colour';                  Text = 'a<E>[31';                  Want = 'a[31' }
        @{ Name = 'an eight-bit introducer';       Text = "a$([char]0x9b)2Kb";        Want = 'a2Kb' }
        @{ Name = 'a carriage return on its own';  Text = "a`rb";                     Want = 'ab' }
    ) {
        [Microsoft.PowerShell.Mxc.MxcTerminalText]::Output($Text.Replace('<E>', $e).Replace('<B>', $bel)) | Should -BeExactly $Want
    }
    It 'Prompt gives one short line without colours or reordering characters' {
        [Microsoft.PowerShell.Mxc.MxcTerminalText]::Prompt("$e[31ma`nb$([char]0x202E)c", 100) | Should -BeExactly 'a bc'
        [Microsoft.PowerShell.Mxc.MxcTerminalText]::Prompt('x' * 50, 10) | Should -BeExactly ('x' * 10 + [char]0x2026)
    }
    It 'Data cleans text and Write-Host messages, and leaves other objects' {
        [Microsoft.PowerShell.Mxc.MxcTerminalText]::Data("a$e[2Kb") | Should -BeExactly 'ab'
        $m = [Management.Automation.HostInformationMessage]@{ Message = "a$e[2Kb"; ForegroundColor = 'Red'; NoNewLine = $true }
        $r = [Microsoft.PowerShell.Mxc.MxcTerminalText]::Data($m)
        $r.Message, $r.ForegroundColor, $r.NoNewLine | Should -Be 'ab', 'Red', $true
        [Microsoft.PowerShell.Mxc.MxcTerminalText]::Data(42) | Should -Be 42
    }
    It 'Data cleans a Write-Host message that was deserialized' {
        $m = [Management.Automation.HostInformationMessage]@{ Message = "a$e[2Kb"; ForegroundColor = 'Red'; NoNewLine = $true }
        $copy = [Management.Automation.PSSerializer]::Deserialize([Management.Automation.PSSerializer]::Serialize($m))
        $copy.PSObject.TypeNames | Should -Contain 'Deserialized.System.Management.Automation.HostInformationMessage'
        $r = [Microsoft.PowerShell.Mxc.MxcTerminalText]::Data($copy)
        $r | Should -BeOfType ([Management.Automation.HostInformationMessage])
        $r.Message, $r.ForegroundColor, $r.BackgroundColor, $r.NoNewLine | Should -Be 'ab', 'Red', $null, $true
    }
    It 'turns null into empty text' { [Microsoft.PowerShell.Mxc.MxcTerminalText]::Output($null) | Should -BeExactly '' }
}
