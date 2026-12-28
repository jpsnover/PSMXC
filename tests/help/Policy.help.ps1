# Source text for the help of the Policy cmdlets. Build-Help.ps1 turns it into MAML; syntax, types and positions come
# from the module itself. Help.Tests.ps1 runs every example, in a folder that has ./src, ./out, ./secrets and
# ./policies/Build.mxc.json, with a registered policy named BuildTools, and with $policy and $denials set.
@{
    Common = @{
        Policy = 'The policy to change. It is not modified: the cmdlet emits a changed copy.'
        Scope  = 'CurrentUser for your own store, or AllUsers for the machine store. Writing to the machine store needs administrator rights.'
        Force  = 'Replaces what already exists.'
    }
    Commands = [ordered]@{
        'New-MxcPolicy' = @{
            Synopsis = 'Creates an MXC policy.'
            Description = 'Creates a policy that grants nothing: no files beyond what the backend always allows, no network and no user interface.', 'Add rules by piping the policy to Add-MxcFileRule, Add-MxcNetworkRule, Set-MxcUiRule and Set-MxcEnvironmentRule. -ForPowerShell and -ForModule add the rules that pwsh or a module needs to start.', 'With -Containment Wslc, a Linux container in WSL, the policy asks for no user-interface restriction, because that backend cannot apply one. Set-MxcWslcConfig sets its image, limits and ports.'
            Parameters = @{
                Name = 'A name for the policy. Register-MxcPolicy and Export-MxcPolicy use it.'
                Containment = 'The kind of container. Process, the default, means the process container of this OS: ProcessContainer on Windows, Bubblewrap on Linux and Seatbelt on macOS.'
                ForPowerShell = 'Grants read access to the folder of the pwsh that runs in the container, and allows a user interface, because pwsh cannot start without it. The clipboard and input injection stay closed. With -Containment Wslc it names an image that has pwsh instead of granting the folder of a pwsh on this computer.'
                ForModule = 'Names or paths of modules. Grants read access to each module and to the modules its manifest requires. No code of the module runs. A user interface is allowed, as with -ForPowerShell.'
            }
            Examples = @(
                @{ Title = 'Build a policy in a pipeline'; Code = '$policy = New-MxcPolicy BuildTools -ForPowerShell |
    Add-MxcFileRule -ReadOnly ./src -ReadWrite ./out -Deny ./src/.secrets |
    Add-MxcNetworkRule -Egress -Allow -Cidr 140.82.112.0/20 -Protocol Tcp -Port 443'; Remarks = 'The container can read ./src except .secrets, write to ./out, and reach one network block on port 443.' }
                @{ Title = 'Start from what a module needs'; Code = 'New-MxcPolicy Archive -ForPowerShell -ForModule Microsoft.PowerShell.Archive'; Remarks = 'Grants read access to pwsh and to the module.' }
            )
            Links = 'Add-MxcFileRule', 'Add-MxcNetworkRule', 'Test-MxcPolicy'
        }
        'Add-MxcFileRule' = @{
            Synopsis = 'Adds file rules to a policy.'
            Description = 'Adds paths the container may read, may write, or may not touch. Relative, home and PowerShell drive paths are resolved to full paths. Wildcards are not expanded.', 'When rules overlap, the most specific path wins on Windows and Linux, so a grant below a denied folder opens that folder again. On macOS a deny always wins. A volume root, such as C:\ or /, is refused.', 'Write the real path when a path goes through a link inside a folder the policy makes writable. A launch refuses such a rule (MxcRuleThroughWritableLink), because a container could have changed the link.'
            Parameters = @{
                ReadOnly = 'Files or folders the container may read, including everything below a folder.'
                ReadWrite = 'Files or folders the container may read and write, including everything below a folder.'
                Deny = 'Files or folders the container may not touch, even below a granted folder.'
            }
            Examples = @(
                @{ Title = 'Grant a folder but not one inside it'; Code = '$policy | Add-MxcFileRule -ReadOnly ./src -Deny ./src/.secrets'; Remarks = 'The container can read ./src, but not ./src/.secrets.' }
            )
            Links = 'New-MxcPolicy', 'Update-MxcPolicy'
        }
        'Add-MxcNetworkRule' = @{
            Synopsis = 'Adds network rules to a policy.'
            Description = 'Adds egress rules by address block, port and protocol, or changes the ingress settings. Everything is denied until a rule allows it, and a deny rule beats an allow rule.', 'MXC has no ingress rules by address. -Ingress sets the default for all incoming connections or, with -HostLoopback, for the loopback of the host.'
            Parameters = @{
                Egress = 'The rule is for connections the container makes. Needs -Cidr or -HostName.'
                Ingress = 'The setting is for connections to the container.'
                Allow = 'Allows the traffic.'
                Deny = 'Denies the traffic.'
                Cidr = 'Address blocks, such as 140.82.112.0/20 or 2001:db8::/32. Use 0.0.0.0/0 and ::/0 for every address.'
                Port = 'Ports from 1 to 65535. Without it the rule covers every port.'
                Protocol = 'Tcp, Udp, Icmp or Any. Without it the rule covers every protocol.'
                HostName = 'Host names, resolved to addresses now. The policy keeps the name as a note, but the container is held to the addresses, so build the policy again when they change.'
                HostLoopback = 'With -Ingress, changes access to the loopback of the host instead of the ingress default.'
            }
            Examples = @(
                @{ Title = 'Allow HTTPS to one block'; Code = '$policy | Add-MxcNetworkRule -Egress -Allow -Cidr 140.82.112.0/20 -Protocol Tcp -Port 443'; Remarks = 'Everything else stays denied.' }
                @{ Title = 'Allow a block except a part of it'; Code = '$policy | Add-MxcNetworkRule -Egress -Allow -Cidr 10.0.0.0/8 |
    Add-MxcNetworkRule -Egress -Deny -Cidr 10.1.0.0/16'; Remarks = 'A deny beats an allow, whatever their order.' }
            )
            Links = 'New-MxcPolicy', 'Test-MxcPolicy'
        }
        'Set-MxcUiRule' = @{
            Synopsis = 'Changes the user-interface settings of a policy.'
            Description = 'Sets access to the user interface, the clipboard and input injection. Settings you do not name keep their value.', 'pwsh cannot start on Windows when the user interface is disabled.'
            Parameters = @{
                Clipboard = 'None, Read, Write or All.'
                AllowUi = 'Allows a user interface. Use -AllowUi:$false to disable it.'
                AllowInjection = 'Allows the container to send input to other windows. Use -AllowInjection:$false to disable it.'
            }
            Examples = @(
                @{ Title = 'Let a tool paste, but not copy'; Code = '$policy | Set-MxcUiRule -AllowUi -Clipboard Read'; Remarks = 'The container can read the clipboard but not change it.' }
            )
            Links = 'New-MxcPolicy', 'Get-MxcBackend'
        }
        'Set-MxcEnvironmentRule' = @{
            Synopsis = 'Chooses which environment variables enter the container.'
            Description = 'Sets wildcard patterns for the names of environment variables. A variable enters when a pattern in the allow list matches it and none in the deny list does. The default allows everything except names that contain TOKEN, SECRET, PASSWORD, KEY or CREDENTIAL.', 'Variables the backend cannot do without always enter: SYSTEMROOT and LOCALAPPDATA on Windows, PATH and HOME elsewhere. Deny patterns ignore case on every OS.'
            Parameters = @{
                Allow = 'Patterns that replace the allow list, which starts as *.'
                Deny = 'Patterns to add to the deny list.'
                Replace = 'The patterns of -Deny replace the deny list, including its defaults, instead of adding to it.'
            }
            Examples = @(
                @{ Title = 'Deny more names'; Code = '$policy | Set-MxcEnvironmentRule -Deny ''*_DSN'', ''CORP_*'''; Remarks = 'The default patterns stay in force.' }
                @{ Title = 'Pass only a few variables'; Code = '$policy | Set-MxcEnvironmentRule -Allow PATH, HOME, ''BUILD_*'''; Remarks = 'The deny list still applies, so BUILD_TOKEN does not enter.' }
            )
            Links = 'New-MxcPolicy'
        }
        'Set-MxcWslcConfig' = @{
            Synopsis = 'Sets the image, limits and ports of a WSL container policy.'
            Description = 'Changes the wslc section of a policy made with New-MxcPolicy -Containment Wslc. A policy for another kind of container is an error. Settings you do not name keep their value, and at least one must be named.',
                'A WSL container is a Linux container made from an image. MXC does not download an image while the policy denies outbound network access by default, which a new policy does. Store the image beforehand with "wxc-exec --setup-wslc --image <name>", or give an image file with -ImageTarPath.'
            Parameters = @{
                Image = 'The image to make the container from, such as alpine:3.20. MXC uses alpine:latest when the policy names none. New-MxcPolicy -ForPowerShell sets an image that has pwsh.'
                CpuCount = 'The number of processors the container gets, 1 or more.'
                MemoryMB = 'The memory the container gets, in megabytes, 1 or more.'
                PortMapping = 'TCP ports of this computer, on 127.0.0.1, and the ports in the container they lead to, as a hashtable: @{ 8080 = 80 } leads port 8080 here to port 80 there. The table replaces all earlier mappings, and an empty one removes them. The mappings count even though the policy denies other incoming connections.'
                Gpu = 'Asks for the GPU in the container. Use -Gpu:$false to take that back.'
                ImageTarPath = 'A tar file to load the image from. A relative path starts at the current location. The policy must not let the container write to it.'
                StoragePath = 'The folder that holds the stored images, instead of mxc-wslc-sessions in the temporary folder. A relative path starts at the current location. The policy must not let the container write to it.'
            }
            Examples = @(
                @{ Title = 'Choose an image and limits'; Code = '$web = New-MxcPolicy Web -Containment Wslc | Set-MxcWslcConfig -Image alpine:3.20 -CpuCount 2 -MemoryMB 512'; Remarks = 'The policy grants no files and no network yet. Add rules to it as to any other policy.' }
                @{ Title = 'Reach a server in the container'; Code = 'New-MxcPolicy Web -Containment Wslc | Set-MxcWslcConfig -PortMapping @{ 8080 = 80 }'; Remarks = 'Port 8080 on 127.0.0.1 of this computer leads to TCP port 80 in the container.' }
            )
            Links = 'New-MxcPolicy', 'Test-MxcPolicy', 'Get-MxcBackend'
        }
        'Set-MxcMicroVmConfig' = @{
            Synopsis = 'Sets the image and memory of a microVM policy.'
            Description = 'Changes the microvm section of a policy made with New-MxcPolicy -Containment MicroVm. A policy for another kind of container is an error. A setting you do not name keeps its value, and at least one must be named.',
                'A microVM is a Linux virtual machine made from an image, on Windows x64. MXC marks it experimental. It runs one command at a time, takes no standard input and holds no PowerShell session.'
            Parameters = @{
                Image = 'The image to make the microVM from, with its registry, such as mcr.microsoft.com/azurelinux/base/core:3.0, which is used when the policy names none. New-MxcPolicy -ForPowerShell sets an image that has pwsh.'
                MemoryMB = 'The memory the guest gets, in megabytes, 1 or more.'
            }
            Examples = @(
                @{ Title = 'Choose an image and memory'; Code = '$vm = New-MxcPolicy Build -Containment MicroVm | Set-MxcMicroVmConfig -Image mcr.microsoft.com/azurelinux/base/python:3.12 -MemoryMB 512'; Remarks = 'The policy grants no files and no network yet. Add rules to it as to any other policy.' }
            )
            Links = 'New-MxcPolicy', 'Invoke-MxcNative', 'Get-MxcBackend'
        }
        'Test-MxcPolicy' = @{
            Synopsis = 'Checks a policy and reports what a backend will not enforce.'
            Description = 'Returns one result for each backend. IsValid says whether the policy is well formed. Gaps lists each field the backend will not enforce, with the reason. IsEnforced is true when the policy is valid and has no gaps.', 'If the MXC executor is on this machine, it checks the policy too. MxcCheck says whether it did. Nothing in the policy is run.', 'Warnings lists risks that are not gaps. One is a policy file that the policy itself lets a container change: the next launch that reads the file may then grant more.'
            Parameters = @{
                Policy = 'A policy object, the name of a registered policy, or a path to an MXC JSON file.'
                Backend = 'The backends to check against, or All. The default is the one the policy would use on this machine.'
            }
            Examples = @(
                @{ Title = 'Check a policy for this machine'; Code = '$policy | Test-MxcPolicy'; Remarks = 'Read IsEnforced first, then Gaps and Error.' }
                @{ Title = 'List what each backend leaves open'; Code = 'Test-MxcPolicy BuildTools -Backend All | Select-Object -ExpandProperty Gaps'; Remarks = 'Each gap names the backend, the field and the reason.' }
            )
            Links = 'Get-MxcBackend', 'New-MxcPolicy'
        }
        'Merge-MxcPolicy' = @{
            Synopsis = 'Combines policies into one.'
            Description = 'Intersect, the default, keeps only what every policy grants. Union keeps what any of them grants. In both modes every deny stays, and a grant below a folder that another policy denies is dropped.', 'File paths in the result have their links resolved. Settings that have no safe combination cause an error that names the field.'
            Parameters = @{
                Policy = 'Two or more policies: objects, registered names or paths to MXC JSON files.'
                Mode = 'Intersect or Union.'
                Name = 'A name for the result. The default is the name of the first policy.'
            }
            Examples = @(
                @{ Title = 'Limit a policy by another'; Code = '$policy, ''BuildTools'' | Merge-MxcPolicy -Name Limited'; Remarks = 'The result grants only what both policies grant.' }
                @{ Title = 'Add the grants of two policies'; Code = 'Merge-MxcPolicy $policy, ./policies/Build.mxc.json -Mode Union'; Remarks = 'The denies of both policies stay in force.' }
            )
            Links = 'New-MxcPolicy', 'Test-MxcPolicy'
        }
        'Export-MxcPolicy' = @{
            Synopsis = 'Writes a policy to files.'
            Description = 'Writes two files. name.mxc.json is standard MXC JSON that any MXC tool can read. name.mxc.ps.json holds the settings only PowerShell uses, such as the environment filter and language modes. Keep the two together.'
            Parameters = @{
                Policy = 'A policy object, the name of a registered policy, or a path to an MXC JSON file.'
                Path = 'The file to write, or an existing folder. In a folder the file is named after the policy.'
                PassThru = 'Emits the two files.'
            }
            Examples = @(
                @{ Title = 'Export to a folder'; Code = '$policy | Export-MxcPolicy ./out -PassThru'; Remarks = 'Writes the two files into ./out, named after the policy.' }
            )
            Links = 'Import-MxcPolicy', 'Register-MxcPolicy'
        }
        'Import-MxcPolicy' = @{
            Synopsis = 'Reads a policy from an MXC JSON file.'
            Description = 'Reads the file and, when there is one, the PowerShell settings file next to it. Reading is strict: an unknown field, a repeated key or an unsupported version is an error that names the field.', 'A warning says when the policy lets a container change the file it is read from. Register the policy, or keep the file outside the folders it grants. A machine policy like that is refused (MxcPolicyRewritable).'
            Parameters = @{ Path = 'The MXC JSON files to read. Wildcards are allowed; they skip the PowerShell settings files.' }
            Examples = @(
                @{ Title = 'Import a policy'; Code = '$build = Import-MxcPolicy ./policies/Build.mxc.json'; Remarks = 'Also reads ./policies/Build.mxc.ps.json if it exists.' }
                @{ Title = 'Check every policy in a folder'; Code = 'Import-MxcPolicy ./policies/*.json | Test-MxcPolicy'; Remarks = 'Returns one result for each policy.' }
            )
            Links = 'Export-MxcPolicy', 'Test-MxcPolicy'
        }
        'Register-MxcPolicy' = @{
            Synopsis = 'Saves a policy under a name.'
            Description = 'Saves the policy in your store or the machine store, so that other cmdlets accept its name. Names ignore case and use letters, digits, dots, underscores and hyphens.', 'When both stores have the name, the machine policy is used.', 'A policy file that is a link, or lies in a linked folder, inside a store is refused (MxcPolicyLink), because a container might be able to change what the link leads to. The whole store folder may be a link.'
            Parameters = @{
                Policy = 'A policy object, the name of a registered policy, or a path to an MXC JSON file.'
                Name = 'The name to register. The default is the name of the policy.'
                Force = 'Replaces a policy of the same name, or registers your own policy although a machine policy of that name takes precedence.'
                PassThru = 'Emits the registered policy.'
            }
            Examples = @(
                @{ Title = 'Register a policy and use its name'; Code = '$policy | Register-MxcPolicy Compile
Test-MxcPolicy Compile'; Remarks = 'Any parameter that takes a policy also takes the name.' }
            )
            Links = 'Get-MxcPolicy', 'Unregister-MxcPolicy'
        }
        'Get-MxcPolicy' = @{
            Synopsis = 'Gets registered policies.'
            Description = 'Gets the policies in your store and the machine store. Each has a Scope and a Path property that say where it came from.'
            Parameters = @{ Name = 'Names to get. Wildcards are allowed. The default is every policy.'; Scope = 'Looks only in this store: CurrentUser or AllUsers. The default is both.' }
            Examples = @(
                @{ Title = 'List the registered policies'; Code = 'Get-MxcPolicy | Select-Object Name, Scope, Path'; Remarks = 'Machine policies come first.' }
                @{ Title = 'Change a registered policy'; Code = 'Get-MxcPolicy BuildTools | Add-MxcFileRule -Deny ./secrets | Register-MxcPolicy -Force'; Remarks = 'Reads the policy, adds a deny, and saves it under the same name.' }
            )
            Links = 'Register-MxcPolicy', 'Unregister-MxcPolicy'
        }
        'Unregister-MxcPolicy' = @{
            Synopsis = 'Removes a registered policy.'
            Description = 'Deletes the policy and its PowerShell settings from one store.'
            Parameters = @{ Name = 'Names of the policies to remove. Wildcards are not expanded.'; Scope = 'The store to remove from: CurrentUser, the default, or AllUsers.' }
            Examples = @(
                @{ Title = 'Remove a policy'; Code = 'Unregister-MxcPolicy BuildTools -Confirm:$false'; Remarks = 'Removes BuildTools from your own store.' }
            )
            Links = 'Register-MxcPolicy', 'Get-MxcPolicy'
        }
        'Update-MxcPolicy' = @{
            Synopsis = 'Turns recorded denials into rules.'
            Description = 'Adds the narrowest rule that would have allowed each denial, and emits the changed policy. Denials come from Invoke-MxcLearning. Filter them before you pipe them: the program that ran in the container chose what to touch.', 'It never overrides a deny in the policy. A denial that no rule can express exactly causes a warning and adds nothing.'
            Parameters = @{
                Policy = 'The policy to start from. It is not modified: the cmdlet emits a changed copy.'
                Denial = 'The denials to turn into rules.'
            }
            Examples = @(
                @{ Title = 'See which rules would be added'; Code = '$denials | Update-MxcPolicy $policy -WhatIf'; Remarks = 'Shows each proposed rule and changes nothing.' }
                @{ Title = 'Grant only file access'; Code = '$policy = $denials | Where-Object ResourceType -eq file | Update-MxcPolicy $policy'; Remarks = 'Network denials are left out, so the network stays closed.' }
            )
            Links = 'Invoke-MxcLearning', 'Add-MxcFileRule'
        }
        'Get-MxcBackend' = @{
            Synopsis = 'Lists the MXC backends on this machine and what each can enforce.'
            Description = 'Returns one object for each available backend, with a property for each kind of rule it can enforce. IsDefault marks the one that containment Process means here.', 'Without the MXC executor the cmdlet cannot probe the machine. It then warns, lists the default backend and leaves Available empty.'
            Parameters = @{ All = 'Includes backends this machine does not have.' }
            Examples = @(
                @{ Title = 'Compare every backend'; Code = 'Get-MxcBackend -All | Format-Table Name, Available, FileRules, NetworkRules, Ui, DenialCapture'; Remarks = 'Use Test-MxcPolicy to check one policy against a backend.' }
            )
            Links = 'Test-MxcPolicy', 'New-MxcPolicy'
        }
    }
}
