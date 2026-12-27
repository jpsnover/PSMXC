BeforeAll {
    . "$PSScriptRoot/TestSetup.ps1"
    $work = (New-Item -ItemType Directory (Join-Path $TestDrive work)).FullName
    $policy = New-TestPolicy $work
    Set-Location $work

    $runs = @{
        'Start-MxcProcess'  = { param([hashtable] $more) Start-MxcProcess pwsh '-NoProfile', '-Command', '"SECRET-ARGUMENT"' -MxcPolicy $policy -Wait -RedirectStandardOutput o.txt @more }
        'Invoke-MxcNative'  = { param([hashtable] $more) Invoke-MxcNative -MxcPolicy $policy @more -- pwsh -NoProfile -Command '"SECRET-ARGUMENT"' }
        'Invoke-MxcCommand' = { param([hashtable] $more) Invoke-MxcCommand -MxcPolicy $policy { 'SECRET-ARGUMENT' } @more }
        'Start-MxcJob'      = {
            param([hashtable] $more)
            Start-MxcJob -MxcPolicy $policy { 'SECRET-ARGUMENT' } @more | ForEach-Object {
                if ($_ -is [System.Management.Automation.Job]) { $null = $_ | Receive-Job -Wait -AutoRemoveJob } else { $_ }
            }
        }
    }
}

# The launcher writes the record (docs/design.md D46); src/Runtime/tests/Audit.Tests.ps1 covers the record itself. What is
# Launch's is what each request says for it. Sessions and learning runs are checked in real containers, in the
# Contained*.Tests.ps1 files.
Describe 'What a launch request says for the audit record' {
    AfterEach { $mxc.Launcher.AuditFailure = $null; $mxc.Remoting.AuditFailure = $null }

    It '<Cmdlet> names its kind and program, and no argument' -ForEach @(
        @{ Cmdlet = 'Start-MxcProcess'; Kind = 'Process'; Seam = 'Launcher' }
        @{ Cmdlet = 'Invoke-MxcNative'; Kind = 'Native'; Seam = 'Launcher' }
        @{ Cmdlet = 'Invoke-MxcCommand'; Kind = 'Command'; Seam = 'Remoting' }
        @{ Cmdlet = 'Start-MxcJob'; Kind = 'Job'; Seam = 'Remoting' }
    ) {
        $null = & $runs[$Cmdlet] @{}
        $request = $mxc.$Seam.Requests[-1]
        $request.Kind | Should -BeExactly $Kind
        $request.Executable | Should -BeExactly $mxc.Launcher.Pwsh
        $request.AllowUnenforced | Should -BeFalse
        $request.Permissive | Should -BeFalse

        $null = & $runs[$Cmdlet] @{ AllowUnenforced = $true }
        $mxc.$Seam.Requests[-1].AllowUnenforced | Should -BeTrue
    }

    It 'names the program that runs when it is not pwsh' {
        $program = $IsWindows ? (Get-Command findstr.exe).Source : '/bin/echo'
        $null = Start-MxcProcess $program 'SECRET-ARGUMENT', "$work/o.txt" -MxcPolicy $policy -Wait -RedirectStandardOutput p.txt
        $mxc.Launcher.Requests[-1].Executable | Should -BeExactly $program
    }

    It '<_> writes what the launcher could not record to the verbose stream' -ForEach 'Start-MxcProcess', 'Invoke-MxcNative', 'Invoke-MxcCommand', 'Start-MxcJob' {
        $mxc.Launcher.AuditFailure = $mxc.Remoting.AuditFailure = 'the log is down'
        $verbose = & $runs[$_] @{ Verbose = $true } 4>&1 | Where-Object { $_ -is [System.Management.Automation.VerboseRecord] }
        $verbose.Message | Should -Contain 'the log is down'
    }
}
