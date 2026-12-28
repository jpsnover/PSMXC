# What Launch does differently for the WSL container backend (docs/design.md D58). The policy service is the real one
# and only the launcher is a double, so what a launch would send is read from the request without starting anything.
# What a real container does with it is tested with real containers, not here.
BeforeAll {
    $module = Import-Module $env:MXC_TEST_MODULE -PassThru
    $real = [Microsoft.PowerShell.Mxc.MxcServices]::Get[Microsoft.PowerShell.Mxc.IMxcPolicyService]()
    . "$PSScriptRoot/TestSetup.ps1"
    [Microsoft.PowerShell.Mxc.MxcServices]::Register[Microsoft.PowerShell.Mxc.IMxcPolicyService]($real)
    $PSNativeCommandMxcPolicy = $null

    $rules = [Microsoft.PowerShell.Mxc.StartMxcProcessCommand].Assembly.GetType('Microsoft.PowerShell.Mxc.WslcLaunch', $true)
    function Test-Rule([string] $Name, [string] $Text) { $rules.GetMethod($Name).Invoke($null, @($Text)) }

    $work = (New-Item -ItemType Directory (Join-Path $TestDrive 'Wslc Work')).FullName
}

Describe 'How a WSL container''s paths are told apart, on every operating system' {
    It 'takes <Text> for a folder of the container: <Expected>' -ForEach @(
        @{ Text = '/mnt/c/work'; Expected = $true }
        @{ Text = '/tmp'; Expected = $true }
        @{ Text = '//server/share'; Expected = $false }
        @{ Text = 'C:/work'; Expected = $false }
        @{ Text = 'work/sub'; Expected = $false }
    ) { Test-Rule IsContainerPath $Text | Should -Be $Expected }

    It 'takes <Text> for a folder on a drive: <Expected>' -ForEach @(
        @{ Text = 'C:\work'; Expected = $true }
        @{ Text = 'd:/'; Expected = $true }
        @{ Text = '\\server\share'; Expected = $false }
        @{ Text = '\\?\C:\work'; Expected = $false }
        @{ Text = '/tmp'; Expected = $false }
        @{ Text = 'C:'; Expected = $false }
        @{ Text = '1:\work'; Expected = $false }
    ) { Test-Rule IsOnDrive $Text | Should -Be $Expected }

    It 'takes <Text> for a program named as this computer names files: <Expected>' -ForEach @(
        @{ Text = 'C:\Windows\System32\cmd.exe'; Expected = $true }
        @{ Text = '.\build.sh'; Expected = $true }
        @{ Text = 'C:tool'; Expected = $true }
        @{ Text = '/bin/sh'; Expected = $false }
        @{ Text = './build.sh'; Expected = $false }
        @{ Text = 'sh'; Expected = $false }
    ) { Test-Rule IsHostPath $Text | Should -Be $Expected }

    It 'writes a Linux program''s UTF-8 to a console as text' {
        $type = [Microsoft.PowerShell.Mxc.StartMxcProcessCommand]
        $drain = $type.GetMethod('DrainTextAsync', [Reflection.BindingFlags]'NonPublic,Static')
        $text = "caf$([char]0xE9) $([char]0x2713) $('x' * 10000)"
        $pipe = [IO.MemoryStream]::new([Text.Encoding]::UTF8.GetBytes($text))
        $console = [IO.StringWriter]::new()
        $drain.Invoke($null, @($pipe, $console)).GetAwaiter().GetResult()
        $console.ToString() | Should -BeExactly $text
    }
}

Describe 'Launching into a WSL container (Windows)' -Skip:(-not $IsWindows) {
    BeforeAll {
        $policy = New-MxcPolicy -Containment Wslc | Add-MxcFileRule -ReadWrite $work

        # The launch is refused once it is recorded, so nothing has to run. Returns what would be sent to MXC.
        function Get-Sent([scriptblock] $Script) {
            $mxc.Launcher.Refusal = [Microsoft.PowerShell.Mxc.MxcException]::new('MxcLaunchFailed', 'recorded', $null, $null, $null)
            $count = $mxc.Launcher.Requests.Count
            try { $null = Get-TerminatingError $Script } finally { $mxc.Launcher.Refusal = $null }
            $mxc.Launcher.Requests.Count | Should -Be ($count + 1)
            $request = $mxc.Launcher.Requests[-1]
            [pscustomobject]@{
                Request = $request
                Json    = $real.ToMxcJson($request.Policy, $request.Process) | ConvertFrom-Json -AsHashtable
            }
        }
        function Assert-RefusedBeforeLaunch([scriptblock] $Script, [string] $ErrorId, [string] $Field) {
            $count = $mxc.Launcher.Requests.Count
            $record = Get-TerminatingError $Script
            $record.FullyQualifiedErrorId | Should -BeLike "$ErrorId,*"
            if ($Field) { $record.Exception.Message | Should -Match ([regex]::Escape($Field)) }
            $record.TargetObject | Should -BeOfType ([Microsoft.PowerShell.Mxc.MxcPolicy])
            $record.TargetObject.Containment | Should -Be wslc
            $mxc.Launcher.Requests.Count | Should -Be $count
        }
    }
    BeforeEach { Set-Location $work }

    It 'sends the program as a container command line and the working directory as this computer spells it (Windows)' {
        Set-Location ($work.Substring(0, 3) + $work.Substring(3).ToUpperInvariant())
        $sent = Get-Sent { Invoke-MxcNative -MxcPolicy $policy -MxcFilePath /bin/sh -MxcArgumentList '-c', 'echo "a  b" $HOME' }
        $sent.Json.containment | Should -Be 'wslc'
        $sent.Json.process.commandLine | Should -BeExactly "'/bin/sh' '-c' 'echo `"a  b`" `$HOME'"
        $sent.Json.process.cwd | Should -BeExactly $work
        $sent.Request.InheritConsole | Should -BeFalse
    }

    It 'sends a granted -WorkingDirectory, and none of this computer''s own variables (Windows)' {
        $sub = (New-Item -ItemType Directory (Join-Path $work sub) -Force).FullName
        Set-Location $TestDrive
        $sent = Get-Sent { Invoke-MxcNative -MxcPolicy $policy -WorkingDirectory $sub -Environment @{ GREETING = 'hi' } -MxcFilePath true }
        $sent.Json.process.cwd | Should -BeExactly $sub
        $names = @($sent.Request.Process.Environment.Keys)
        $names | Should -Contain 'GREETING'
        $names | Should -Not -Contain 'PATH'
        $names | Should -Not -Contain 'SystemRoot'
    }

    It 'takes a bare pwsh for the image''s own, not this computer''s (Windows)' {
        $sent = Get-Sent { Invoke-MxcNative -MxcPolicy $policy -MxcFilePath pwsh }
        $sent.Json.process.commandLine | Should -BeExactly "'pwsh'"
    }

    It 'gives Start-MxcProcess no console, with nothing redirected (Windows)' {
        $sent = Get-Sent { Start-MxcProcess sleep 1 -MxcPolicy $policy -Wait }
        $sent.Request.InheritConsole | Should -BeFalse
    }

    It 'refuses <Name>, a program named as this computer names files (Windows)' -ForEach @(
        @{ Name = 'a full path'; Program = 'C:\Windows\System32\whoami.exe' }
        @{ Name = 'a path written with a backslash'; Program = '.\build.sh' }
        @{ Name = 'a path on a drive''s current folder'; Program = 'C:tool' }
    ) {
        Assert-RefusedBeforeLaunch { Invoke-MxcNative -MxcPolicy $policy -MxcFilePath $Program } MxcCommandNotInContainer process.commandLine
        Assert-RefusedBeforeLaunch { Start-MxcProcess $Program -MxcPolicy $policy } MxcCommandNotInContainer process.commandLine
    }

    It 'refuses a native command of this computer under $PSNativeCommandMxcPolicy, and does not run it (Windows)' {
        $PSNativeCommandMxcPolicy = $policy
        Assert-RefusedBeforeLaunch { whoami.exe } MxcCommandNotInContainer
    }

    It 'refuses the working directory <Directory> before anything asks about it (Windows)' -ForEach @(
        @{ Directory = '/tmp' }
        @{ Directory = '/mnt/c/work' }
        @{ Directory = '\\localhost\c$\Windows' }
        @{ Directory = '\\?\C:\Windows' }
    ) {
        Assert-RefusedBeforeLaunch { Invoke-MxcNative -MxcPolicy $policy -WorkingDirectory $Directory -MxcFilePath true } `
            MxcWorkingDirectoryNotOnDrive process.cwd
    }

    It 'refuses a current location which is not in the file system (Windows)' {
        Set-Location HKCU:\
        Assert-RefusedBeforeLaunch { Invoke-MxcNative -MxcPolicy $policy -MxcFilePath true } MxcWorkingDirectoryNotFileSystem
    }

    It 'refuses a working directory on a drive which the policy does not grant (Windows)' {
        Set-Location $TestDrive
        Assert-RefusedBeforeLaunch { Invoke-MxcNative -MxcPolicy $policy -MxcFilePath true } `
            MxcWorkingDirectoryNotGranted '/mnt/<drive>'
    }

    It 'refuses an interactive pwsh, which would need this console (Windows)' {
        Assert-RefusedBeforeLaunch { pwsh -MxcPolicy $policy -NoProfile } MxcConsoleNotSupported Enter-MxcSession
    }

    It '<Name> starts the image''s own pwsh, not this computer''s (Windows)' -ForEach @(
        @{ Name = 'Invoke-MxcCommand'; Script = { Invoke-MxcCommand -MxcPolicy $policy { 1 } } }
        @{ Name = 'Start-MxcJob'; Script = { Start-MxcJob -MxcPolicy $policy { 1 } } }
        @{ Name = 'New-PSSession -MxcPolicy'; Script = { New-PSSession -MxcPolicy $policy } }
    ) {
        $mxc.Remoting.Refusal = [Microsoft.PowerShell.Mxc.MxcException]::new('MxcLaunchFailed', 'recorded', $null, $null, $null)
        $count = $mxc.Remoting.Requests.Count
        try { $null = Get-TerminatingError $Script } finally { $mxc.Remoting.Refusal = $null }
        $mxc.Remoting.Requests.Count | Should -Be ($count + 1)
        $mxc.Remoting.Requests[-1].Process.CommandLine | Should -BeExactly "'pwsh' '-NoLogo' '-NoProfile' '-s'"
    }

    It 'closes standard input when none is redirected, and reports the exit code (Windows)' {
        $script = Join-Path $TestDrive 'reads.ps1'
        Set-Content $script 'exit 7 + [Console]::In.ReadToEnd().Length'
        $mxc.Launcher.StandIn = "`"$($mxc.Launcher.Pwsh)`" -NoProfile -File `"$script`""
        try {
            $handle = Start-MxcProcess reads -MxcPolicy $policy -PassThru
            $handle.WaitForExit(30000) | Should -BeTrue
            $handle.ExitCode | Should -Be 7
        }
        finally { $mxc.Launcher.StandIn = $null; $mxc.Launcher.Processes[-1].Kill() }
    }

    It 'writes what the program writes to the caller''s own output and error (Windows)' {
        $program = Join-Path $TestDrive 'writes.ps1'
        Set-Content $program '[Console]::Out.WriteLine("to output"); [Console]::Error.WriteLine("to error")'
        $caller = Join-Path $TestDrive 'caller.ps1'
        Set-Content $caller @"
. '$PSScriptRoot/TestSetup.ps1'
`$policy = New-TestPolicy '$work'
`$policy.Containment = 'wslc'
`$mxc.Launcher.StandIn = '"$($mxc.Launcher.Pwsh)" -NoProfile -File "$program"'
Set-Location '$work'
Start-MxcProcess writes -MxcPolicy `$policy -Wait
"@
        $info = [Diagnostics.ProcessStartInfo]::new($mxc.Launcher.Pwsh)
        foreach ($argument in '-NoProfile', '-File', $caller) { $info.ArgumentList.Add($argument) }
        $info.RedirectStandardOutput = $info.RedirectStandardError = $true
        $child = [Diagnostics.Process]::Start($info)
        $out = $child.StandardOutput.ReadToEndAsync()
        $err = $child.StandardError.ReadToEndAsync()
        if (-not $child.WaitForExit(60000)) { $child.Kill($true); throw 'The caller did not end.' }
        $out.Result | Should -Match 'to output'
        $err.Result | Should -Match 'to error'
    }
}
