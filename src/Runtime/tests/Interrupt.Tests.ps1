# Ctrl+C on a real terminal, a pty made by script(1). Bubblewrap takes the terminal from the container, so only there does
# the launcher pass the signal on; on Windows the console does it, and MXC has no bubblewrap on macOS.
BeforeAll {
    . "$PSScriptRoot/Helpers.ps1"
    $work = New-Work

    # Runs $Body in a pwsh of its own on a terminal. $c starts a contained command line there and waits for it.
    function Start-Terminal([string] $Body) {
        $file = Join-Path $work "$([guid]::NewGuid().ToString('n')).ps1"
        Set-Content $file @"
. '$PSScriptRoot/Helpers.ps1'
`$work = '$work'; `$policy = New-TestPolicy `$work
function Start-Contained([string] `$CommandLine, [bool] `$Console = `$true) { `$launcher.Start((New-Request `$policy `$CommandLine `$work 0 @{ InheritConsole = `$Console })) }
$Body
"@
        $start = [Diagnostics.ProcessStartInfo]@{ FileName = 'script'; RedirectStandardInput = $true; RedirectStandardOutput = $true }
        foreach ($a in '-qfec', "'$pwsh' -NoProfile -NoLogo -File '$file'", '/dev/null') { $start.ArgumentList.Add($a) }
        $process = [Diagnostics.Process]::Start($start)
        [pscustomobject]@{ Process = $process; Text = ''; Asked = 0; Buffer = [byte[]]::new(4096); Read = $null }
    }
    function Send-Text($Terminal, [string] $Text) {
        $bytes = [Text.Encoding]::UTF8.GetBytes($Text)
        $Terminal.Process.StandardInput.BaseStream.Write($bytes); $Terminal.Process.StandardInput.BaseStream.Flush()
    }
    # Waits until the pattern was printed after what an earlier wait has found, or fails with all that was printed.
    function Wait-Text($Terminal, [string] $Pattern, [int] $Seconds = 30) {
        $end = [DateTime]::Now.AddSeconds($Seconds)
        while ($true) {
            $plain = $Terminal.Text -replace '\x1b(\[[0-9;?]*[ -/]*[@-~]|[=>78])'
            if ($plain -match $Pattern) { $Terminal.Text = $plain.Substring($plain.IndexOf($Matches[0]) + $Matches[0].Length); return }
            $Terminal.Read ??= $Terminal.Process.StandardOutput.BaseStream.ReadAsync($Terminal.Buffer, 0, 4096)
            $left = [int]($end - [DateTime]::Now).TotalMilliseconds
            if ($left -le 0 -or -not $Terminal.Read.Wait($left) -or $Terminal.Read.Result -eq 0) { throw "'$Pattern' was not printed. Printed since the last match: $plain" }
            $new = [Text.Encoding]::UTF8.GetString($Terminal.Buffer, 0, $Terminal.Read.Result); $Terminal.Read = $null
            $Terminal.Text += $new
            # A terminal says where its cursor is when it is asked.
            foreach ($m in [regex]::Matches($new, '\x1b\[6n')) { Send-Text $Terminal "`e[1;1R" }
        }
    }
    function Stop-Terminal($Terminal) { if (-not $Terminal.Process.HasExited) { $Terminal.Process.Kill($true) }; $Terminal.Process.Dispose() }
    $interrupt = [string][char]3
}

Describe 'Ctrl+C at a contained program that has the console (Linux: bubblewrap takes the terminal from the container)' -Skip:(-not $IsLinux) {
    It 'interrupts the program and its children each time, and ends neither the container nor the host' {
        Set-Content "$work/program.sh" @'
trap 'echo "program interrupted"' INT
for i in 1 2; do echo "ready $i"; sleep 30; echo "sleep $i ended with $?"; done
exit 5
'@
        $t = Start-Terminal @'
$p = Start-Contained 'bash program.sh'
try { $code = $p.WaitForExitAsync().GetAwaiter().GetResult() } finally { [Console]::WriteLine("container ended with $code"); $p.Dispose() }
'@
        try {
            foreach ($i in 1, 2) {
                Wait-Text $t "ready $i"
                Start-Sleep -Milliseconds 300
                Send-Text $t $interrupt
                Wait-Text $t 'program interrupted' 10
                Wait-Text $t "sleep $i ended with 130" 10
            }
            Wait-Text $t 'container ended with 5' 10
            $t.Process.WaitForExit(20000) | Should -BeTrue
        } finally { Stop-Terminal $t }
    }

    It 'interrupts what a contained shell runs, and both shells carry on' {
        $marker = "mxc-$([guid]::NewGuid().ToString('n'))"
        # As pwsh -MxcPolicy does it: the host waits in one call that Ctrl+C doesn't end, and has a prompt of its own after it.
        $t = Start-Terminal @"
`$global:done = `$false
`$p = Start-Contained '"$pwsh" -NoProfile -NoLogo -NoExit -Command "Remove-Module PSReadLine -ErrorAction Ignore # $marker"'
try { `$code = `$p.WaitForExitAsync().GetAwaiter().GetResult() } finally {
    [Console]::WriteLine("shell ended with `$code"); `$p.Dispose()
    [Threading.Thread]::Sleep(3000)
    [Console]::WriteLine('host is ' + 'still here')
}
"@
        try {
            Wait-Text $t 'PS [^\r\n]*> '
            foreach ($i in 1, 2) {
                Send-Text $t "'started ' + $i; Start-Sleep 30; 'not ' + 'interrupted'`r"
                Wait-Text $t "started $i\s"
                Start-Sleep -Milliseconds 300
                Send-Text $t $interrupt
                Wait-Text $t 'PS [^\r\n]*> ' 10
                Send-Text $t "'alive ' + $i`r"
                Wait-Text $t "alive $i\s" 10
            }
            Send-Text $t "exit 7`r"
            Wait-Text $t 'shell ended with 7' 10
            # The inner command has returned: Ctrl+C is the host's own again and doesn't end it.
            Send-Text $t $interrupt
            Wait-Text $t 'host is still here' 10
            $t.Process.WaitForExit(20000) | Should -BeTrue
            @(Get-Process | Where-Object { $_.CommandLine -match $marker }).Count | Should -Be 0
        } finally { Stop-Terminal $t }
    }

    It 'leaves alone a process that has its own session, and a container without the console' {
        Set-Content "$work/own.sh" "trap 'echo own session interrupted' INT; echo own session ready; for i in 1 2 3 4 5 6 7 8 9 10; do sleep .3; done; echo own session kept"
        Set-Content "$work/pipes.sh" "trap 'echo pipes interrupted >> $work/pipes.log' INT; echo ready; sleep 30"
        $t = Start-Terminal @'
$pipes = Start-Contained 'bash pipes.sh' $false
$null = [IO.StreamReader]::new($pipes.StandardOutput).ReadLine()
$p = Start-Contained 'bash -c "trap \"echo program interrupted\" INT; setsid bash own.sh & sleep 30; wait"'
try { $code = $p.WaitForExitAsync().GetAwaiter().GetResult() } finally {
    [Console]::WriteLine("container ended with $code; pipes ended: $($pipes.HasExited)"); $p.Dispose(); $pipes.Dispose()
}
'@
        try {
            Wait-Text $t 'own session ready'
            Start-Sleep -Milliseconds 300
            Send-Text $t $interrupt
            Wait-Text $t 'program interrupted' 10
            Wait-Text $t 'own session kept' 10
            Wait-Text $t 'container ended with 0; pipes ended: False' 10
            "$work/pipes.log" | Should -Not -Exist
        } finally { Stop-Terminal $t }
    }
}

Describe 'Which processes Ctrl+C is passed on to' {
    BeforeAll {
        $targets = [Microsoft.PowerShell.Mxc.MxcServices]::Get[Microsoft.PowerShell.Mxc.IMxcLauncher]().GetType().Assembly.GetType('Microsoft.PowerShell.Mxc.Runtime.InterruptForwarder').GetMethod('Targets', [Reflection.BindingFlags]'Static, NonPublic')
        # A /proc of our own: id, parent, group, numbers in the namespaces, command line, name.
        function Get-Target([object[][]] $Process) {
            $proc = New-Work proc
            foreach ($p in $Process) {
                $folder = (New-Item -ItemType Directory (Join-Path $proc $p[0])).FullName
                Set-Content (Join-Path $folder stat) "$($p[0]) ($($p[5] ?? 'x')) S $($p[1]) $($p[2]) $($p[2]) 0 -1"
                Set-Content (Join-Path $folder status) "Name:`tx`nNSpid:`t$($p[3] -replace ' ', "`t")`nVmPeak: 1"
                Set-Content (Join-Path $folder cmdline) ($p[4] -replace ' ', "`0") -NoNewline
            }
            @($targets.Invoke($null, @(10, $proc)) | Sort-Object) -join ','
        }
        $outer = @(10, 1, 10, '10', 'bwrap'); $first = @(11, 10, 11, '11 1', 'bwrap'); $sh = @(12, 11, 11, '12 2', 'sh -c x')
    }
    It 'takes the program and its children, not bubblewrap or the wrapper' {
        Get-Target $outer, $first, $sh, @(13, 12, 11, '13 3', 'pwsh'), @(14, 13, 11, '14 4', 'sleep 5') | Should -Be '13,14'
    }
    It 'takes the program that the wrapper has become' {
        Get-Target $outer, $first, @(12, 11, 11, '12 2', 'pwsh -c x'), @(13, 12, 11, '13 3', 'sleep 5') | Should -Be '12,13'
    }
    It 'takes a program that is itself "sh -c", and an orphan that bubblewrap has inherited' {
        Get-Target $outer, $first, $sh, @(13, 12, 11, '13 3', 'sh -c y'), @(14, 11, 11, '14 4', 'sh -c z') | Should -Be '13,14'
    }
    It 'leaves out another group, another container and the host' {
        Get-Target $outer, $first, $sh, @(13, 12, 13, '13 3', 'own'), @(1, 0, 1, '1', 'init'), @(20, 1, 20, '20', 'bwrap'), @(21, 20, 21, '21 1', 'bwrap'), @(22, 21, 21, '22 2', 'pwsh') | Should -Be ''
    }
    It 'takes nothing when the container shares a group with processes outside it' {
        Get-Target $outer, @(11, 10, 10, '11 1', 'bwrap'), @(12, 11, 10, '12 2', 'sh -c x'), @(13, 12, 10, '13 3', 'pwsh') | Should -Be ''
    }
    It 'is not misled by a process name that looks like the rest of the line' {
        Get-Target $outer, $first, $sh, @(13, 12, 13, '13 3', 'own', 'x) S 12 11 11 0'), @(14, 12, 11, '14 4', 'pwsh', 'a b)') | Should -Be '14'
    }
    It 'takes nothing when the container has gone' { Get-Target @(, @(1, 0, 1, '1', 'init')) | Should -Be '' }
}
