BeforeAll {
    . "$PSScriptRoot/Helpers.ps1"
    # A shell whose commands come from stdin, as when a user types them. exit in the entered session must come back here.
    # The line after exit is a throwaway: the shell drops a line it read while the session was still closing.
    # On Windows the engine's Exit-PSSession, which the console runs for exit too, reads a registry key that a container may
    # not read. Enter-MxcSession defines another one (docs/design.md D31), and so does this file, which tests what is below it.
    function Invoke-Shell([string] $Commands, [int] $Seconds = 60) {
        $setup = @"
. '$PSScriptRoot/Helpers.ps1'; `$TestDrive = '$TestDrive'
`$work = New-Work; `$policy = New-TestPolicy `$work 'Entered'
`$started = [Action[Microsoft.PowerShell.Mxc.IMxcProcess]] { param(`$p) `$global:process = `$p }
`$r = `$remoting.OpenRunspace((New-ServerRequest `$policy `$work), `$Host, `$started)
`$r.GetType().GetProperty('ShouldCloseOnPop', [Reflection.BindingFlags]'Instance,Public,NonPublic').SetValue(`$r, `$true)
if (`$IsWindows) { `$ps = [powershell]::Create(); `$ps.Runspace = `$r; `$null = `$ps.AddScript('function global:Exit-PSSession { `$Host.PopRunspace() }').Invoke(); `$ps.Dispose() }
"@
        $file = Join-Path $TestDrive "$([guid]::NewGuid().ToString('n')).ps1"; Set-Content $file $setup
        $start = [Diagnostics.ProcessStartInfo]::new($pwsh); foreach ($a in '-NoProfile', '-NoLogo', '-Command', '-') { $start.ArgumentList.Add($a) }
        $start.RedirectStandardInput = $start.RedirectStandardOutput = $start.RedirectStandardError = $true
        $shell = [Diagnostics.Process]::Start($start); $out = $shell.StandardOutput.ReadToEndAsync(); $err = $shell.StandardError.ReadToEndAsync()
        $shell.StandardInput.Write(". '$file'`n$Commands`nexit`n"); $shell.StandardInput.Close()
        # A shell that cannot leave the session waits for ever once its input ends.
        $ended = $shell.WaitForExit($Seconds * 1000)
        if (-not $ended) { $shell.Kill($true); $shell.WaitForExit() }
        $text = $out.Result + $err.Result
        if (-not $ended) { throw "The shell did not end within $Seconds s. It printed:`n$text" }
        $text
    }
}

Describe 'A session entered through the host' {
    It 'comes back on <_>, and the container is gone' -ForEach 'exit', 'Exit-PSSession' {
        $out = Invoke-Shell @"
`$here = `$PID; `$Host.PushRunspace(`$r)
"inside=`$(`$ExecutionContext.Host.Name)"
$_
Start-Sleep 1
"back=`$(`$here -eq `$PID) pushed=`$(`$Host.IsRunspacePushed)"
for (`$i = 0; `$i -lt 200 -and -not `$process.HasExited; `$i++) { Start-Sleep -Milliseconds 50 }; "gone=`$(`$process.HasExited)"
"@
        $out | Should -Match 'inside=ServerRemoteHost'
        $out | Should -Match 'back=True pushed=False'
        $out | Should -Match 'gone=True'
    }
    It 'cannot be used by contained code to leave a session the user entered elsewhere' {
        # The labelled host of a session that is not the pushed one is asked to pop.
        $type = $remoting.GetType().Assembly.GetType('Microsoft.PowerShell.Mxc.Runtime.LabelledHost')
        $out = Invoke-Shell @"
`$other = `$remoting.OpenRunspace((New-ServerRequest `$policy `$work), `$Host)
`$flags = [Reflection.BindingFlags]'Instance,Public,NonPublic'
`$type = `$remoting.GetType().Assembly.GetType('$type')
`$mine = `$type.GetConstructors(`$flags)[0].Invoke(@(`$Host, 'MXC', `$false)); `$type.GetProperty('Contained', `$flags).SetValue(`$mine, `$r)
`$Host.PushRunspace(`$other); `$mine.PopRunspace(); "still=`$(`$Host.IsRunspacePushed)"; `$Host.PopRunspace(); `$r.Dispose(); `$other.Dispose()
"@
        $out | Should -Match 'still=True'
    }
    It 'refuses to push' {
        $flags = [Reflection.BindingFlags]'Instance,Public,NonPublic'
        $type = $remoting.GetType().Assembly.GetType('Microsoft.PowerShell.Mxc.Runtime.LabelledHost')
        $labelled = $type.GetConstructors($flags)[0].Invoke(@($Host, 'MXC', $false))
        { $labelled.PushRunspace($null) } | Should -Throw '*cannot enter another session*'
    }
}
