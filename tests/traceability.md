# Traceability

Every testable statement in the spec, and the test that proves it. D-numbers are decisions in `docs/design.md`; where
one overrides the spec, the row states the override.

- **covered**: the Test cell is `file` :: `test name`, and `Traceability.Tests.ps1` checks that both exist.
- **planned**: the Test cell is where the test will go. t/13 cannot close while a row is planned.
- **none**: the Test cell says why there is no test.

Files under `src/<Component>/tests` are the component owner's; files directly in `tests` are mine. A security, language-mode
or fidelity claim is covered only by a test in a real container. "Phase 1" means engine work, tracked in t/14.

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
| POL-15 | `Register-MxcPolicy`, `Get-MxcPolicy` and `Unregister-MxcPolicy` keep a per-user and per-machine store; a name works for `-MxcPolicy` | planned | `src/Policy/tests` |
| POL-16 | `Update-MxcPolicy` turns piped denials into rules, with `-WhatIf` and `-Confirm` | covered | `src/Policy/tests/Learning.Tests.ps1` :: `turns file denials into read-only or read-write rules` |
| POL-17 | `Get-MxcBackend` lists the backends available here and what each enforces | covered | `src/Policy/tests/Enforcement.Tests.ps1` :: `lists what this machine has, with the default marked` |
| POL-18 | `-ForPowerShell` grants read on the contained pwsh's folder (D1) and sets `ui.disable` to false, clipboard `none`, injection false (D2) | covered | `src/Policy/tests/ModuleAndShortcut.Tests.ps1` :: `grants the folder of the pwsh a container can run, read-only, and allows UI` |
| POL-19 | `-ForModule` grants read on the module base and each of its `RequiredModules`, without importing it | planned | `tests/Example1.Tests.ps1` |
| POL-20 | Sidecar settings (environment filter, state sync, language mode, fusion) never reach the MXC document | covered | `src/Policy/tests/Model.Tests.ps1` :: `keeps the sidecar and the name out of the MXC document` |
| POL-21 | A missing or unknown `version` is rejected | covered | `src/Policy/tests/Model.Tests.ps1` :: `refuses <Name>, naming <Field>` |
| POL-22 | Sections we do not model survive a round trip | covered | `src/Policy/tests/Model.Tests.ps1` :: `round-trips everything, including sections this module does not model` |
| POL-23 | The spec's `BuildTools` example builds the JSON document it shows, apart from `ui.disable` (D2) | planned | `tests/Example4.Tests.ps1` |
| POL-24 | Default grants are narrow: `ingress.hostLoopback` and `clipboard` stay closed unless asked for | covered | `tests/Policy.Defaults.Tests.ps1` :: `keeps loopback and the clipboard closed when -ForPowerShell opens what pwsh needs` |

## Learning

| ID | Statement | Status | Test |
| --- | --- | --- | --- |
| LRN-01 | `Invoke-MxcLearning` blocks and records, and emits `[MxcDenial]` objects (Windows) | planned | `tests/Example2.Tests.ps1` |
| LRN-02 | On a backend without denial capture it reports itself unavailable; it does not return an empty list | planned | `src/Launch/tests` |
| LRN-03 | `-Permissive` needs `-Force` | planned | `src/Launch/tests` |
| LRN-04 | Piping denials to `Update-MxcPolicy` makes the same script succeed on the next run (Windows) | planned | `tests/Example2.Tests.ps1` |
| LRN-05 | `denials.json` is hostile input: malformed or oversized records do not run or crash anything | planned | `src/Policy/tests` |

## Launch

| ID | Statement | Status | Test |
| --- | --- | --- | --- |
| LCH-01 | `-MxcPolicy` accepts an object, a registered name, or a path to MXC JSON | planned | `src/Launch/tests` |
| LCH-02 | `Start-MxcProcess` supports `-Wait`, `-PassThru`, `-RedirectStandard*`, `-WorkingDirectory`, `-Environment`, `-NoNewWindow` | planned | `src/Launch/tests` |
| LCH-03 | `-Verb` and `-Credential` are errors | planned | `src/Launch/tests` |
| LCH-04 | `Start-MxcJob` runs contained; `Receive-Job`, `Wait-Job`, `Stop-Job`, `Remove-Job` work on it unchanged | planned | `src/Launch/tests` |
| LCH-05 | `Invoke-MxcCommand` streams results; `$using:` works | planned | `src/Launch/tests` |
| LCH-06 | `New-MxcSession` gives a reusable session, and `Enter-MxcSession` an interactive one | planned | `src/Runtime/tests` |
| LCH-07 | `Invoke-MxcNative` runs a native command under the policy and sets `$LASTEXITCODE` (D8) | planned | `src/Launch/tests` |
| LCH-08 | `$PSNativeCommandMxcPolicy`, `pwsh -MxcPolicy`, and `-MxcPolicy` on the built-in cmdlets | none | Phase 1; D6 and D8 ship separate cmdlets |
| LCH-09 | `Start-ThreadJob` and `ForEach-Object -Parallel` do not offer `-MxcPolicy` | none | Nothing to test: we do not change these cmdlets |
| LCH-10 | The current location becomes `process.cwd`; one the policy does not grant is an error before launch, unless `-WorkingDirectory` names a granted path | planned | `src/Launch/tests` |
| LCH-11 | The environment is filtered into an explicit block with `inheritDefaultEnv` false | planned | `tests/Security.Environment.Tests.ps1` |
| LCH-12 | A refused launch is a terminating error with a stable ErrorId, the policy as TargetObject, and the field in the message | planned | `src/Launch/tests` |
| LCH-13 | `-MxcDenialVariable` stores the run's denials (Windows) | planned | `src/Launch/tests` |
| LCH-14 | A pwsh launch under `ui.disable: true` fails before launch and names `ui.disable` (D2) | planned | `src/Runtime/tests` |
| LCH-15 | An MSIX-packaged pwsh is refused with an error that says what to do (D1) | planned | `src/Runtime/tests` |
| LCH-16 | No failure (missing executor, bad policy, backend absent) starts the program uncontained | planned | `tests/Security.FailClosed.Tests.ps1` |
| LCH-17 | Launches under a policy are audited with the policy hash | planned | `src/Launch/tests` |
| LCH-18 | `Get-MxcContainer` lists containers PowerShell started, and `Stop-MxcContainer` ends the whole contained tree | planned | `tests/Leaks.Tests.ps1` |

## Contained modules

| ID | Statement | Status | Test |
| --- | --- | --- | --- |
| MOD-01 | `Import-MxcModule` loads a proxy with the module's name, version and command names | planned | `tests/Example1.Tests.ps1` |
| MOD-02 | Resolving and importing run none of the module's code in the host, `ScriptsToProcess` included | planned | `tests/Security.HostExecution.Tests.ps1` |
| MOD-03 | On a cache hit the import starts no container and asks for no metadata | planned | `src/Proxy/tests` |
| MOD-04 | `Lazy` starts on the first call, `Eager` during import, `Warm` from the pool | planned | `src/Proxy/tests` |
| MOD-05 | `Get-Module` shows `MxcPolicy` and `MxcSession` | planned | `tests/Example1.Tests.ps1` |
| MOD-06 | `Remove-Module` removes the proxy, and stops the container when no other module uses the session | planned | `tests/Leaks.Tests.ps1` |
| MOD-07 | `Get-Command` and `Get-Help -Examples` answer without starting the container | planned | `tests/Example1.Tests.ps1` |
| MOD-08 | Modules under one policy and the same modes share a session (D3); `-MxcSession` isolates them | planned | `src/Runtime/tests` |
| MOD-09 | `-LanguageMode ConstrainedLanguage` holds the module's load-time code and its functions, in a real container | planned | `tests/Security.LanguageMode.Tests.ps1` |
| MOD-10 | `-LanguageMode ConstrainedLanguage` on a binary module warns that language mode does not hold it | planned | `src/Proxy/tests` |
| MOD-11 | With endpoint mode `NoLanguage`, a script block argument is refused; `ConstrainedLanguage` allows it, constrained | planned | `tests/Security.LanguageMode.Tests.ps1` |
| MOD-12 | A manifest `Mxc` section contains a plain `Import-MxcModule`, and is intersected with a caller's policy | planned | `tests/Example5.Tests.ps1` |
| MOD-13 | `Required = $true` refuses an in-process load, and auto-loading honours `$PSModuleMxcPolicy` | none | Phase 1; `Import-Module` itself is not ours to change (D8) |
| MOD-14 | `Import-MxcModule` honours the machine policy `ModuleContainment`, which wins over the caller (D8) | planned | `tests/Example6.Tests.ps1` |
| MOD-15 | A policy with enforcement gaps stops the import unless `-AllowUnenforced` | planned | `src/Proxy/tests` |
| MOD-16 | A module whose `RequiredModules` are contained works, and calls between the two stay in the container | planned | `tests/Differential.Tests.ps1` |

## Proxy modules and cache

| ID | Statement | Status | Test |
| --- | --- | --- | --- |
| PRX-01 | The proxy has the original's parameters, sets, positions, aliases, validation, `[OutputType]` and ShouldProcess support | planned | `src/Proxy/tests` |
| PRX-02 | The host writes the `.psm1` from a template; a name that is not a strict identifier fails generation | planned | `tests/Security.ProxyInjection.Tests.ps1` |
| PRX-03 | A shipped `MxcProxy` folder contributes data files only; its `.psm1` is ignored and regenerated | planned | `tests/Security.Cache.Tests.ps1` |
| PRX-04 | `New-MxcProxyModule` builds that folder, and the next import is a cache hit | planned | `tests/Example5.Tests.ps1` |
| PRX-05 | `Install-PSResource -MxcPolicy` generates the proxy at install | none | `Install-PSResource` belongs to PSResourceGet; not in phase 0 |
| PRX-06 | The cache key changes with any module file, the PowerShell or generator version, either language mode, or the policy | planned | `src/Proxy/tests` |
| PRX-07 | The cache is in the OS's per-user cache folder (D0) | planned | `src/Proxy/tests` |
| PRX-08 | `Get-MxcProxyCache` and `Clear-MxcProxyCache` list and empty the cache | planned | `src/Proxy/tests` |
| PRX-09 | Declarative format and type entries load unchanged; script-bearing ones are removed and evaluated in the container | planned | `tests/Security.HostExecution.Tests.ps1` |
| PRX-10 | A `ScriptProperty` arrives as a note property, and a script-block column shows the same text | planned | `tests/Differential.Tests.ps1` |
| PRX-11 | A `ScriptMethod` is absent from host objects and works while the object stays in the container | planned | `tests/Differential.Tests.ps1` |
| PRX-12 | Default formatting is identical for the real and the `Deserialized.` type | planned | `tests/Differential.Tests.ps1` |
| PRX-13 | Static completion (`ValidateSet`, enums) works offline; live completers call the container, cached | planned | `src/Proxy/tests` |
| PRX-14 | `Get-Help` gives the same text as in-process, for MAML and for comment-based help (the metadata document's `help` object) | planned | `tests/Differential.Tests.ps1` |
| PRX-15 | `Set-MxcWarmPool` keeps idle servers ready and replaces one that is used | planned | `src/Runtime/tests` |

## Functional behaviour

| ID | Statement | Status | Test |
| --- | --- | --- | --- |
| FUN-01 | Location and the process working directory follow the host on the next call | planned | `tests/Differential.Tests.ps1` |
| FUN-02 | Environment changes follow, filtered, including changes made through .NET and removals | planned | `src/Runtime/tests` |
| FUN-03 | The eight preference variables follow at call time | planned | `src/Runtime/tests` |
| FUN-04 | `$PSDefaultParameterValues` works on a proxy | planned | `tests/Differential.Tests.ps1` |
| FUN-05 | Culture, UI culture, console width and encoding follow | planned | `src/Runtime/tests` |
| FUN-06 | `-StateSync None` sends nothing, and `-Eager` pushes a change without waiting for a call | planned | `src/Runtime/tests` |
| FUN-07 | Backflow is off by default; `Bidirectional` applies existing locations and only names in `-AllowEnvironmentBackflow`, each logged with the tag `MxcStateBackflow` | planned | `tests/Security.Backflow.Tests.ps1` |
| FUN-08 | `-OnUngrantedLocation`: `Warn` once per change, `Error` before running, `Ignore` silent | planned | `src/Runtime/tests` |
| FUN-09 | Path parameters (by name or `[MxcPath()]`) are resolved to full paths by the host | planned | `src/Fusion/tests` |
| FUN-10 | The initial block always has what the backend needs (Windows: `SYSTEMROOT`, `LOCALAPPDATA`; Linux: `PATH`, `HOME`) | covered | `src/Policy/tests/Enforcement.Tests.ps1` :: `supplies PATH and HOME on macOS and Linux, SYSTEMROOT and LOCALAPPDATA on Windows` |
| FUN-11 | Default filter denies `*TOKEN*`, `*SECRET*`, `*PASSWORD*`, `*KEY*`, `*CREDENTIAL*`; the sidecar can replace it | planned | `tests/Security.Environment.Tests.ps1` |
| FUN-12 | Output, error, warning, verbose, debug, information and progress arrive as they are produced | planned | `tests/Differential.Tests.ps1` |
| FUN-13 | `-WhatIf`, `-Confirm`, `ShouldProcess` and `ShouldContinue` are asked by the host, labelled with the module name | planned | `src/Runtime/tests` |
| FUN-14 | `Read-Host` and credential prompts reach the host, labelled | planned | `tests/Security.Prompts.Tests.ps1` |
| FUN-15 | Ctrl-C, `Stop-Job` and `Select-Object -First` stop the contained pipeline | planned | `tests/Differential.Tests.ps1` |
| FUN-16 | `-ErrorAction`, `-ErrorVariable`, `-OutVariable`, `-PipelineVariable` work on a proxy | planned | `tests/Differential.Tests.ps1` |
| FUN-17 | Terminating errors, `$?` and `$LASTEXITCODE` match | planned | `tests/Differential.Tests.ps1` |
| FUN-18 | Script block parameters run in the container with captured values, subject to the endpoint mode | planned | `src/Fusion/tests` |
| FUN-19 | Engine events raised by the module reach the host's queue | planned | `src/Runtime/tests` |
| FUN-20 | Dynamic parameters work, with one round trip on first use | planned | `src/Proxy/tests` |
| FUN-21 | Caller variables are not visible; `-ShareVariable` copies named ones by value | planned | `src/Runtime/tests` |
| FUN-22 | Classes, enums, PSDrives and other providers are not mirrored | none | The spec promises nothing here to check |
| FUN-23 | The spec's `Export-Widget` example behaves as its comments say | planned | `tests/Example3.Tests.ps1` |

## Fusion

| ID | Statement | Status | Test |
| --- | --- | --- | --- |
| FUS-01 | Detection inside the engine's pipeline compiler | none | Phase 1; phase 0 passes tokens instead |
| FUS-02 | Adjacent proxies on one session run as one contained pipeline, and only the last one's output crosses | planned | `src/Fusion/tests` |
| FUS-03 | `A \| B \| Sort-Object \| C \| D` makes two runs | planned | `src/Fusion/tests` |
| FUS-04 | A script block argument fuses only above `NoLanguage`; otherwise the run breaks there | planned | `src/Fusion/tests` |
| FUS-05 | `-OutVariable`, `-ErrorVariable`, `-PipelineVariable` or a redirection on a non-final element break the run after it | planned | `src/Fusion/tests` |
| FUS-06 | Different sessions, `NoFusion` and `$PSMxcFusionPreference = 'None'` never fuse | planned | `src/Fusion/tests` |
| FUS-07 | `ProxiesAndPureFilters` extends a run over the listed filters only when a script block passes the purity check | planned | `src/Fusion/tests` |
| FUS-08 | An impure script block (`$Host`, `$PSCmdlet`, `$MyInvocation`, other commands, non-local assignment) stays in the host | planned | `tests/Security.Purity.Tests.ps1` |
| FUS-09 | `Select-Object -First 1` downstream stops the fused pipeline in the container | planned | `tests/Fusion.EndToEnd.Tests.ps1` |
| FUS-10 | Errors of every stage arrive with their original `InvocationInfo`; a terminating error is thrown by the proxy that owns it | planned | `src/Fusion/tests` |
| FUS-11 | Each stage keeps its own `-ErrorAction`, `-Verbose` and so on | planned | `src/Fusion/tests` |
| FUS-12 | Fused and unfused runs of the same pipeline give the same output, in the same order | planned | `tests/Fusion.EndToEnd.Tests.ps1` |
| FUS-13 | `Invoke-MxcPipeline` runs a pipeline in the container whatever the preference; `$using:` works | planned | `src/Fusion/tests` |
| FUS-14 | When neighbours cannot be resolved with certainty, the pipeline runs unfused and correctly | planned | `src/Fusion/tests` |
| FUS-15 | `Trace-MxcFusion` reports each stage's session and decision, and what would be sent | planned | `src/Fusion/tests` |
| FUS-16 | `MxcPipelineToken` objects never appear in output, and a forged one is treated as data | planned | `tests/Security.Forgery.Tests.ps1` |

## Transport

| ID | Statement | Status | Test |
| --- | --- | --- | --- |
| TRN-01 | The host talks PSRP to `pwsh -ServerMode` over standard pipes, with no extra network or file grant | planned | `src/Runtime/tests` |
| TRN-02 | The container lives as long as the session, and ends with it or with the host process | planned | `tests/Leaks.Tests.ps1` |
| TRN-03 | Backends with a lifecycle provision once and use `exec` | planned | `src/Runtime/tests` |
| TRN-04 | Fused stages are sent as commands and parameters, never as script text | planned | `tests/Security.HostExecution.Tests.ps1` |
| TRN-05 | Object affinity: a copy passed back becomes the live original; an evicted id falls back to the copy | planned | `src/Runtime/tests` |
| TRN-06 | Rehydration is limited to an allow-list, and the module's type converters never run in the host | planned | `tests/Security.Deserialization.Tests.ps1` |
| TRN-07 | Serialization depth follows the type's configured depth | planned | `src/Runtime/tests` |
| TRN-08 | Batching and binary encoding | none | Phase 2, and only if measurements justify them |
| TRN-09 | Parallel calls on one session, and a session used for thousands of calls, stay correct and bounded in memory | planned | `tests/Concurrency.Tests.ps1` |
| TRN-10 | A server that dies mid-call gives an error, not a hang, and the next call gets a new server or a clear refusal | planned | `tests/Concurrency.Tests.ps1` |

## Security considerations

One row for each row of the spec's risk table, then risks the table misses.

| ID | Statement | Status | Test |
| --- | --- | --- | --- |
| SEC-01 | Container-supplied text in proxy generation: every `Get-MxcTestVector` vector is refused or inert | planned | `tests/Security.ProxyInjection.Tests.ps1` |
| SEC-02 | No script from format or type files runs in the host, in any control or condition | planned | `tests/Security.HostExecution.Tests.ps1` |
| SEC-03 | Deserialization gadgets do nothing | planned | `tests/Security.Deserialization.Tests.ps1` |
| SEC-04 | Backflow cannot set `PATH` or the location without permission, and is logged | planned | `tests/Security.Backflow.Tests.ps1` |
| SEC-05 | Forged prompts carry the origin label, terminal escapes are neutralized, and `-NoHostPrompt` refuses them | planned | `tests/Security.Prompts.Tests.ps1` |
| SEC-06 | Secrets in the environment or in uncaptured variables do not enter the container | planned | `tests/Security.Environment.Tests.ps1` |
| SEC-07 | The `NoLanguage` endpoint refuses script by every route | planned | `tests/Security.LanguageMode.Tests.ps1` |
| SEC-08 | .NET calls from a constrained script module fail; a binary module is held by MXC alone | planned | `tests/Security.LanguageMode.Tests.ps1` |
| SEC-09 | An unenforced rule stops the import without `-AllowUnenforced` | planned | `tests/Security.FailClosed.Tests.ps1` |
| SEC-10 | A permissive policy is refused for modules (D9) | planned | `tests/Security.FailClosed.Tests.ps1` |
| SEC-11 | A flood of objects evicts the oldest from the affinity table and does not grow it | planned | `src/Runtime/tests` |
| SEC-12 | A cached `.psm1` that was changed is regenerated, never loaded | planned | `tests/Security.Cache.Tests.ps1` |
| SEC-13 | The user can see whether a module is contained | planned | `tests/Example1.Tests.ps1` |
| SEC-14 | A real container blocks reads, writes, child-process writes and connections outside the policy, through our own launcher | planned | `tests/Security.Escape.Tests.ps1` |
| SEC-15 | The same attacks succeed uncontained and fail in a container started without our module, so SEC-14 tests something | covered | `tests/Fixtures.Hostile.Tests.ps1` :: `reaches files, child processes, the network and the environment uncontained, and not in a container` |
| SEC-16 | Bytes written straight to the protocol pipe cannot forge a record or hang the host | planned | `tests/Security.Forgery.Tests.ps1` |
| SEC-17 | Forged trailers, object ids, tokens and `MxcStateBackflow` records are not believed | planned | `tests/Security.Forgery.Tests.ps1` |
| SEC-18 | Type and format entries for types the module does not own are dropped with a warning (D17): system namespaces, types that resolve in the host, names that already have type or format data, and `Deserialized.` forms; checked at import too, on a cache hit | planned | `tests/Security.HostExecution.Tests.ps1` |
| SEC-19 | Very deep or very large output neither crashes the host nor exhausts it | planned | `tests/Security.Deserialization.Tests.ps1` |
| SEC-20 | A module exporting a name the host calls by itself, or a built-in command or alias (`Get-Credential`), is refused with an error that names the commands and suggests `-Prefix`; with `-Prefix` it imports and the built-in still wins (D18) | planned | `tests/Security.ProxyInjection.Tests.ps1` |
| SEC-21 | Help text from the container is inert: control characters removed, size capped, XML escaped, only http and https links kept | planned | `tests/Security.ProxyInjection.Tests.ps1` |

## Performance targets

Measured by `*.Perf.Tests.ps1`, alone, as the median of at least 30 samples (fewer for cold starts, with the count given).

| ID | Statement | Status | Test |
| --- | --- | --- | --- |
| PRF-01 | A cache-hit import is within 20% of importing a script module with as many functions | planned | `tests/Import.Perf.Tests.ps1` |
| PRF-02 | First call with a warm pool costs the container-side import plus one round trip | planned | `tests/Calls.Perf.Tests.ps1` |
| PRF-03 | `Measure-MxcStartup` measures and reports a cold start per backend | planned | `tests/Calls.Perf.Tests.ps1` |
| PRF-04 | A steady-state call with a small payload adds under 5 ms on a process container | planned | `tests/Calls.Perf.Tests.ps1` |
| PRF-05 | A fused pipeline is faster than the same one unfused | planned | `tests/Calls.Perf.Tests.ps1` |

## End-to-end examples

With the phase 0 names of D6 and D8. All run in real containers.

| ID | Statement | Status | Test |
| --- | --- | --- | --- |
| E2E-01 | Try an unfamiliar gallery module safely | planned | `tests/Example1.Tests.ps1` |
| E2E-02 | Find out what a module needs, then grant it (Windows; on Linux, the refusal) | planned | `tests/Example2.Tests.ps1` |
| E2E-03 | A working session with synced state and a fused pipeline | planned | `tests/Example3.Tests.ps1` |
| E2E-04 | Contain what a build script launches, with `Invoke-MxcNative` and `Start-MxcJob` | planned | `tests/Example4.Tests.ps1` |
| E2E-05 | A module that declares its own containment | planned | `tests/Example5.Tests.ps1` |
| E2E-06 | An administrator requires containment, honoured by `Import-MxcModule` | planned | `tests/Example6.Tests.ps1` |

## Module-wide

| ID | Statement | Status | Test |
| --- | --- | --- | --- |
| ALL-01 | The staged module imports | covered | `tests/Foundation.Tests.ps1` :: `stages an importable module` |
| ALL-02 | It works on PowerShell 7.4, the minimum the spec names | planned | `tests/ci` |
| ALL-03 | Every cmdlet has help with a synopsis, every parameter described, and an example that runs | planned | `tests/Help.Tests.ps1` |
| ALL-04 | Processes, temp files and sessions are gone after use | planned | `tests/Leaks.Tests.ps1` |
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
