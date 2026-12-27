# Source text for the help of the Launch cmdlets. Build-Help.ps1 turns it into MAML. Help.Tests.ps1 runs every example;
# these cmdlets can only be shown by starting a container (and one is interactive), so their examples are NoRun.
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
            Description = 'Runs a native (non-PowerShell) command in a container, returning its standard output as lines of text or as bytes. Defaults to the policy in $PSNativeCommandMxcPolicy when -MxcPolicy is omitted.'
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
            Description = 'Opens an interactive prompt in a contained pwsh. "exit" or Exit-PSSession returns to the host and ends the container.'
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
    }
}
