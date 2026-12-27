# Source text for the help of the Proxy cmdlets. Build-Help.ps1 turns it into MAML. Help.Tests.ps1 runs every example;
# examples that would start a container are marked NoRun and only illustrate. The cache cmdlets run for real.
@{
    Common = @{
        MxcPolicy      = 'The policy the module runs under in the container: an MxcPolicy object, a registered name, or a path to MXC JSON.'
        LanguageMode   = "The language mode the module's own code runs in inside the container. FullLanguage by default; ConstrainedLanguage for an untrusted script module."
        EndpointLanguageMode = 'The language mode for what the host may send to the container: NoLanguage (command calls only) by default.'
        AllowUnenforced = 'Imports even when the backend cannot enforce every rule of the policy. It never lets contained code reach a folder this shell trusts.'
        Name           = 'Names of the cached proxies, with wildcards. The default is every proxy.'
        Version        = 'Only the entries of this module version.'
    }
    Commands = [ordered]@{
        'Import-MxcModule' = @{
            Synopsis = 'Loads a module into a container and a proxy for it here.'
            Description = 'Loads the real module into a pwsh server running inside an MXC container and loads a proxy module of the same name into this runspace. The user calls the same commands; each proxy forwards the call to the container.', 'A cached proxy is loaded without starting a container. On a cache miss the container starts, the module is imported there, its metadata is collected as data, and the proxy is generated and cached.'
            Parameters = @{
                Name         = 'Module names, folders or manifest paths to import contained.'
                MxcSession   = 'An existing session (from New-MxcSession) to run in, so that modules can share one container.'
                StateSync    = 'How host state reaches the container: HostToContainer, Bidirectional, or None.'
                AllowEnvironmentBackflow = 'Names of environment variables the container may change back in the host.'
                OnUngrantedLocation = 'What to do when the host location is not granted: the contained location is left unchanged, with a warning by default.'
                MxcStart     = 'When the container starts: Lazy (default) on the first call, Eager during import, or Warm from a pre-started pool.'
                NoHostPrompt = 'Fails instead of prompting the host when contained code would ask the user a question.'
                ShareVariable = 'Names of host variables whose values are copied into the container.'
                MinimumVersion = 'The least module version to import.'
                MaximumVersion = 'The greatest module version to import.'
                RequiredVersion = 'The exact module version to import.'
                Prefix       = 'A prefix added to the noun of every imported command, as with Import-Module.'
                Global       = 'Imports into the global session state.'
                DisableNameChecking = 'Does not warn about unapproved verbs.'
                NoClobber    = 'Does not import a command whose name is already in use.'
                Force        = 'Imports again even when the module is already loaded.'
                PassThru     = 'Returns the loaded proxy module.'
            }
            Examples = @(
                @{ Title = 'Import a module contained'; Code = 'Import-MxcModule Widgets -MxcPolicy BuildTools'; Remarks = 'The module runs in a container; the proxy here forwards each call.'; NoRun = $true }
                @{ Title = 'Constrain an untrusted script module'; Code = 'Import-MxcModule SomeGalleryModule -MxcPolicy Untrusted -LanguageMode ConstrainedLanguage'; Remarks = 'MXC holds what any code reaches; the language mode limits what its script can express.'; NoRun = $true }
            )
            Links = 'New-MxcSession', 'New-MxcProxyModule', 'Get-MxcProxyCache'
        }
        'New-MxcProxyModule' = @{
            Synopsis = 'Generates a proxy module ahead of time.'
            Description = 'Generates a proxy for a module without loading it, to ship beside the module in its MxcProxy folder or to fill the cache. The module is read in a container under a read-only policy; none of its code runs in the host.'
            Parameters = @{
                Path       = 'A module name, folder or manifest to generate a proxy for.'
                OutputPath = "Where to write the proxy, normally the module's MxcProxy folder. Without it the proxy goes to the cache."
            }
            Examples = @(
                @{ Title = 'Ship a proxy with a module'; Code = 'New-MxcProxyModule ./Widgets -OutputPath ./Widgets/MxcProxy'; Remarks = 'Writes the proxy next to the module so an import needs no container.'; NoRun = $true }
            )
            Links = 'Import-MxcModule', 'Get-MxcProxyCache'
        }
        'Get-MxcProxyCache' = @{
            Synopsis = 'Lists cached proxy modules.'
            Description = 'Returns one object for each generated proxy in the cache, with its module name, version, policy and the key that decides which proxy fits an import.'
            Parameters = @{}
            Examples = @(
                @{ Title = 'List cached proxies'; Code = 'Get-MxcProxyCache | Select-Object Name, Version, PolicyName'; Remarks = 'Empty when nothing has been imported contained yet.' }
            )
            Links = 'Clear-MxcProxyCache', 'Import-MxcModule'
        }
        'Clear-MxcProxyCache' = @{
            Synopsis = 'Deletes cached proxy modules.'
            Description = 'Removes generated proxies from the cache by name and version, or the entries piped from Get-MxcProxyCache. The next import generates them again.'
            Parameters = @{
                InputObject = 'Cache entries from Get-MxcProxyCache to delete.'
            }
            Examples = @(
                @{ Title = 'Clear the whole cache'; Code = 'Clear-MxcProxyCache -Confirm:$false'; Remarks = 'The next contained import regenerates what it needs.' }
            )
            Links = 'Get-MxcProxyCache', 'Import-MxcModule'
        }
    }
}
