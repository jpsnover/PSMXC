# An interactive pwsh -MxcPolicy (LCH-19, design D51) on a real terminal: a pseudo console on Windows, a pty elsewhere.
BeforeAll {
    . "$PSScriptRoot/RealSetup.ps1"
    . "$PSScriptRoot/Terminal.ps1"
    $box = New-Sandbox $TestDrive
    $work = $box.Work
    $secret = $box.Secret
    $collect = Join-Path $PSScriptRoot '../../Runtime/tests/CollectAudit.ps1'

    # Starts a pwsh on a terminal of its own, and in it the contained shell; waits for that shell's prompt.
    function Start-ContainedShell([string] $Arguments = '-NoProfile -NoLogo') {
        $script = Join-Path $work "outer-$([guid]::NewGuid().ToString('n').Substring(0, 6)).ps1"
        Set-Content $script @"
. '$collect'
Set-Location '$work'
`$policy = New-MxcPolicy -Name Terminal -ForPowerShell | Add-MxcFileRule -ReadWrite '$work'
pwsh -MxcPolicy `$policy $Arguments
"after=`$LASTEXITCODE,`$? containers=`$(@(Get-MxcContainer).Count)"
"@
        $terminal = Start-TestTerminal $script
        if (-not $terminal.Wait('PS [^\r\n]*>', 0, 90000)) {
            $text = $terminal.Text
            $terminal.Dispose()
            throw "No prompt. The terminal shows:`n$text"
        }
        $terminal
    }

    # Types a line and waits for what it prints, which the line itself must not contain.
    function Send-Line($Terminal, [string] $Line, [string] $Expect, [int] $Seconds = 30) {
        $from = $Terminal.Text.Length
        $Terminal.Send("$Line`r")
        if (-not $Terminal.Wait($Expect, $from, $Seconds * 1000)) { throw "'$Expect' did not appear. The terminal shows:`n$($Terminal.Text)" }
    }

    function Get-Left([int[]] $Id) {
        $deadline = [DateTime]::UtcNow.AddSeconds(15)
        do {
            $left = @($Id | Where-Object { Get-Process -Id $_ -ErrorAction Ignore })
            if (-not $left) { return }
            Start-Sleep -Milliseconds 200
        } while ([DateTime]::UtcNow -lt $deadline)
        $left
    }
}

Describe 'An interactive pwsh -MxcPolicy' {
    It 'runs what is typed contained, ends with the exit code typed, and leaves no process behind' {
        $terminal = Start-ContainedShell
        try {
            Send-Line $terminal '"sum=$(40+2)"' 'sum=42'
            Send-Line $terminal "try { Get-Content '$secret' -ErrorAction Stop } catch { 'DEN' + 'IED' }" 'DENIED'
            $started = @(Get-Descendant $terminal.Id)
            # On Windows the contained shell's id is this computer's own, and it need not be a child of the host.
            if ($IsWindows) {
                Send-Line $terminal '"id=$PID."' 'id=\d+\.'
                $started += [int][regex]::Match($terminal.Text, 'id=(\d+)\.').Groups[1].Value
            }
            $started | Should -Not -BeNullOrEmpty
            Send-Line $terminal 'exit 5' 'after=5,False containers=0'
            $terminal.WaitForExit(30000) | Should -BeTrue
            Get-Left $started | Should -BeNullOrEmpty
            # Nothing the shell or PSReadLine failed at may be printed over what is typed.
            $terminal.Text | Should -Not -Match 'Oops, something went wrong|history file|Exception'
            $terminal.Text | Should -Not -Match 'TOPSECRET'
        } finally { $terminal.Dispose() }
    }

    It 'gets Ctrl+C itself: the command stops and the shell carries on' {
        $terminal = Start-ContainedShell
        try {
            Send-Line $terminal "'slee' + 'ping'; Start-Sleep 60; 'wo' + 'ke'" 'sleeping'
            Start-Sleep 1
            $from = $terminal.Text.Length
            $terminal.Send([string][char]3)
            $terminal.Wait('PS [^\r\n]*>', $from, 30000) | Should -BeTrue -Because $terminal.Text
            Send-Line $terminal '"still=$(1+1)"' 'still=2'
            $terminal.Text | Should -Not -Match 'woke'
            $started = @(Get-Descendant $terminal.Id)
            $terminal.Send("exit`r")
            # As after a program of PowerShell's own, the script that started the shell stops.
            $terminal.WaitForExit(30000) | Should -BeTrue -Because $terminal.Text
            Get-Left $started | Should -BeNullOrEmpty
        } finally { $terminal.Dispose() }
    }

    It 'typed at a host prompt: Ctrl+C is for the contained shell while it runs, and for the host again afterwards' {
        function Send-Break($Terminal) {
            Start-Sleep -Milliseconds 700
            $from = $Terminal.Text.Length
            $Terminal.Send([string][char]3)
            if (-not $Terminal.Wait('PS [^\r\n]*>', $from, 30000)) { throw "No prompt after Ctrl+C. The terminal shows:`n$($Terminal.Text)" }
        }
        $setup = Join-Path $work "host-$([guid]::NewGuid().ToString('n').Substring(0, 6)).ps1"
        # The host shell here is a person's, so it must not write to that person's history.
        Set-Content $setup @"
Set-PSReadLineOption -HistorySaveStyle SaveNothing
. '$collect'
Set-Location '$work'
`$policy = New-MxcPolicy -Name Typed -ForPowerShell | Add-MxcFileRule -ReadWrite '$work'
"@
        $terminal = Start-TestTerminal $setup -NoExit
        try {
            $terminal.Wait('PS [^\r\n]*>', 0, 90000) | Should -BeTrue -Because $terminal.Text
            Send-Line $terminal 'pwsh -MxcPolicy $policy -NoProfile -NoLogo -NoExit -Command "''rea'' + ''dy''"' 'ready' 90
            foreach ($i in 1, 2) {
                Send-Line $terminal "'slee' + 'ping$i'; Start-Sleep 60; 'wo' + 'ke'" "sleeping$i"
                Send-Break $terminal
                # `$policy is the host's, so only the host knows it.
                Send-Line $terminal "`"inside$i=`$(`$null -eq `$policy)`"" "inside$i=True"
            }
            Send-Break $terminal # At the contained prompt.
            Send-Line $terminal '"again=$($null -eq $policy)"' 'again=True'
            Send-Line $terminal 'exit 3' 'PS [^\r\n]*>'
            Send-Line $terminal '"outer=$($null -ne $policy) code=$LASTEXITCODE left=$(@(Get-MxcContainer).Count)"' 'outer=True code=3 left=0'
            Send-Break $terminal
            Send-Line $terminal "'host' + 'sleep'; Start-Sleep 60; 'wo' + 'ke'" 'hostsleep'
            Send-Break $terminal
            Send-Line $terminal '"still=$(1+1)"' 'still=2'
            $terminal.Text | Should -Not -Match 'woke'
        } finally { $terminal.Dispose() }
    }

    It 'takes the other arguments of an interactive pwsh: -NoExit with a command' {
        $terminal = Start-ContainedShell '-NoProfile -NoLogo -NoExit -Command "''rea'' + ''dy''"'
        try {
            $terminal.Text | Should -Match 'ready'
            Send-Line $terminal '"sum=$(40+2)"' 'sum=42'
            Send-Line $terminal 'exit 0' 'after=0,True containers=0'
        } finally { $terminal.Dispose() }
    }
}
