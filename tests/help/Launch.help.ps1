# Source text for the help of the Launch cmdlets. Build-Help.ps1 turns it into MAML. Help.Tests.ps1 runs every example;
# these cmdlets can only be shown by starting a container (and one is interactive), so their examples are NoRun.
$builtInPolicy = 'Runs contained under this policy: an MxcPolicy object, a registered policy name, or a path to MXC JSON. Without it the command is the built-in one.'
@{
    Common = @{
        MxcPolicy        = 'The policy the process or session runs under: an MxcPolicy object, a registered policy name, or a path to MXC JSON. The cmdlet fills the policy''s process section itself.'
        WorkingDirectory = 'The contained working directory. The current file-system location when omitted; the policy must grant it.'
        Environment      = 'Variables to add or override before the policy''s environment filter runs. A null value removes one.'
        AllowUnenforced  = 'Launches even when the backend cannot enforce every rule. It never lets contained code reach a folder this shell trusts.'
        MxcDenialVariable = 'Name of a variable that receives the run''s denials as [MxcDenial] objects, like -ErrorVariable. "+name" appends.'
        ScriptBlock      = 'The script block to run in the container. $using: values are taken from the caller.'
        ArgumentList     = 'Arguments passed to the script block.'
        InputObject      = 'Pipeline input for the contained code.'
        # Parameters of the built-in commands for other computers. With -MxcPolicy each is an error.
        AllowRedirection  = 'Allows the connection to be redirected to another URI.'
        ApplicationName   = 'The application segment of the connection URI.'
        Authentication    = 'How the credential is authenticated.'
        CertificateThumbprint = 'The certificate that authenticates the user, by its thumbprint.'
        ComputerName      = 'The other computer, by name or address.'
        ConfigurationName = 'The session configuration to use on the other side.'
        ConnectingTimeout = 'How long, in milliseconds, to try to connect.'
        ConnectionUri     = 'The full URI to connect to.'
        ContainerId       = 'The ID of a Windows container. This is not an MXC container.'
        Credential        = 'The user account to act as.'
        EnableNetworkAccess = 'Gives a loopback session an interactive token, so that it can use the network.'
        HostName          = 'The computer to connect to over SSH, optionally as user@host:port.'
        KeyFilePath       = 'The private key file for SSH.'
        Options           = 'SSH options, as a hashtable.'
        Port              = 'The network port on the other computer.'
        RunAsAdministrator = 'Runs elevated in the Windows container of -ContainerId.'
        Session           = 'An existing PSSession to use.'
        SessionOption     = 'Advanced options for the session, from New-PSSessionOption.'
        SSHConnection     = 'Hashtables that each describe one SSH connection.'
        SSHTransport      = 'Connects over SSH.'
        Subsystem         = 'The SSH subsystem to use on the other computer.'
        ThrottleLimit     = 'The largest number of connections at the same time.'
        UserName          = 'The user name for SSH.'
        UseSSL            = 'Connects over TLS.'
        VMId              = 'The ID of a virtual machine.'
        VMName            = 'The name of a virtual machine.'
    }
    Commands = [ordered]@{
        'Start-MxcProcess' = @{
            Synopsis = 'Starts a process inside a container.'
            Description = 'Launches a program through the MXC SDK under a policy, filling the process section (command line, working directory, environment) from the call. There is no uncontained launch path.', '-Verb and -Credential are errors, because ShellExecute and alternate credentials would bypass the SDK launch.'
            Parameters = @{
                FilePath     = 'The program to run.'
                ArgumentList = 'The program''s arguments, one element per argument; the caller quotes nothing.'
                Wait         = 'Waits for the process to exit before returning.'
                PassThru     = 'Returns an object for the started process.'
                NoNewWindow  = 'Accepted for Start-Process compatibility; a contained process always uses the caller''s console.'
                RedirectStandardInput  = 'A file to read the process''s standard input from.'
                RedirectStandardOutput = 'A file to write the process''s standard output to.'
                RedirectStandardError  = 'A file to write the process''s standard error to.'
                Verb         = 'Not supported: naming a verb is an error, because ShellExecute bypasses the contained launch.'
                Credential   = 'Not supported: alternate credentials are an error, because they bypass the contained launch.'
            }
            Examples = @(
                @{ Title = 'Run a native build tool contained'; Code = "Start-MxcProcess npm -ArgumentList 'run','build' -MxcPolicy BuildTools -Wait"; Remarks = 'npm runs with no network and one writable folder, under the policy.'; NoRun = $true }
            )
            Links = 'Start-MxcJob', 'Invoke-MxcCommand', 'New-MxcPolicy'
        }
        'Start-MxcJob' = @{
            Synopsis = 'Starts a background job whose pwsh child is contained.'
            Description = 'Runs a script block in a contained pwsh as a background job. Receive-Job, Wait-Job and Stop-Job work as usual. $using: values are taken when the job starts.'
            Parameters = @{
                Name = 'A name for the job.'
            }
            Examples = @(
                @{ Title = 'A contained background job'; Code = '$job = Start-MxcJob -MxcPolicy BuildTools { Get-ChildItem . -Recurse | Measure-Object Length -Sum }
Receive-Job $job -Wait'; Remarks = 'The job''s pwsh child runs under the policy.'; NoRun = $true }
            )
            Links = 'Start-MxcProcess', 'Invoke-MxcCommand'
        }
        'Invoke-MxcCommand' = @{
            Synopsis = 'Runs a script block in a contained pwsh and streams the results.'
            Description = 'Runs a script block in a contained pwsh and streams its output back, like Invoke-Command to a remote session. $using: brings caller values in.'
            Parameters = @{}
            Examples = @(
                @{ Title = 'Run a one-off contained block with a caller variable'; Code = @'
$pattern = 'TODO'
Invoke-MxcCommand -MxcPolicy BuildTools { Select-String -Path .\*.cs -Pattern $using:pattern }
'@; Remarks = '$using:pattern carries the host value into the container.'; NoRun = $true }
            )
            Links = 'Start-MxcJob', 'Enter-MxcSession'
        }
        'Invoke-MxcNative' = @{
            Synopsis = 'Runs a native command under a policy.'
            Description = 'Runs a native (non-PowerShell) command in a container, returning its standard output as lines of text or as bytes. Defaults to the policy in $PSNativeCommandMxcPolicy when -MxcPolicy is omitted.',
                'While $PSNativeCommandMxcPolicy holds a policy, a program called by its name or path runs contained too, as if through this cmdlet, and a policy that cannot be used stops the call. Not covered are a program called through a command object, such as & (Get-Command git), one started through .NET, and one that a module starts while the variable is set only in the caller''s local scope.'
            Parameters = @{
                MxcFilePath     = 'The native program to run.'
                MxcArgumentList = 'The program''s arguments. Put "--" before them to pass switches PowerShell would otherwise take for itself.'
                AsByteStream    = 'Emit standard output as byte arrays instead of lines of text.'
            }
            Examples = @(
                @{ Title = 'Run a native tool contained'; Code = 'Invoke-MxcNative git status -MxcPolicy BuildTools'; Remarks = 'git runs under the policy; its output comes back as text.'; NoRun = $true }
            )
            Links = 'Start-MxcProcess', 'New-MxcPolicy'
        }
        'Enter-MxcSession' = @{
            Synopsis = 'Starts an interactive contained session.'
            Description = 'Opens an interactive prompt in a contained pwsh. "exit" or Exit-PSSession returns to the host and ends the container.',
                'Where this module is loaded, "pwsh -MxcPolicy <policy>" starts a contained shell on the same console, with the other arguments of pwsh.',
                'Write -MxcPolicy in the command itself; from a splatted variable it is not seen, and pwsh then refuses it. A pwsh without -MxcPolicy in the same pipeline as one with it is refused. -AllowUnenforced and -WorkingDirectory work with it. An interactive contained shell saves no command history unless the policy lets it write the history folder.'
            Parameters = @{}
            Examples = @(
                @{ Title = 'Work interactively in a container'; Code = 'Enter-MxcSession BuildTools'; Remarks = 'Everything typed runs under the policy until you exit.'; NoRun = $true }
            )
            Links = 'Invoke-MxcCommand', 'New-MxcSession'
        }
        'Invoke-MxcLearning' = @{
            Synopsis = 'Runs code in a container and records what it was denied.'
            Description = 'Runs a script block in a container and returns the denials as [MxcDenial] objects, so Update-MxcPolicy can turn them into rules. It blocks and records, so the loop is safe with untrusted code. Denial recording needs the Windows process container.', '-Permissive maps to MXC''s allow-and-record mode and needs -Force, because it turns containment off.'
            Parameters = @{
                Permissive = 'Allow and record instead of blocking. Turns containment off, so it requires -Force.'
                Force      = 'Confirms a permissive run, which is uncontained.'
            }
            Examples = @(
                @{ Title = 'Learn the rules a program needs'; Code = '$denials = Invoke-MxcLearning -MxcPolicy $policy { Import-Module Pester; Invoke-Pester .\tests }
$policy = $denials | Where-Object Resource -like "$PWD\*" | Update-MxcPolicy $policy'; Remarks = 'Denial recording needs the Windows process container.'; NoRun = $true }
            )
            Links = 'Update-MxcPolicy', 'Start-MxcProcess'
        }
        # The built-in commands with -MxcPolicy added (design D51). What they add only with -MxcPolicy is in the description,
        # because the parameter list shows what the command has without it.
        'Start-Process' = @{
            Synopsis = 'Starts a process as the built-in Start-Process does, or contained with -MxcPolicy.'
            Description = 'Without -MxcPolicy this is the built-in Start-Process, unchanged, as long as $PSNativeCommandMxcPolicy is not set. With -MxcPolicy, the program runs in a container under the policy, as with Start-MxcProcess.',
                'While $PSNativeCommandMxcPolicy holds a policy, Start-Process runs the program contained under it without -MxcPolicy too, and all that is said here about -MxcPolicy applies. -MxcPolicy wins over the variable.',
                'With -MxcPolicy these parameters work: FilePath, ArgumentList, Wait, PassThru, NoNewWindow, RedirectStandardInput, RedirectStandardOutput, RedirectStandardError, WorkingDirectory and Environment. Any other is an error that names it, and nothing starts. The command then also takes -MxcDenialVariable and -AllowUnenforced, which Start-MxcProcess describes.',
                'The argument list is joined with spaces, as the built-in does, so an argument that contains a space needs its own quotes. Start-MxcProcess passes each element as one argument.',
                'Calling Microsoft.PowerShell.Management\Start-Process reaches the built-in, which knows no -MxcPolicy. While $PSNativeCommandMxcPolicy is set it fails and starts nothing.'
            Parameters = @{
                MxcPolicy    = 'Runs contained under this policy: an MxcPolicy object, a registered policy name, or a path to MXC JSON. Without it the policy in $PSNativeCommandMxcPolicy counts, and when that is not set either, the command is the built-in one.'
                FilePath     = 'The program to run. With -MxcPolicy it is required.'
                ArgumentList = 'The arguments for the program. They are joined with spaces.'
                Wait         = 'Waits for the process to exit before returning.'
                PassThru     = 'Returns an object for the started process.'
                NoNewWindow  = 'Uses the current console. A contained process always does.'
                RedirectStandardInput  = 'A file to read standard input from.'
                RedirectStandardOutput = 'A file to write standard output to.'
                RedirectStandardError  = 'A file to write standard error to.'
                WorkingDirectory = 'The folder the process starts in. With -MxcPolicy the policy must grant it.'
                Environment  = 'Variables to add or override for the process, as a hashtable. A null value removes one.'
                Credential   = 'The user account to run as. An error with -MxcPolicy.'
                LoadUserProfile = 'Loads the Windows user profile of the account. An error with -MxcPolicy.'
                UseNewEnvironment = 'Starts with the default variables instead of those of this session. An error with -MxcPolicy, where the policy decides which variables pass.'
                Verb         = 'The shell verb to use, such as RunAs. An error with -MxcPolicy.'
                WindowStyle  = 'The state of the new window. An error with -MxcPolicy.'
            }
            Examples = @(
                @{ Title = 'Run a build tool contained'; Code = "Start-Process npm -ArgumentList 'run', 'build' -MxcPolicy BuildTools -Wait"; Remarks = 'Only -MxcPolicy differs from the uncontained command.'; NoRun = $true }
            )
            Links = 'Start-MxcProcess', 'New-MxcPolicy'
        }
        'Start-Job' = @{
            Synopsis = 'Starts a background job as the built-in Start-Job does, or contained with -MxcPolicy.'
            Description = 'Without -MxcPolicy this is the built-in Start-Job, unchanged. With it, the job''s pwsh runs in a container under the policy, as with Start-MxcJob.',
                'With -MxcPolicy these parameters work: ScriptBlock, Name, ArgumentList, InputObject and WorkingDirectory. Any other is an error that names it, and nothing starts. The command then also takes -MxcDenialVariable, -AllowUnenforced and -Environment, which Start-MxcJob describes.',
                'Calling Microsoft.PowerShell.Core\Start-Job reaches the built-in, which knows no -MxcPolicy.'
            Parameters = @{
                MxcPolicy    = $builtInPolicy
                ScriptBlock  = 'The code to run in the job. $using: values are taken when the job starts. With -MxcPolicy it is required.'
                Name         = 'A name for the job.'
                InputObject  = 'Input for the script block, which reads it as $input.'
                WorkingDirectory = 'The folder the job starts in. With -MxcPolicy the policy must grant it.'
                FilePath     = 'A script file to run as the job. An error with -MxcPolicy.'
                LiteralPath  = 'A script file to run as the job, with no wildcards. An error with -MxcPolicy.'
                InitializationScript = 'Code to run before the job starts. An error with -MxcPolicy.'
                DefinitionName = 'The name of a job definition to start. An error with -MxcPolicy.'
                DefinitionPath = 'The path of a job definition to start. An error with -MxcPolicy.'
                Type         = 'The type of the job definition. An error with -MxcPolicy.'
                PSVersion    = 'The Windows PowerShell version to run the job in. An error with -MxcPolicy.'
                RunAs32      = 'Runs the job in a 32-bit process. An error with -MxcPolicy.'
            }
            Examples = @(
                @{ Title = 'Run a contained job and see what it was denied'; Code = '$job = Start-Job -MxcPolicy BuildTools -MxcDenialVariable denied { Get-ChildItem . -Recurse | Measure-Object Length -Sum }
Receive-Job $job -Wait
$denied'; Remarks = 'Denials are recorded on Windows. $denied is complete when the job has ended.'; NoRun = $true }
            )
            Links = 'Start-MxcJob', 'New-MxcPolicy'
        }
        'Invoke-Command' = @{
            Synopsis = 'Runs a script block as the built-in Invoke-Command does, or in a container with -MxcPolicy.'
            Description = 'Without -MxcPolicy this is the built-in Invoke-Command, unchanged. With it, the script block runs in a contained pwsh under the policy, as with Invoke-MxcCommand, or as a contained job with -AsJob.',
                'With -MxcPolicy these parameters work: ScriptBlock, ArgumentList, InputObject, HideComputerName, AsJob, and JobName together with AsJob. Any other is an error that names it, and nothing runs. The command then also takes -MxcDenialVariable, -AllowUnenforced, -WorkingDirectory and -Environment, which Invoke-MxcCommand describes.',
                'Each call starts a container of its own. To keep state between calls, make a session with New-PSSession -MxcPolicy and pass it to -Session, without -MxcPolicy.',
                'Calling Microsoft.PowerShell.Core\Invoke-Command reaches the built-in, which knows no -MxcPolicy.'
            Parameters = @{
                MxcPolicy    = $builtInPolicy
                ScriptBlock  = 'The code to run. A contained or remote script block takes the caller''s values with $using:. With -MxcPolicy it is required.'
                InputObject  = 'Input for the script block, which reads it as $input.'
                NoNewScope   = 'Runs the script block in the current scope. An error with -MxcPolicy.'
                AsJob        = 'Runs as a background job and returns the job.'
                JobName      = 'A name for the job of -AsJob.'
                HideComputerName = 'Leaves the computer name out of the displayed output. It changes nothing for a contained run.'
                FilePath     = 'A local script file to run on the other computer. An error with -MxcPolicy.'
                InDisconnectedSession = 'Starts the command in a session that is then disconnected. An error with -MxcPolicy.'
                SessionName  = 'Names for the sessions of -InDisconnectedSession. An error with -MxcPolicy.'
                RemoteDebug  = 'Stops the remote command in the debugger. An error with -MxcPolicy.'
            }
            Examples = @(
                @{ Title = 'Run a script block contained'; Code = @'
$pattern = 'TODO'
Invoke-Command -MxcPolicy BuildTools { Select-String -Path .\*.cs -Pattern $using:pattern }
'@; Remarks = '$using:pattern carries the value into the container.'; NoRun = $true }
            )
            Links = 'Invoke-MxcCommand', 'New-PSSession', 'New-MxcPolicy'
        }
        'New-PSSession' = @{
            Synopsis = 'Makes a PSSession as the built-in New-PSSession does, or one to a new container with -MxcPolicy.'
            Description = 'Without -MxcPolicy this is the built-in New-PSSession, unchanged. With it, a contained pwsh starts under the policy, and the result is a PSSession to it. Get-PSSession lists it, and Invoke-Command -Session runs code in it and keeps its state. Remove-PSSession ends the container.',
                'With -MxcPolicy only -Name works, with one name. Any other parameter is an error that names it, and nothing starts. The command then also takes -MxcDenialVariable, -AllowUnenforced, -WorkingDirectory and -Environment, which Invoke-MxcCommand describes. The variable of -MxcDenialVariable is filled in when the session is removed.',
                'A parameter named -MxcSession takes a session from New-MxcSession, not one from this command.',
                'Calling Microsoft.PowerShell.Core\New-PSSession reaches the built-in, which knows no -MxcPolicy.'
            Parameters = @{
                MxcPolicy    = $builtInPolicy
                Name         = 'A name for the session. With -MxcPolicy the command makes one session and takes one name.'
                UseWindowsPowerShell = 'Makes a session to Windows PowerShell on this computer. An error with -MxcPolicy.'
            }
            Examples = @(
                @{ Title = 'Keep state in a contained session'; Code = '$session = New-PSSession -MxcPolicy BuildTools
Invoke-Command -Session $session { $count = (Get-ChildItem -Recurse).Count }
Invoke-Command -Session $session { $count }
Remove-PSSession $session'; Remarks = '$count stays in the container between the calls. Remove-PSSession ends the container.'; NoRun = $true }
            )
            Links = 'Invoke-Command', 'Enter-PSSession', 'New-MxcSession'
        }
        'Enter-PSSession' = @{
            Synopsis = 'Enters a session as the built-in Enter-PSSession does, or a new container with -MxcPolicy.'
            Description = 'Without -MxcPolicy this is the built-in Enter-PSSession, unchanged. With it, an interactive prompt opens in a new contained pwsh, as with Enter-MxcSession. "exit" or Exit-PSSession returns to the host and ends the container.',
                'With -MxcPolicy none of the built-in''s own parameters works: each is an error that names it, and nothing starts. The command then also takes -MxcDenialVariable, -AllowUnenforced, -WorkingDirectory and -Environment, which Enter-MxcSession describes.',
                'Calling Microsoft.PowerShell.Core\Enter-PSSession reaches the built-in, which knows no -MxcPolicy.'
            Parameters = @{
                MxcPolicy    = $builtInPolicy
                Id           = 'The ID of an existing session to enter. An error with -MxcPolicy.'
                InstanceId   = 'The instance ID of an existing session to enter. An error with -MxcPolicy.'
                Name         = 'The name of an existing session to enter. An error with -MxcPolicy.'
            }
            Examples = @(
                @{ Title = 'Work interactively in a container'; Code = 'Enter-PSSession -MxcPolicy BuildTools'; Remarks = 'Everything typed runs under the policy until you exit.'; NoRun = $true }
            )
            Links = 'Enter-MxcSession', 'New-PSSession'
        }
    }
}
