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
        'Import-Module' = @{
            Synopsis = 'Imports modules as the built-in Import-Module does, or into a container.'
            Description = 'Without a containment parameter, a matching rule or a module that asks for containment, this is the built-in Import-Module, which stays available as Microsoft.PowerShell.Core\Import-Module.',
                'A module is imported into a container, as by Import-MxcModule, when -MxcPolicy or another containment parameter is given, when its manifest says Required = $true in PrivateData.PSData.Mxc, or when a rule in $PSModuleMxcPolicy or in the ModuleContainment setting of the machine matches it. The same applies when PowerShell loads a module by itself because one of its commands is used.',
                'When such a module cannot be contained, the import is refused. It is not loaded in this process instead. Rules do not apply to the modules that ship with PowerShell, below $PSHOME.',
                'These load a module in this process even when it must be contained, because PowerShell does not ask this cmdlet: "using module"; a runspace without this module, such as Start-ThreadJob or ForEach-Object -Parallel; and the built-in called by its full name, Microsoft.PowerShell.Core\Import-Module. "#requires -Modules" does contain it. Rules are therefore a safe default, not a barrier against the script that does the import.'
            Parameters = @{
                Name         = 'Module names, folders or paths to import.'
                FullyQualifiedName = 'Modules to import, given as module specifications with a name and a version or GUID.'
                ModuleInfo   = 'Module objects to import, for example from Get-Module -ListAvailable.'
                Assembly     = 'Assembly objects to import as modules. Not available for a contained module: the assembly is already loaded in this process.'
                Function     = 'Imports only these functions. Not available for a contained module.'
                Cmdlet       = 'Imports only these cmdlets. Not available for a contained module.'
                Variable     = 'Imports only these variables. Not available for a contained module.'
                Alias        = 'Imports only these aliases. Not available for a contained module.'
                ArgumentList = 'Arguments passed to the module script. Not available for a contained module.'
                AsCustomObject = 'Returns the module as an object whose members are its commands. Not available for a contained module.'
                SkipEditionCheck = 'Skips the check of the CompatiblePSEditions field. Not available for a contained module.'
                UseWindowsPowerShell = 'Imports the module through Windows PowerShell compatibility. Not available for a contained module.'
                PSSession    = 'A session on another computer to import the module from. It cannot be combined with a containment parameter. Rules and Required do not apply, because the code of the module runs on the other computer and only proxies are loaded here.'
                CimSession   = 'A CIM session on another computer to import the module from. It cannot be combined with a containment parameter. Rules and Required do not apply, because the code of the module runs on the other computer and only proxies are loaded here.'
                CimResourceUri = 'The resource URI to use with the CIM session.'
                CimNamespace = 'The CIM namespace to find modules in.'
                MinimumVersion = 'The least module version to import.'
                MaximumVersion = 'The greatest module version to import. It may end in a star.'
                RequiredVersion = 'The exact module version to import.'
                Prefix       = 'A prefix added to the noun of every imported command.'
                Global       = 'Imports into the global session state.'
                Scope        = 'Where the commands are imported: Local, the current scope, or Global. Without it they go to the scope of the caller, or of the module that calls.'
                DisableNameChecking = 'Does not warn about unapproved verbs.'
                NoClobber    = 'Does not import a command whose name is already in use.'
                Force        = 'Imports again even when the module is already loaded.'
                PassThru     = 'Returns the imported module. For a contained module this is its proxy.'
                MxcPolicy    = 'Imports the module into a container under this policy: an MxcPolicy object, a registered name, or a path to MXC JSON.'
                MxcSession   = 'Imports the module into this session from New-MxcSession. It cannot be combined with -MxcPolicy.'
                StateSync    = 'For a contained module: how host state reaches the container: HostToContainer, Bidirectional, or None.'
                AllowEnvironmentBackflow = 'For a contained module: names of environment variables the container may change back in the host.'
                OnUngrantedLocation = 'For a contained module: what to do when the host location is not granted. By default the contained location stays as it is, with a warning.'
                MxcStart     = 'For a contained module: when the container starts: Lazy (default) on the first call, Eager during import, or Warm from a pre-started pool.'
                NoHostPrompt = 'For a contained module: fails instead of prompting the host when contained code would ask the user a question.'
                ShareVariable = 'For a contained module: names of host variables whose values are copied into the container.'
            }
            Examples = @(
                @{ Title = 'Import a module contained'; Code = 'Import-Module Widgets -MxcPolicy BuildTools'; Remarks = 'The module runs in a container; the proxy here forwards each call.'; NoRun = $true }
                @{ Title = 'Contain every unsigned module'; Code = "`$PSModuleMxcPolicy = @{ Match = @{ Signed = `$false }; MxcPolicy = 'Untrusted' }`nImport-Module Widgets"; Remarks = 'The rule also applies when a command of such a module is used for the first time and PowerShell loads the module by itself.'; NoRun = $true }
                @{ Title = 'Import a module as usual'; Code = 'Import-Module Microsoft.PowerShell.Utility -PassThru'; Remarks = 'Nothing asks for containment, so the built-in cmdlet does the import.' }
            )
            Links = 'Import-MxcModule', 'Install-PSResource', 'New-MxcSession'
        }
        'Install-PSResource' = @{
            Synopsis = 'Installs resources as the original Install-PSResource does, and can prepare a module to run contained.'
            Description = 'Without -MxcPolicy this is Install-PSResource of the module Microsoft.PowerShell.PSResourceGet, which must be available. Its parameters come from the version of that module that is installed.',
                'With -MxcPolicy the policy is checked first, and nothing is installed when it cannot be used. After the installation, a container reads each module that was named and a proxy for it is put in the cache. The first contained import under the same policy then starts no container. When only the proxy fails, the module stays installed and an error says so. Installing does not make later imports contained: import the module with -MxcPolicy too.',
                'Once Microsoft.PowerShell.PSResourceGet is loaded, Get-Help and Get-Command show its cmdlet for the plain name, although a call still reaches this one. Use Microsoft.PowerShell.Mxc\Install-PSResource to see this help.'
            Parameters = @{
                Name         = 'Names of the resources to install.'
                Version      = 'The version to install, or a NuGet version range.'
                Prerelease   = 'Also considers prerelease versions.'
                Repository   = 'Names of the repositories to search. The default is every registered one, by priority.'
                Credential   = 'The credential for the repository. A plain user name makes PowerShell ask for the password.'
                Scope        = 'Installs for the current user (CurrentUser) or for everyone (AllUsers).'
                TemporaryPath = 'The folder for temporary files during the installation.'
                TrustRepository = 'Does not ask before it installs from an untrusted repository.'
                Reinstall    = 'Installs again even when this version is already installed.'
                Quiet        = 'Shows no progress.'
                AcceptLicense = 'Accepts the license of a resource that requires it, without asking.'
                NoClobber    = 'Does not install a resource with a command that an installed one already has.'
                SkipDependencyCheck = 'Does not install the resources that this one depends on.'
                AuthenticodeCheck = 'Checks signatures and catalogs before installing. Windows only.'
                PassThru     = 'Returns what was installed.'
                InputObject  = 'Resources from Find-PSResource to install.'
                RequiredResource = 'The resources to install and their options, as a hashtable or JSON.'
                RequiredResourceFile = 'A .psd1 or .json file that lists the resources to install.'
                MxcPolicy    = 'The policy to make the proxy for: an MxcPolicy object, a registered name, or a path to MXC JSON.'
                AllowUnenforced = 'Goes on even when the backend cannot enforce every rule of the policy. It needs -MxcPolicy.'
            }
            Examples = @(
                @{ Title = 'Install a module and import it contained'; Code = "Install-PSResource Widgets -MxcPolicy Untrusted`nImport-Module Widgets -MxcPolicy Untrusted"; Remarks = 'The proxy is ready, so the import starts no container. The first call does.'; NoRun = $true }
            )
            Links = 'Import-Module', 'Get-MxcProxyCache'
        }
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
                Scope        = 'Where the commands are imported: Local, the current scope, or Global, as with Import-Module.'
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
