# Source text for the help of the Runtime cmdlets. Build-Help.ps1 turns it into MAML; syntax, types and positions come
# from the module itself. Help.Tests.ps1 runs every example, so examples here avoid starting a container where they can.
@{
    Common = @{
        MxcPolicy      = 'The policy the container runs under: an MxcPolicy object, the name of a registered policy, or a path to MXC JSON.'
        AllowUnenforced = 'Starts even when the backend cannot enforce every rule. It never lets contained code reach a folder this shell trusts.'
        MxcStart       = 'When the container starts: Lazy (default) on the first call, Eager during this command, or Warm from a pre-started pool.'
        LanguageMode   = "The language mode the module's own code runs in inside the container. The policy's own setting when omitted."
        EndpointLanguageMode = 'The language mode for what the host may send: command calls, or script. The policy''s own setting when omitted.'
    }
    Commands = [ordered]@{
        'New-MxcSession' = @{
            Synopsis = 'Creates a contained session that modules can share.'
            Description = 'Creates a session of its own under a policy, so that several modules imported with -MxcSession share one container and their commands can fuse into one pipeline.', 'The container does not start until the session is first used, unless -MxcStart Eager or Warm is given.'
            Parameters = @{
                ShareVariable = 'Names of host variables whose values are copied into the container when it starts.'
                NoHostPrompt  = 'Fails instead of prompting the host when contained code would ask the user a question.'
            }
            Examples = @(
                @{ Title = 'Share one container between modules'; Code = '$s = New-MxcSession BuildTools
Import-MxcModule Widgets -MxcSession $s
Import-MxcModule CoolTools -MxcSession $s'; Remarks = 'Both modules run in the same container, so their commands can fuse.'; NoRun = $true }
            )
            Links = 'Import-MxcModule', 'Get-MxcContainer', 'New-MxcPolicy'
        }
        'Get-MxcContainer' = @{
            Synopsis = 'Lists the running containers this PowerShell started.'
            Description = 'Returns one object for each container this session started that is still running, newest first. Filter by policy name or by process id.'
            Parameters = @{
                PolicyName = 'Policy names to match, with wildcards. The default is every running container.'
                Id         = 'Process ids of containers to return.'
            }
            Examples = @(
                @{ Title = 'List every running container'; Code = 'Get-MxcContainer'; Remarks = 'Empty when this PowerShell has started none.' }
                @{ Title = 'Containers of one policy'; Code = 'Get-MxcContainer -PolicyName Build*'; Remarks = 'Matches policy names by wildcard.' }
            )
            Links = 'Stop-MxcContainer', 'New-MxcSession'
        }
        'Stop-MxcContainer' = @{
            Synopsis = 'Ends running containers.'
            Description = 'Stops containers at once, by process id, by policy name, or from the pipeline. A session whose container is stopped is over; a warm pool starts another only when it is next used.'
            Parameters = @{
                Id          = 'Process ids of the containers to stop.'
                PolicyName  = 'Policy names to match, with wildcards.'
                InputObject = 'Container objects from Get-MxcContainer.'
            }
            Examples = @(
                @{ Title = 'Stop every container of a policy'; Code = 'Get-MxcContainer -PolicyName BuildTools | Stop-MxcContainer'; Remarks = 'Piping from Get-MxcContainer stops only what is running.'; NoRun = $true }
            )
            Links = 'Get-MxcContainer'
        }
        'Set-MxcWarmPool' = @{
            Synopsis = 'Keeps started containers ready for a policy.'
            Description = 'Keeps a number of contained PowerShells started for a policy, so that the first call under it does not wait for a container. A count of 0 ends the pool.'
            Parameters = @{
                Count = 'How many to keep ready, from 0 to 10. 0 ends the pool.'
            }
            Examples = @(
                @{ Title = 'Stop the warm pool for a policy'; Code = 'Set-MxcWarmPool BuildTools 0'; Remarks = 'Releases any containers the pool was keeping ready.' }
            )
            Links = 'New-MxcSession', 'Measure-MxcStartup'
        }
        'Measure-MxcStartup' = @{
            Synopsis = 'Measures container start and call times under a policy.'
            Description = 'Starts containers of its own under a policy, times a cold start, a warm-pool start and a do-nothing call, and ends the containers afterwards. Times are medians in milliseconds.', 'Use it to check the startup targets, not in a script that does other work: it launches several containers.'
            Parameters = @{
                Count = 'How many starts of each kind to measure, from 1 to 100. The default is 3.'
            }
            Examples = @(
                @{ Title = 'Measure one start under a policy'; Code = 'Measure-MxcStartup BuildTools -Count 1'; Remarks = 'Reports cold start, warm start and per-call times.'; NoRun = $true }
            )
            Links = 'Set-MxcWarmPool', 'New-MxcSession'
        }
    }
}
