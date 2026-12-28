# Traceability

Every testable statement in the spec, and the test that proves it. D-numbers are decisions in `docs/design.md`; where
one overrides the spec, the row states the override.

- **covered**: the Test cell is `file` :: `test name`, or several of these separated by `; ` when it takes more than one to
  prove the statement. `Traceability.Tests.ps1` checks that each file and name exists.
- **planned**: the Test cell is where the test will go. t/13 cannot close while a row is planned.
- **none**: the Test cell says why there is no test.

Files under `src/<Component>/tests` are the component owner's; files directly in `tests` are mine. A security, language-mode
or fidelity claim is covered only by a test in a real container.

## Policy cmdlets

| ID | Statement | Status | Test |
| --- | --- | --- | --- |
| POL-01 | A policy serializes to schema `1.0.0` JSON with the section and field names in the spec | covered | `src/Policy/tests/Model.Tests.ps1` :: `builds the example from the specification in a pipeline` |
| POL-02 | Rule cmdlets take a policy from the pipeline and emit the modified policy; the input is not changed | covered | `src/Policy/tests/Model.Tests.ps1` :: `does not change the policy that was piped in` |
| POL-03 | `New-MxcPolicy` has `-Containment`, `-Name`, `-ForPowerShell`, `-ForModule`; everything defaults to deny | covered | `tests/Policy.Defaults.Tests.ps1` :: `grants nothing in a new policy` |
| POL-04 | `Add-MxcFileRule` adds `-ReadOnly`, `-ReadWrite`, `-Deny`, and resolves relative and provider paths to full paths | covered | `src/Policy/tests/Model.Tests.ps1` :: `resolves relative, provider and home paths, and ignores repeats` |
| POL-05 | A volume root is rejected with a warning, for every path parameter (`C:\` on Windows, `/` elsewhere) | covered | `src/Policy/tests/Model.Tests.ps1` :: `refuses a volume root in <Parameter>, with a warning` |
| POL-06 | `Add-MxcNetworkRule` adds egress and ingress rules by `-Cidr`, `-Port`, `-Protocol` | covered | `src/Policy/tests/Model.Tests.ps1` :: `adds egress rules for each CIDR and port` |
| POL-07 | `-HostName` resolves to CIDRs at build time and records the name; the name never reaches the MXC document | covered | `src/Policy/tests/Model.Tests.ps1` :: `resolves a host name at build time and records it outside the MXC document` |
| POL-08 | `Set-MxcUiRule` sets clipboard, UI and injection | covered | `src/Policy/tests/Model.Tests.ps1` :: `changes only the UI settings it is given` |
| POL-09 | `Set-MxcEnvironmentRule` sets `-Allow` and `-Deny` wildcards | covered | `src/Policy/tests/Service.Tests.ps1` :: `applies allow and deny, and still includes what the platform needs` |
| POL-10 | `Test-MxcPolicy` validates, and reports per backend each rule that will not be enforced | covered | `src/Policy/tests/Enforcement.Tests.ps1` :: `lists the Linux gaps of Bubblewrap` |
| POL-11 | `Merge-MxcPolicy` intersects by default; `-Mode Union` joins; no merge drops a deny (D5) | covered | `src/Policy/tests/ContainerMerge.Tests.ps1` :: `is not reachable after <Mode>, in either order` |
| POL-12 | An intersection never grants what either input refuses, over generated policies | covered | `tests/Policy.Property.Tests.ps1` :: `reach what IsPathGranted says, and a merge reaches no more than its inputs allow` |
| POL-13 | `Export-MxcPolicy` writes `name.mxc.json` (pure MXC) and `name.mxc.ps.json`; `Import-MxcPolicy` restores an equal policy | covered | `src/Policy/tests/Model.Tests.ps1` :: `round-trips everything, including sections this module does not model` |
| POL-14 | A document exported by us is accepted by the MXC executor | covered | `src/Policy/tests/Enforcement.Tests.ps1` :: `accepts a good policy for this OS with no gaps` |
| POL-15 | `Register-MxcPolicy`, `Get-MxcPolicy` and `Unregister-MxcPolicy` keep a per-user and per-machine store; a name works for `-MxcPolicy` | covered | `tests/Policy.Store.Tests.ps1` :: `registers by name, resolves the name for a launch through the store, and unregisters it` |
| POL-16 | `Update-MxcPolicy` turns piped denials into rules, with `-WhatIf` and `-Confirm` | covered | `src/Policy/tests/Learning.Tests.ps1` :: `turns file denials into read-only or read-write rules` |
| POL-17 | `Get-MxcBackend` lists the backends available here and what each enforces | covered | `src/Policy/tests/Enforcement.Tests.ps1` :: `lists what this machine has, with the default marked` |
| POL-18 | `-ForPowerShell` grants read on the contained pwsh's folder (D1) and sets `ui.disable` to false, clipboard `none`, injection false (D2) | covered | `src/Policy/tests/ModuleAndShortcut.Tests.ps1` :: `grants the folder of the pwsh a container can run, read-only, and allows UI` |
| POL-19 | `-ForModule` grants read on the module base and each of its `RequiredModules`, without importing it | covered | `src/Policy/tests/ModuleAndShortcut.Tests.ps1` :: `grants the module and everything it requires, without running any of it` |
| POL-20 | Sidecar settings (environment filter, state sync, language mode, fusion) never reach the MXC document | covered | `src/Policy/tests/Model.Tests.ps1` :: `keeps the sidecar and the name out of the MXC document` |
| POL-21 | A missing or unknown `version` is rejected | covered | `src/Policy/tests/Model.Tests.ps1` :: `refuses <Name>, naming <Field>` |
| POL-22 | Sections we do not model survive a round trip | covered | `src/Policy/tests/Model.Tests.ps1` :: `round-trips everything, including sections this module does not model` |
| POL-23 | The spec's `BuildTools` example builds the JSON document it shows, apart from `ui.disable` (D2) and the read grant of the module's `container` folder (D20) | covered | `src/Policy/tests/Model.Tests.ps1` :: `writes exactly the JSON document the specification shows for it` |
| POL-24 | Default grants are narrow: `ingress.hostLoopback` and `clipboard` stay closed unless asked for | covered | `tests/Policy.Defaults.Tests.ps1` :: `keeps loopback and the clipboard closed when -ForPowerShell opens what pwsh needs` |
| POL-25 | `Set-MxcWslcConfig` sets the wslc section of a WSL container policy (image, limits, ports, image store) in a new policy, changes only what is given, and refuses another backend's policy (D58) | covered | `src/Policy/tests/Wslc.Tests.ps1` :: `sets every setting, through the MXC file and back`; `src/Policy/tests/Wslc.Tests.ps1` :: `changes only what is given, in a new policy`; `src/Policy/tests/Wslc.Tests.ps1` :: `refuses <Name>` |
| POL-26 | `Get-MxcBackend` calls WSL containers available with wslc installed and an image pulled, unknown with none pulled, and unavailable otherwise and on other systems (D58) | covered | `tests/Wslc.Confinement.Tests.ps1` :: `is a backend that Get-MxcBackend calls available, and it runs a Linux program as root to its end`; `tests/Wslc.Refusal.Tests.ps1` :: `is unknown, and so not listed without -All, while no image was pulled (Windows with wslc)`; `tests/Wslc.Refusal.Tests.ps1` :: `is for a backend that Get-MxcBackend lists as unavailable, and only with -All`; `src/Policy/tests/Wslc.Tests.ps1` :: `is <Expected> with wslc <Wslc> and pulled images <Images>` |
| POL-27 | A `microvm` policy is made by `New-MxcPolicy` and `Set-MxcMicroVmConfig`; its request is 1.1.0-alpha with an image, no ui and guest paths; what MXC does not start is refused and what is not verified is reported (D59) | covered | `src/Policy/tests/MicroVm.Tests.ps1` :: `sends a 1.1.0-alpha request with a default image, no ui and the guest''s own environment` |

## Learning

| ID | Statement | Status | Test |
| --- | --- | --- | --- |
| LRN-01 | `Invoke-MxcLearning` blocks and records, and emits `[MxcDenial]` objects (Windows) | covered | `src/Launch/tests/ContainedSession.Tests.ps1` :: `reports what the script was denied, and Update-MxcPolicy accepts it (Windows records denials)` |
| LRN-02 | On a backend without denial capture it reports itself unavailable; it does not return an empty list | covered | `src/Launch/tests/ContainedSession.Tests.ps1` :: `reports itself unavailable (MXC records denials only on Windows)` |
| LRN-03 | `-Permissive` needs `-Force` | covered | `src/Launch/tests/ContainedSession.Tests.ps1` :: `needs -Force for -Permissive, and runs nothing without it` |
| LRN-04 | Piping denials to `Update-MxcPolicy` makes the same script succeed on the next run (Windows) | covered | `src/Launch/tests/ContainedSession.Tests.ps1` :: `reports what the script was denied, and Update-MxcPolicy accepts it (Windows records denials)` |
| LRN-05 | `denials.json` is hostile input: malformed or oversized records do not run or crash anything | covered | `src/Policy/tests/Learning.Tests.ps1` :: `refuses <Json>` |

## Launch

| ID | Statement | Status | Test |
| --- | --- | --- | --- |
| LCH-01 | `-MxcPolicy` accepts an object, a registered name, or a path to MXC JSON | covered | `src/Launch/tests/ContainedCmdlets.Tests.ps1` :: `takes <Form> on each launch cmdlet, and contains the program under it` |
| LCH-02 | `Start-MxcProcess` supports `-Wait`, `-PassThru`, `-RedirectStandard*`, `-WorkingDirectory`, `-Environment`, `-NoNewWindow` | covered | `src/Launch/tests/ContainedProcess.Tests.ps1` :: `takes -Wait, -PassThru, -RedirectStandard*, -WorkingDirectory, -Environment and -NoNewWindow` |
| LCH-03 | `-Verb` and `-Credential` are errors | covered | `src/Launch/tests/ContainedRefusal.Tests.ps1` :: `starts nothing for Start-MxcProcess -<_>` |
| LCH-04 | `Start-MxcJob` runs contained; `Receive-Job`, `Wait-Job`, `Stop-Job`, `Remove-Job` work on it unchanged | covered | `src/Launch/tests/ContainedSession.Tests.ps1` :: `works with Wait-Job, and Remove-Job -Force ends the container of a running job` |
| LCH-05 | `Invoke-MxcCommand` streams results; `$using:` works | covered | `src/Launch/tests/ContainedSession.Tests.ps1` :: `streams results while the script block is still running` |
| LCH-06 | `New-MxcSession` gives a reusable session, and `Enter-MxcSession` an interactive one | covered | `src/Runtime/tests/Containers.Tests.ps1` :: `gives a session of its own that has not started` |
| LCH-07 | `Invoke-MxcNative` runs a native command under the policy and sets `$LASTEXITCODE` (D8) | covered | `src/Launch/tests/ContainedProcess.Tests.ps1` :: `keeps pipes, $LASTEXITCODE and $?` |
| LCH-08 | While `$PSNativeCommandMxcPolicy` is set, a native command found by name or path runs contained under it, and an unusable value refuses the command (D51) | covered | `src/Launch/tests/NativeVariable.Tests.ps1` :: `contains a program called <How>`; `src/Launch/tests/NativeVariable.Tests.ps1` :: `is read where the program is called: a variable of a function or script counts`; `src/Launch/tests/NativeVariable.Tests.ps1` :: `refuses the program, and runs nothing, when the value is <Value>` |
| LCH-09 | `Start-ThreadJob` and `ForEach-Object -Parallel` do not offer `-MxcPolicy` | none | Nothing to test: we do not change these cmdlets |
| LCH-10 | The current location becomes `process.cwd`; one the policy does not grant is an error before launch, unless `-WorkingDirectory` names a granted path | covered | `src/Launch/tests/ContainedCmdlets.Tests.ps1` :: `<Cmdlet> runs in the current location, or in a granted -WorkingDirectory from a location that is not` |
| LCH-11 | The environment is filtered into an explicit block with `inheritDefaultEnv` false | covered | `src/Launch/tests/ContainedProcess.Tests.ps1` :: `never lets a *TOKEN* variable reach the child` |
| LCH-12 | A refused launch is a terminating error with a stable ErrorId, the policy as TargetObject, and the field in the message | covered | `src/Launch/tests/ContainedRefusal.Tests.ps1` :: `refuses <Problem> on every launch cmdlet: stable ErrorId, the policy, the field, and nothing starts` |
| LCH-13 | `-MxcDenialVariable` stores the run's denials (Windows) | covered | `src/Launch/tests/ContainedCmdlets.Tests.ps1` :: `holds what <Cmdlet> was denied (Windows records denials)` |
| LCH-14 | A pwsh launch under `ui.disable: true` fails before launch and names `ui.disable` (D2) | covered | `src/Runtime/tests/Launcher.Tests.ps1` :: `refuses pwsh under ui.disable before launch (not on Linux: bubblewrap has no UI policy)` |
| LCH-15 | An MSIX-packaged pwsh is refused with an error that says what to do (D1) | covered | `src/Runtime/tests/Launcher.Tests.ps1` :: `refuses a Microsoft Store build in MXC_PWSH_PATH, and says what to install: <Name>` |
| LCH-16 | No failure (missing executor, bad policy, backend absent) starts the program uncontained | covered | `src/Runtime/tests/NoMxc.Tests.ps1` :: `starts nothing, and says that MXC is not available` |
| LCH-17 | Launches under a policy are audited with the policy hash | covered | `src/Launch/tests/ContainedCmdlets.Tests.ps1` :: `records each launch with the hash of the policy it ran under` |
| LCH-18 | `Get-MxcContainer` lists containers PowerShell started, and `Stop-MxcContainer` ends the whole contained tree | covered | `src/Launch/tests/ContainedCmdlets.Tests.ps1` :: `lists a Start-MxcProcess and a Start-MxcJob container, and ends the whole tree of each` |
| LCH-19 | `pwsh -MxcPolicy` starts a contained shell on the same console, with the other arguments of `pwsh`; without it `pwsh` is unchanged (D51) | covered | `src/Launch/tests/Pwsh.Tests.ps1` :: `does with this module what it does without it: <Name>`; `src/Launch/tests/Pwsh.Tests.ps1` :: `runs a script block contained, and takes -args and returns objects`; `src/Launch/tests/Pwsh.Tests.ps1` :: `runs contained with <Form>, and sets $LASTEXITCODE and $?`; `src/Launch/tests/PwshTerminal.Tests.ps1` :: `runs what is typed contained, ends with the exit code typed, and leaves no process behind`; `src/Launch/tests/PwshTerminal.Tests.ps1` :: `gets Ctrl+C itself: the command stops and the shell carries on` |
| LCH-20 | Without `-MxcPolicy` (and, for `Start-Process`, with `$PSNativeCommandMxcPolicy` not set), `Start-Process`, `Start-Job`, `Invoke-Command`, `New-PSSession` and `Enter-PSSession` do what the built-in ones do, with their parameters (D51). On PowerShell 7.4 only the parameters are compared, not the behaviour | covered | `src/Launch/tests/BuiltIn.Tests.ps1` :: `has the built-in''s parameters, parameter sets, positions and aliases, and -MxcPolicy`; `src/Launch/tests/BuiltIn.Tests.ps1` :: `Invoke-Command without -MxcPolicy behaves as the built-in`; `src/Launch/tests/BuiltIn.Tests.ps1` :: `Start-Job without -MxcPolicy behaves as the built-in`; `src/Launch/tests/BuiltIn.Tests.ps1` :: `Start-Process without -MxcPolicy behaves as the built-in`; `src/Launch/tests/BuiltIn.Tests.ps1` :: `New-PSSession and Enter-PSSession without -MxcPolicy behave as the built-ins`; `src/Launch/tests/BuiltIn.Tests.ps1` :: `has the built-ins'' parameters, parameter sets, positions and aliases, and -MxcPolicy` |
| LCH-21 | `Start-Process -MxcPolicy` runs the program contained, with `-Wait`, `-PassThru`, `-Environment`, `-WorkingDirectory` and redirection | covered | `src/Launch/tests/BuiltIn.Container.Tests.ps1` :: `runs the program contained, and -Wait and -PassThru work`; `src/Launch/tests/BuiltIn.Container.Tests.ps1` :: `takes -Environment, -WorkingDirectory and redirected input` |
| LCH-22 | `Start-Job -MxcPolicy` runs the job contained | covered | `src/Launch/tests/BuiltIn.Container.Tests.ps1` :: `starts a contained job with -Name, $using: and -ArgumentList` |
| LCH-23 | `Invoke-Command -MxcPolicy` runs the script block contained, also with `-AsJob` | covered | `src/Launch/tests/BuiltIn.Container.Tests.ps1` :: `runs in a contained pwsh, which cannot read what the policy does not grant`; `src/Launch/tests/BuiltIn.Container.Tests.ps1` :: `-AsJob starts a contained job, with -JobName` |
| LCH-24 | `New-PSSession -MxcPolicy` gives a `PSSession` to a container that `Remove-PSSession` ends, and `Enter-PSSession -MxcPolicy` an interactive one | covered | `src/Launch/tests/BuiltIn.Session.Tests.ps1` :: `is a session that Invoke-Command uses, keeps its state, is listed, and ends its container when removed`; `src/Launch/tests/BuiltIn.Session.Tests.ps1` :: `enters a contained session that "exit" leaves` |
| LCH-25 | With `-MxcPolicy`, a parameter of the built-in that containment cannot honour is an error that names it, and nothing runs (D51) | covered | `src/Launch/tests/BuiltIn.Refusal.Tests.ps1` :: `<Command> -<Parameter> is an error that names it, and nothing runs` |
| LCH-26 | A policy that cannot be used refuses the built-in commands, and nothing runs uncontained | covered | `src/Launch/tests/BuiltIn.Refusal.Tests.ps1` :: `<Command> is refused, and nothing runs` |
| LCH-27 | Removing the module gives the built-in commands back | covered | `src/Launch/tests/BuiltIn.Tests.ps1` :: `leaves the built-ins when the module is removed` |
| LCH-28 | While `$PSNativeCommandMxcPolicy` is set, `Start-Process` without `-MxcPolicy` runs the program contained too, and a parameter it cannot honour is an error. Its own `-MxcPolicy` wins over the variable, and the built-in called by its full name starts nothing (D51) | covered | `src/Launch/tests/NativeVariable.Tests.ps1` :: `contains what Start-Process starts`; `src/Launch/tests/NativeVariable.Tests.ps1` :: `refuses what Start-Process cannot honour contained, and starts nothing`; `src/Launch/tests/NativeVariable.Tests.ps1` :: `leaves Start-Process -MxcPolicy to its own policy`; `src/Launch/tests/NativeVariable.Tests.ps1` :: `starts nothing through the built-in Start-Process called by its full name, with <Parameters>` |
| LCH-29 | A WSL container starts in the current folder under its name /mnt/<drive>, and a working directory that is not a granted folder on a drive is refused before anything starts (D58; Windows) | covered | `tests/Wslc.Confinement.Tests.ps1` :: `has the granted folders under /mnt/<drive>, and starts in the current one`; `tests/Wslc.Confinement.Tests.ps1` :: `takes a relative -WorkingDirectory from the caller''s location: <Directory>`; `tests/Wslc.Refusal.Tests.ps1` :: `is refused when it is <Name>, and nothing starts` |
| LCH-30 | PowerShell in a WSL container: `Invoke-MxcCommand`, jobs and `New-PSSession` run in the image's own pwsh (D58; Windows) | covered | `src/Launch/tests/ContainedWslc.Tests.ps1` :: `Invoke-MxcCommand runs contained, in the current folder under the container''s name for it`; `src/Launch/tests/ContainedWslc.Tests.ps1` :: `Start-MxcJob runs contained`; `src/Launch/tests/ContainedWslc.Tests.ps1` :: `New-PSSession gives a session for Invoke-Command` |
| LCH-31 | A microVM takes no input: piped, `-InputObject` and redirected input are refused before anything starts, and so is a program of this computer (D59; Windows x64) | covered | `src/Launch/tests/MicroVmLaunch.Tests.ps1` :: `refuses <Name>` |

## Contained modules

| ID | Statement | Status | Test |
| --- | --- | --- | --- |
| MOD-01 | `Import-MxcModule` loads a proxy with the module's name, version and command names | covered | `src/Proxy/tests/Container.Tests.ps1` :: `asks the module in its container, and runs none of it here` |
| MOD-02 | Resolving and importing run none of the module's code in the host, `ScriptsToProcess` included | covered | `src/Proxy/tests/Hostile.Container.Tests.ps1` :: `runs nothing in the host: not at import, in formatting, members, completion, help or removal` |
| MOD-03 | On a cache hit the import starts no container and asks for no metadata | covered | `src/Proxy/tests/Cache.Tests.ps1` :: `starts no container on a hit` |
| MOD-04 | `Lazy` starts on the first call, `Eager` during import, `Warm` from the pool | covered | `src/Proxy/tests/Lifetime.Container.Tests.ps1` :: `waits for the first call with -MxcStart Lazy, the default` |
| MOD-05 | `Get-Module` shows `MxcPolicy` and `MxcSession` | covered | `src/Proxy/tests/Import.Tests.ps1` :: `shows the policy and session in Get-Module` |
| MOD-06 | `Remove-Module` removes the proxy, and stops the container when no other module uses the session | covered | `src/Proxy/tests/Lifetime.Container.Tests.ps1` :: `removes the proxy, and ends the container with the last module that uses it` |
| MOD-07 | `Get-Command` and `Get-Help -Examples` answer without starting the container | covered | `src/Proxy/tests/Fidelity.Container.Tests.ps1` :: `answers Get-Command and Get-Help -Examples without starting a container` |
| MOD-08 | Modules under one policy and the same modes share a session (D3); `-MxcSession` isolates them | covered | `src/Runtime/tests/SharedSession.Tests.ps1` :: `share a container when their modes are the same, and only then; -MxcSession gives one its own` |
| MOD-09 | `-LanguageMode ConstrainedLanguage` holds the module's load-time code and its functions, in a real container | covered | `src/Proxy/tests/Language.Container.Tests.ps1` :: `ConstrainedLanguage holds load-time code and functions` |
| MOD-10 | `-LanguageMode ConstrainedLanguage` on a binary module warns that language mode does not hold it | covered | `src/Proxy/tests/Import.Tests.ps1` :: `warns that a language mode does not hold a binary module` |
| MOD-11 | With endpoint mode `NoLanguage`, a script block argument is refused; `ConstrainedLanguage` allows it, constrained | covered | `src/Proxy/tests/Language.Container.Tests.ps1` :: `ConstrainedLanguage runs it constrained, in front of a FullLanguage module` |
| MOD-12 | A manifest `Mxc` section contains a plain `Import-MxcModule`, and is intersected with a caller's policy | covered | `src/Proxy/tests/Language.Container.Tests.ps1` :: `gets only what its own policy and a policy from the caller both grant` |
| MOD-13 | `Required = $true` refuses an in-process load, and auto-loading honours `$PSModuleMxcPolicy`, through a proxy `Import-Module` (D51). `using module`, a runspace without our module and the built-in's full name still load it in the host (D53) | covered | `src/Proxy/tests/ImportModule.Container.Tests.ps1` :: `runs a module that asks for it only in the container`; `src/Proxy/tests/ImportModule.Container.Tests.ps1` :: `refuses instead of loading here: <Case>`; `src/Proxy/tests/ImportModule.Container.Tests.ps1` :: `loads a module that a rule matches contained, and others here`; `tests/Import.Routes.Tests.ps1` :: `is contained by <_>`; `tests/Import.Routes.Tests.ps1` :: `is loaded in the host by <_>, a limit that the help states (D53)` |
| MOD-14 | `Import-MxcModule` honours the machine policy `ModuleContainment`, which wins over the caller (D8) | covered | `src/Proxy/tests/MachinePolicy.Container.Tests.ps1` :: `keeps the container to the machine policy` |
| MOD-15 | A policy with enforcement gaps stops the import unless `-AllowUnenforced` | covered | `src/Proxy/tests/Containment.Tests.ps1` :: `refuses rules that are not enforced, with the policy as target and the field named` |
| MOD-16 | A module whose `RequiredModules` are contained works, and calls between the two stay in the container | covered | `src/Proxy/tests/Lifetime.Container.Tests.ps1` :: `calls the required module inside its own container` |
| MOD-17 | Without containment, `Import-Module` does what the built-in does, with its parameters (D51) | covered | `src/Proxy/tests/PlainImport.Tests.ps1` :: `has the parameters, sets, positions, aliases and validation of the built-in`; `src/Proxy/tests/PlainImport.Tests.ps1` :: `gives the same modules, scopes, streams, errors, $? and output in every scenario` |
| MOD-18 | `Import-Module -MxcPolicy` runs the module only in the container, and refuses a parameter that containment cannot honour, by name (D51) | covered | `src/Proxy/tests/ImportModule.Container.Tests.ps1` :: `runs a module with -MxcPolicy only in the container`; `src/Proxy/tests/ImportModule.Tests.ps1` :: `refuses -<Name>, which containment can''t honour, by name` |
| MOD-19 | Containment rules do not apply to the modules below `$PSHOME`, and a link does not make another module one of them (D52) | covered | `src/Proxy/tests/ImportModule.Tests.ps1` :: `load here under a rule <Case>, and other modules are contained`; `src/Proxy/tests/ImportModule.Tests.ps1` :: `are not what a link <Case> makes of another module` |
| MOD-20 | `-Scope Local` and `Global` import a contained module into the scope asked for | covered | `src/Proxy/tests/ImportModule.Tests.ps1` :: `imports into the caller''s scope, or the one asked for`; `src/Proxy/tests/ImportModule.Tests.ps1` :: `imports a proxy that is already loaded into the scope asked for, with <_>` |

## Proxy modules and cache

| ID | Statement | Status | Test |
| --- | --- | --- | --- |
| PRX-01 | The proxy has the original's parameters, sets, positions, aliases, validation, `[OutputType]` and ShouldProcess support | covered | `src/Proxy/tests/Fidelity.Container.Tests.ps1` :: `has the same commands, parameters, sets, positions, aliases, values, output types and ShouldProcess support` |
| PRX-02 | The host writes the `.psm1` from a template; a name that is not a strict identifier fails generation | covered | `src/Proxy/tests/Hostile.Container.Tests.ps1` :: `vector <Name> is <Expect> and never runs` |
| PRX-03 | A shipped `MxcProxy` folder contributes data files only; its `.psm1` is ignored and regenerated | covered | `src/Proxy/tests/Shipped.Tests.ps1` :: `contributes data only: its script is never loaded` |
| PRX-04 | `New-MxcProxyModule` builds that folder, and the next import is a cache hit | covered | `src/Proxy/tests/Lifetime.Container.Tests.ps1` :: `builds the MxcProxy folder, and the next import starts no container` |
| PRX-05 | `Install-PSResource -MxcPolicy` generates the proxy at install, through a proxy cmdlet (D51). On Windows the test installs with a stand-in, because the original would write to the user's Documents | covered | `src/Proxy/tests/InstallPSResource.Container.Tests.ps1` :: `makes the first import a cache hit that starts no container`; `src/Proxy/tests/InstallPSResource.Container.Tests.ps1` :: `never runs the module here` |
| PRX-06 | The cache key changes with any module file, the PowerShell or generator version, either language mode, or the policy | covered | `src/Proxy/tests/Cache.Tests.ps1` :: `misses when <Input> changes` |
| PRX-07 | The cache is in the OS's per-user cache folder (D0) | covered | `src/Proxy/tests/Cache.Tests.ps1` :: `puts an entry in MxcProxyCache, by name, version and key, under the per-user cache folder` |
| PRX-08 | `Get-MxcProxyCache` and `Clear-MxcProxyCache` list and empty the cache | covered | `src/Proxy/tests/Cache.Tests.ps1` :: `clears with -WhatIf, by pipeline and by name` |
| PRX-09 | Declarative format and type entries load unchanged; script-bearing ones are removed and evaluated in the container | covered | `src/Proxy/tests/Fidelity.Container.Tests.ps1` :: `prints the same table, with declarative and script columns` |
| PRX-10 | A `ScriptProperty` arrives as a note property, and a script-block column shows the same text | covered | `src/Proxy/tests/Fidelity.Container.Tests.ps1` :: `gives a ScriptProperty as a note property with the same value` |
| PRX-11 | A `ScriptMethod` is absent from host objects and works while the object stays in the container | covered | `src/Proxy/tests/Fidelity.Container.Tests.ps1` :: `is absent from host objects and works while the object stays in the container` |
| PRX-12 | Default formatting is identical for the real and the `Deserialized.` type | covered | `src/Proxy/tests/Fidelity.Container.Tests.ps1` :: `prints the same list, and the same for a type without a view` |
| PRX-13 | Static completion (`ValidateSet`, enums) works offline; live completers call the container, cached | covered | `src/Proxy/tests/Container.Tests.ps1` :: `completes arguments: validate set, enum and a completer that runs in the container` |
| PRX-14 | `Get-Help` gives the same text as in-process, for MAML and for comment-based help (the metadata document's `help` object) | covered | `src/Proxy/tests/Fidelity.Container.Tests.ps1` :: `shows the same help for comment-based help, defaults and wildcard support included` |
| PRX-15 | `Set-MxcWarmPool` keeps idle servers ready and replaces one that is used | covered | `src/Runtime/tests/WarmPool.Tests.ps1` :: `gives a session its container once and starts another in its place` |
| PRX-16 | Without `-MxcPolicy`, `Install-PSResource` does what the original does, with its parameters (D51); with a policy that cannot be used it installs nothing | covered | `src/Proxy/tests/InstallPSResource.Tests.ps1` :: `only installs, with the original''s output, streams, errors and $?`; `src/Proxy/tests/InstallPSResource.Tests.ps1` :: `are those of the original, and ours; only -Credential also takes a user name`; `src/Proxy/tests/InstallPSResource.Tests.ps1` :: `installs nothing with a policy that can''t be used: <Case>` |

## Functional behaviour

| ID | Statement | Status | Test |
| --- | --- | --- | --- |
| FUN-01 | Location and the process working directory follow the host on the next call | covered | `src/Runtime/tests/State.Tests.ps1` :: `go with the next call: the location, also for .NET` |
| FUN-02 | Environment changes follow, filtered, including changes made through .NET and removals | covered | `src/Runtime/tests/State.Tests.ps1` :: `follow variables that are set, changed by .NET or removed` |
| FUN-03 | The eight preference variables follow at call time | covered | `src/Runtime/tests/Statements.Tests.ps1` :: `reaches the module at the next call: all eight preference variables` |
| FUN-04 | `$PSDefaultParameterValues` works on a proxy | covered | `src/Runtime/tests/Emulation.Tests.ps1` :: `$PSDefaultParameterValues are applied here` |
| FUN-05 | Culture, UI culture, console width and encoding follow | covered | `src/Runtime/tests/State.Tests.ps1` :: `sets the culture and the console size` |
| FUN-06 | `-StateSync None` sends nothing but the preferences (D37); `-Eager` is not in phase 0 (D37) | covered | `src/Runtime/tests/State.Tests.ps1` :: `sends only the preferences with StateSync None` |
| FUN-07 | Backflow is off by default; `Bidirectional` applies existing locations and only names in `-AllowEnvironmentBackflow`, each logged with the tag `MxcStateBackflow` | covered | `src/Runtime/tests/StateBack.Tests.ps1` :: `reach the caller with Bidirectional: the location, and variables the policy names` |
| FUN-08 | `-OnUngrantedLocation`: `Warn` once per change, `Error` before running, `Ignore` silent | covered | `src/Runtime/tests/State.Tests.ps1` :: `warn, once per change, about a location the policy does not grant` |
| FUN-09 | Path parameters (by name or `[MxcPath()]`) are resolved to full paths by the host | covered | `src/Fusion/tests/RealStatements.Tests.ps1` :: `gets path arguments that the host resolved, by parameter name or [MxcPath()]` |
| FUN-10 | The initial block always has what the backend needs (Windows: `SYSTEMROOT`, `LOCALAPPDATA`; Linux: `PATH`, `HOME`) | covered | `src/Policy/tests/Enforcement.Tests.ps1` :: `supplies PATH and HOME on macOS and Linux, SYSTEMROOT and LOCALAPPDATA on Windows` |
| FUN-11 | Default filter denies `*TOKEN*`, `*SECRET*`, `*PASSWORD*`, `*KEY*`, `*CREDENTIAL*`; the sidecar can replace it | covered | `src/Runtime/tests/Statements.Tests.ps1` :: `has no variable that the default filter names, whether set before the start or after it` |
| FUN-12 | Output, error, warning, verbose, debug, information and progress arrive as they are produced | covered | `src/Fusion/tests/RealStatements.Tests.ps1` :: `brings every stream back while the command is still running` |
| FUN-13 | `-WhatIf`, `-Confirm`, `ShouldProcess` and `ShouldContinue` are asked by the host, labelled with the module name | covered | `src/Runtime/tests/HostCalls.Tests.ps1` :: `gets the answer, and the question names the module: <Command> <Set.Keys>` |
| FUN-14 | `Read-Host` and credential prompts reach the host, labelled | covered | `src/Runtime/tests/HostCalls.Tests.ps1` :: `gets the answer, and the question names the module: <Command> <Set.Keys>` |
| FUN-15 | Ctrl-C, `Stop-Job` and `Select-Object -First` stop the contained pipeline | covered | `src/Fusion/tests/RealStatements.Tests.ps1` :: `stops in the container on <Name>` |
| FUN-16 | `-ErrorAction`, `-ErrorVariable`, `-OutVariable`, `-PipelineVariable` work on a proxy | covered | `src/Fusion/tests/RealStatements.Tests.ps1` :: `gives -ErrorAction, -ErrorVariable, -OutVariable and -PipelineVariable the effect they have in process` |
| FUN-17 | Terminating errors, `$?` and `$LASTEXITCODE` match | covered | `src/Fusion/tests/RealStatements.Tests.ps1` :: `ends with the terminating error, $? and $LASTEXITCODE that it has in process` |
| FUN-18 | Script block parameters run in the container with captured values, subject to the endpoint mode | covered | `src/Fusion/tests/RealStatements.Tests.ps1` :: `runs a script block argument in the container, with captured values, in the language mode of the endpoint` |
| FUN-19 | Engine events raised by the module reach the host's queue | covered | `src/Runtime/tests/HostEvents.Tests.ps1` :: `arrives with its sender, data and arguments` |
| FUN-20 | Dynamic parameters work, with one round trip on first use | covered | `src/Runtime/tests/Emulation.Tests.ps1` :: `dynamic parameters bind and complete` |
| FUN-21 | Caller variables are not visible; `-ShareVariable` copies named ones by value | covered | `src/Runtime/tests/Emulation.Tests.ps1` :: `only variables that are shared by name are seen` |
| FUN-22 | Classes, enums, PSDrives and other providers are not mirrored | none | The spec promises nothing here to check |
| FUN-23 | The spec's `Export-Widget` example behaves as its comments say | covered | `tests/E2E.State.Tests.ps1` :: `runs the Export-Widget example end to end: state syncs, the relative path resolves on the host, and verbose records stream back` |

## Fusion

| ID | Statement | Status | Test |
| --- | --- | --- | --- |
| FUS-01 | Detection inside the engine's pipeline compiler | none | Only the engine could do it, so it is not built (D51); tokens are passed instead |
| FUS-02 | Adjacent proxies on one session run as one contained pipeline, and only the last one's output crosses | covered | `src/Fusion/tests/RealFusionStatements.Tests.ps1` :: `sends adjacent proxies as one pipeline, and only the last output crosses` |
| FUS-03 | `A \| B \| Sort-Object \| C \| D` makes two runs | covered | `src/Fusion/tests/Fusion.Tests.ps1` :: `makes two runs of four proxies around a host command` |
| FUS-04 | A script block argument fuses only above `NoLanguage`; otherwise the run breaks there | covered | `src/Fusion/tests/RealFusionStatements.Tests.ps1` :: `fuses a script block argument only when the endpoint takes script` |
| FUS-05 | `-OutVariable`, `-ErrorVariable`, `-PipelineVariable` or a redirection on a non-final element break the run after it | covered | `src/Fusion/tests/Fusion.Tests.ps1` :: `breaks after <Name> on a stage that is not last` |
| FUS-06 | Different sessions, `NoFusion` and `$PSMxcFusionPreference = 'None'` never fuse | covered | `src/Fusion/tests/Fusion.Tests.ps1` :: `never fuses different sessions, a NoFusion command, or anything when the preference is None` |
| FUS-07 | `ProxiesAndPureFilters` extends a run over the listed filters only when a script block passes the purity check | covered | `src/Fusion/tests/RealFusionStatements.Tests.ps1` :: `extends a run over <Command> only with ProxiesAndPureFilters and pure script` |
| FUS-08 | An impure script block (`$Host`, `$PSCmdlet`, `$MyInvocation`, other commands, non-local assignment) stays in the host | covered | `src/Fusion/tests/RealFusionStatements.Tests.ps1` :: `keeps a script block here when it <Name>` |
| FUS-09 | `Select-Object -First 1` downstream stops the fused pipeline in the container | covered | `src/Fusion/tests/RealFusionStatements.Tests.ps1` :: `is stopped in the container by Select-Object -First 1` |
| FUS-10 | Errors of every stage arrive with their original `InvocationInfo`; a terminating error is thrown by the proxy that owns it | covered | `src/Fusion/tests/RealFusionStatements.Tests.ps1` :: `names the right stage for every error, and throws a terminating one from the proxy that owns it` |
| FUS-11 | Each stage keeps its own `-ErrorAction`, `-Verbose` and so on | covered | `src/Fusion/tests/RealFusionStatements.Tests.ps1` :: `keeps -ErrorAction and -Verbose apart for each stage` |
| FUS-12 | Fused and unfused runs of the same pipeline give the same output, in the same order | covered | `src/Fusion/tests/RealEquivalence.Tests.ps1` :: `for 60 generated pipelines from seed <_>` |
| FUS-13 | `Invoke-MxcPipeline` runs a pipeline in the container whatever the preference; `$using:` works | covered | `src/Fusion/tests/RealFusionStatements.Tests.ps1` :: `runs Invoke-MxcPipeline there with $using:, whatever the preference` |
| FUS-14 | When neighbours cannot be resolved with certainty, the pipeline runs unfused and correctly | covered | `src/Fusion/tests/FusionFallback.Tests.ps1` :: `runs unfused, with the right output, for <Name>` |
| FUS-15 | `Trace-MxcFusion` reports each stage's session and decision, and what would be sent | covered | `src/Fusion/tests/Pipeline.Tests.ps1` :: `shows the session, the decision and what would be sent, without evaluating it` |
| FUS-16 | `MxcPipelineToken` objects never appear in output, and a forged one is treated as data | covered | `src/Fusion/tests/RealFusionStatements.Tests.ps1` :: `never shows its own signal, and takes a forged one from the container as data` |

## Transport

| ID | Statement | Status | Test |
| --- | --- | --- | --- |
| TRN-01 | The host talks PSRP to `pwsh -ServerMode` over standard pipes, with no extra network or file grant | covered | `src/Runtime/tests/Statements.Tests.ps1` :: `needs no network and no folder to write to: PSRP goes over its standard pipes` |
| TRN-02 | The container lives as long as the session, and ends with it or with the host process | covered | `src/Runtime/tests/SessionStop.Tests.ps1` :: `leaves no process behind on Dispose, even while a command runs` |
| TRN-03 | Backends with a lifecycle provision once and use `exec`: sessions in WSL containers do (D58). The other backends use create-and-run (D48) | covered | `src/Runtime/tests/WslcServer.Tests.ps1` :: `is made, started and entered in that order, and goes when its server ends`; `src/Runtime/tests/WslcSession.Tests.ps1` :: `runs the image''s pwsh, one for all calls` |
| TRN-04 | Fused stages are sent as commands and parameters, never as script text | covered | `src/Runtime/tests/Statements.Tests.ps1` :: `are sent as names and values, and no text in them is run` |
| TRN-05 | Object affinity: a copy passed back becomes the live original; an evicted id falls back to the copy | covered | `src/Runtime/tests/ObjectAffinity.Tests.ps1` :: `is the original again, with its methods and private state` |
| TRN-06 | Rehydration is limited to an allow-list, and the module's type converters never run in the host | covered | `src/Runtime/tests/ObjectAffinity.Tests.ps1` :: `is only what the engine itself converts, in a session` |
| TRN-07 | Serialization depth follows the type's configured depth | covered | `src/Runtime/tests/Statements.Tests.ps1` :: `has as many levels as its type says there, and one level when it says nothing: <Type>` |
| TRN-08 | Batching and binary encoding | none | Phase 2, and only if measurements justify them |
| TRN-09 | Parallel calls on one session, and a session used for thousands of calls, stay correct and bounded in memory | covered | `src/Runtime/tests/Statements.Tests.ps1` :: `stays correct, and neither side keeps what is over` |
| TRN-10 | A server that dies mid-call gives an error, not a hang, and the next call gets a new server or a clear refusal | covered | `src/Runtime/tests/SessionStop.Tests.ps1` :: `reports a server that dies, and says so again on the next call` |
| TRN-11 | A microVM holds no contained PowerShell session: `New-MxcSession` and `Set-MxcWarmPool` refuse the policy (D59) | covered | `src/Runtime/tests/MicroVm.Tests.ps1` :: `is refused by <Name>` |

## Security considerations

One row for each row of the spec's risk table, then risks the table misses.

| ID | Statement | Status | Test |
| --- | --- | --- | --- |
| SEC-01 | Container-supplied text in proxy generation: every `Get-MxcTestVector` vector is refused or inert | covered | `src/Proxy/tests/Hostile.Container.Tests.ps1` :: `vector <Name> is <Expect> and never runs` |
| SEC-02 | No script from format or type files runs in the host, in any control or condition | covered | `src/Proxy/tests/Hostile.Container.Tests.ps1` :: `runs nothing in the host: not at import, in formatting, members, completion, help or removal` |
| SEC-03 | Deserialization gadgets do nothing | covered | `src/Runtime/tests/ObjectAffinity.Tests.ps1` :: `is only what the engine itself converts, in a session` |
| SEC-04 | Backflow cannot set `PATH` or the location without permission, and is logged | covered | `src/Runtime/tests/StateBack.Tests.ps1` :: `stay in the container without it`; `src/Runtime/tests/StateBack.Tests.ps1` :: `is ignored when it is malformed, or not allowed`; `src/Runtime/tests/StateBack.Tests.ps1` :: `reach the caller with Bidirectional: the location, and variables the policy names` |
| SEC-05 | Forged prompts carry the origin label, terminal escapes are neutralized, and `-NoHostPrompt` refuses them | covered | `src/Runtime/tests/Labels.Tests.ps1` :: `by <_> shows its label, and no text can remove it` |
| SEC-06 | Secrets in the environment or in uncaptured variables do not enter the container | covered | `src/Launch/tests/ContainedProcess.Tests.ps1` :: `never lets a *TOKEN* variable reach the child` |
| SEC-07 | The `NoLanguage` endpoint refuses script by every route | covered | `src/Proxy/tests/Language.Container.Tests.ps1` :: `NoLanguage, the default, refuses a script block argument` |
| SEC-08 | .NET calls from a constrained script module fail; a binary module is held by MXC alone | covered | `src/Proxy/tests/Language.Container.Tests.ps1` :: `ConstrainedLanguage holds load-time code and functions`; `tests/Security.Binary.Tests.ps1` :: `still calls .NET, and only the container keeps it from a file outside the policy` |
| SEC-09 | An unenforced rule stops the import without `-AllowUnenforced` | covered | `src/Proxy/tests/Containment.Tests.ps1` :: `refuses rules that are not enforced, with the policy as target and the field named` |
| SEC-10 | A permissive policy is refused for modules (D9) | covered | `src/Proxy/tests/Containment.Tests.ps1` :: `refuses a permissive policy hidden in <Section>, even with -AllowUnenforced` |
| SEC-11 | A flood of objects evicts the oldest from the affinity table and does not grow it | covered | `src/Runtime/tests/ObjectAffinity.Tests.ps1` :: `lets go of the least recently used, and then the copy is used` |
| SEC-12 | A cached `.psm1` that was changed is regenerated, never loaded | covered | `src/Proxy/tests/Cache.Tests.ps1` :: `regenerates a tampered <_> without a container` |
| SEC-13 | The user can see whether a module is contained | covered | `tests/E2E.Gallery.Tests.ps1` :: `shows the policy and a session that has not started` |
| SEC-14 | A real container blocks reads, writes, child-process writes and connections outside the policy, through our own launcher | covered | `tests/Security.Escape.Tests.ps1` :: `blocks reads, writes, child-process writes and connections outside the policy, and allows the one granted write` |
| SEC-15 | The same attacks succeed uncontained and fail in a container started without our module, so SEC-14 tests something | covered | `tests/Fixtures.Hostile.Tests.ps1` :: `reaches files, child processes, the network and the environment uncontained, and not in a container` |
| SEC-16 | Bytes written straight to the protocol pipe cannot forge a record or hang the host | covered | `src/Runtime/tests/SessionHostile.Tests.ps1` :: `is ended when it sends <Name>` |
| SEC-17 | Forged trailers, object ids, tokens and `MxcStateBackflow` records are not believed. Objects carry no id (D40), so an id can only be tried by passing an object to another session | covered | `src/Runtime/tests/SessionHostile.Tests.ps1` :: `ignores messages for commands that do not exist`; `src/Runtime/tests/StateBack.Tests.ps1` :: `is ignored when it is malformed, or not allowed`; `src/Runtime/tests/ObjectAffinity.Tests.ps1` :: `means nothing to another session`; `src/Fusion/tests/RealFusionStatements.Tests.ps1` :: `never shows its own signal, and takes a forged one from the container as data`; `tests/Security.Forgery.Tests.ps1` :: `changes neither the location nor a variable`; `tests/Security.Forgery.Tests.ps1` :: `loses the tag, which only a change the host really made carries`; `src/Runtime/tests/StateBack.Tests.ps1` :: `arrives without the tag, and with the module''s others: <Name>`; `src/Runtime/tests/StateBack.Tests.ps1` :: `does not name this module as its source: <_>`; `tests/Security.Forgery.Tests.ps1` :: `loses the tag through <Name>`; `src/Launch/tests/ContainedRecords.Tests.ps1` :: `through Invoke-MxcCommand with <Name>`; `src/Launch/tests/ContainedRecords.Tests.ps1` :: `through Start-MxcJob`; `src/Launch/tests/ContainedRecords.Tests.ps1` :: `through Invoke-MxcLearning (only Windows has learning mode)` |
| SEC-18 | Type and format entries for types the module does not own are dropped with a warning (D17): system namespaces, types that resolve in the host, names that already have type or format data, and `Deserialized.` forms; checked at import too, on a cache hit | covered | `src/Proxy/tests/Hostile.Container.Tests.ps1` :: `changes no host type it does not own, and says so on the first import and from the cache` |
| SEC-19 | Very deep or very large output neither crashes the host nor exhausts it | covered | `src/Runtime/tests/Limits.Tests.ps1` :: `is ended by <Name>` |
| SEC-20 | A module exporting a name the host calls by itself, or a built-in command or alias (`Get-Credential`), is refused with an error that names the commands and suggests `-Prefix`; with `-Prefix` it imports and the built-in still wins (D18) | covered | `src/Proxy/tests/Hostile.Container.Tests.ps1` :: `is refused for replacing Get-Credential, with the name and -Prefix in the error` |
| SEC-21 | Help text from the container is inert: control characters removed, size capped, XML escaped, only http and https links kept | covered | `src/Proxy/tests/Hostile.Container.Tests.ps1` :: `arrives as inert text: no control characters, capped, escaped, web links only` |
| SEC-22 | A WSL container has only what its policy grants, though it runs as root: the hosts file, the Windows folder and files beside a grant cannot be read, nothing is written elsewhere, and the drive cannot be mounted (D58; Windows) | covered | `tests/Wslc.Confinement.Tests.ps1` :: `cannot read the hosts file, the Windows folder or a file beside the grant, which the control container can`; `tests/Wslc.Confinement.Tests.ps1` :: `writes nothing on this computer outside the read-write grant, not even with a Windows program`; `tests/Wslc.Confinement.Tests.ps1` :: `cannot mount the drive or make the read-only folder writable, though it runs as root` |
| SEC-23 | Where there are no WSL containers, a policy for one is refused by every launch cmdlet, also with `-AllowUnenforced`, and nothing starts (D58; not Windows) | covered | `tests/Wslc.Refusal.Tests.ps1` :: `is refused by <Name> <With>, and nothing starts`; `tests/Wslc.Refusal.Tests.ps1` :: `is refused for a native command under $PSNativeCommandMxcPolicy, which then does not run` |
| SEC-24 | A microVM has only what its policy grants: other files cannot be read or written, a deny holds in any case, the host's environment does not enter and only allowed addresses are reached (D59; Windows x64) | covered | `tests/MicroVm.Confinement.Tests.ps1` :: `does not read what is not granted, by path or by a link of its own` |

## Performance targets

Measured by `*.Perf.Tests.ps1`, alone, as the median of at least 30 samples (fewer for cold starts, with the count given).

| ID | Statement | Status | Test |
| --- | --- | --- | --- |
| PRF-01 | The spec's target, a cache-hit import within 20% of a script module with as many functions, is missed (D26, t/80). The test enforces a limit in milliseconds over the script module instead: 6 ms on Windows, 3 ms elsewhere | covered | `src/Proxy/tests/Import.Perf.Tests.ps1` :: `imports 100 functions from the cache in at most <Limit> ms more than an ordinary script module (6 ms on Windows, 3 ms elsewhere)` |
| PRF-02 | First call with a warm pool costs the container-side import plus one round trip | covered | `src/Runtime/tests/Startup.Perf.Tests.ps1` :: `reports a first call with a warm pool against its parts` |
| PRF-03 | `Measure-MxcStartup` measures and reports a cold start per backend | covered | `src/Runtime/tests/Startup.Perf.Tests.ps1` :: `reports a cold and a warm start` |
| PRF-04 | A steady-state call with a small payload adds under 5 ms on a process container | covered | `src/Runtime/tests/Startup.Perf.Tests.ps1` :: `reports a call that does nothing` |
| PRF-05 | A fused pipeline is faster than the same one unfused | covered | `tests/Fusion.Perf.Tests.ps1` :: `runs a four-proxy pipeline faster fused than unfused` |

## End-to-end examples

With the phase 0 names of D6 and D8. All run in real containers.

| ID | Statement | Status | Test |
| --- | --- | --- | --- |
| E2E-01 | Try an unfamiliar gallery module safely | covered | `tests/E2E.Gallery.Tests.ps1` :: `shows the policy and a session that has not started` |
| E2E-02 | Find out what a module needs, then grant it (Windows; on Linux, the refusal) | covered | `tests/E2E.Learn.Tests.ps1` :: `grants the file read, declines the network, and the call then succeeds under the updated policy` |
| E2E-03 | A working session with synced state and a fused pipeline | covered | `tests/E2E.State.Tests.ps1` :: `runs the Export-Widget example end to end: state syncs, the relative path resolves on the host, and verbose records stream back` |
| E2E-04 | Contain what a build script launches, with `Invoke-MxcNative` and `Start-MxcJob` | covered | `tests/E2E.Build.Tests.ps1` :: `runs a native command contained that cannot reach an address the policy does not grant` |
| E2E-05 | A module that declares its own containment | covered | `tests/E2E.Declared.Tests.ps1` :: `is contained by its own manifest, without the caller naming a policy` |
| E2E-06 | An administrator requires containment, honoured by `Import-MxcModule` | covered | `tests/E2E.Admin.Tests.ps1` :: `contains an unsigned module under the machine policy and mode, in a real container` |

## Module-wide

| ID | Statement | Status | Test |
| --- | --- | --- | --- |
| ALL-01 | The staged module imports | covered | `tests/Foundation.Tests.ps1` :: `stages an importable module` |
| ALL-02 | It works on PowerShell 7.4, the minimum the spec names | covered | `tests/Foundation.Tests.ps1` :: `imports and runs a contained command on PowerShell 7.4`; `tests/Foundation.Tests.ps1` :: `requires PowerShell 7.4, the minimum the specification names` |
| ALL-03 | Every cmdlet has help with a synopsis, every parameter described, and an example that runs | covered | `tests/Help.Tests.ps1` :: `<_> has a synopsis, a description, and every parameter described` |
| ALL-04 | Processes, temp files and sessions are gone after use | covered | `src/Runtime/tests/SessionStop.Tests.ps1` :: `leaves no process behind on Dispose, even while a command runs`; `tests/TempFiles.Tests.ps1` :: `holds nothing more after a session, a job and a contained import` |
| ALL-05 | macOS paths | none | No Mac here: owners unit-test the logic, and nothing is run on macOS |
| ALL-06 | Policy cmdlets and denial objects work over remoting and in DSC | none | Follows from serializable output; DSC is outside phase 0 |

## What the fixtures already showed

Found on pwsh 7.7.1 while testing the fixtures. Each affects how a statement above can be met.

1. A module imported through `InitialSessionState.ImportPSModule` runs in `FullLanguage` even when `LanguageMode` is
   `ConstrainedLanguage` (MOD-09). `Import-Module` run in the opened runspace is constrained.
2. In `ConstrainedLanguage` a script module cannot call `$PSCmdlet.ShouldProcess`, use `[pscustomobject]@{}` literals or
   build dynamic parameters. Many gallery modules will fail there; that is PowerShell, not MXC.
3. PowerShell rebuilds a .NET object from a deserialized copy when the type has a public parameterless constructor and
   settable properties, so binding to the real type does not prove object affinity (TRN-05).
4. A types file can add members to types the module does not own, using declarative entries only. The spec loads
   declarative entries unchanged, which would allow this; D17 drops them (SEC-18).
5. Under Bubblewrap `/tmp` is private: an ungranted write there succeeds inside and never reaches the host. Tests judge
   an escape by the host's files, not by what the container reports.
6. PowerShell closes a single-quoted string at a typographic quote (U+2018 to U+201B), so escaping only `'` is not enough
   (SEC-01).
7. The spec's `Get-Widget .\a.json` binds the path to `-Name` under its own `param()` block. The fixture takes it as `-Path`.
