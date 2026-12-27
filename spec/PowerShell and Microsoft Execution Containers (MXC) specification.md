# PowerShell and Microsoft Execution Containers (MXC): specification

Dec 27, 2026 · @Jeffrey

## Summary

PowerShell should treat an MXC policy as a first-class object and let any module run inside an MXC container while still feeling in-process. This spec proposes four pieces of work:

1. **Policy cmdlets.** `New-MxcPolicy` and friends build, validate, merge and learn MXC policies as objects instead of hand-written JSON.
2. **Contained launch.** Every cmdlet that starts something (`Start-Process`, `Start-Job`, `Invoke-Command`, native command invocation, `pwsh` itself) accepts `-MxcPolicy`.
3. **Contained modules.** `Import-Module -MxcPolicy` runs the real module in a `pwsh` server inside a container and surfaces it through a cached, pre-generated proxy module in the local runspace.
4. **Pipeline fusion.** When `A | B | C` are proxies for the same container, the engine ships the whole segment to the container and only the output of `C` crosses the boundary.

Two requirements shape the design. *Fast*: importing a contained module costs about the same as importing a script module, because the proxy, formatting, type and help data are generated once and cached, and the container starts lazily or from a warm pool. *Functional*: location, environment variables, preference variables, prompts, progress and Ctrl-C behave as they do for an in-process module, with location and environment kept in sync on every call.

Phase 0 needs no engine change and can ship as a module on PowerShell 7.4 or later. Engine changes (new parameters on built-in cmdlets, automatic fusion) follow in phase 1.

![Diagram: The proxy runs in the host; the real module runs inside the MXC boundary (architecture · host process and MXC container)](images/chart-144a095ea7b2f505.png)

+ PowerShell host process
  + Your pipeline · Get-Widget \| Set-Widget
  + Cached proxy module · Functions, formats, types, help
  + State envelope · Location, environment, preferences
  + MXC transport · PSRP over standard input and output
+ MXC container: OS-enforced policy
  + pwsh server · Language mode set before import
  + Object table · Live objects kept for later calls
  + Real module · Runs the commands and fused pipelines
  + Granted resources · Only the files and network in the policy
+ Your pipeline → Cached proxy module
+ Cached proxy module → State envelope
+ State envelope → MXC transport
+ pwsh server → Object table
+ Object table → Real module
+ Real module → Granted resources
+ MXC transport ↔ pwsh server: stdio

A call enters the cached proxy, picks up the state envelope, and crosses to the container over the contained process’s standard pipes; only data returns.

## MXC background

MXC (Microsoft eXecution Container) is an MIT-licensed, policy-driven layer for running untrusted code: the caller describes a command and the resources it may touch, and the OS enforces that boundary with default deny. Microsoft announced it at Build on June 2, 2026 and its Windows Developer Blog declared it generally available on October 7, 2026. The facts below come from the [MXC repository](https://github.com/microsoft/mxc) docs and the two Microsoft posts listed under Sources.

### What a policy contains

A request is a versioned JSON document. Schema `1.0.0` is the stable contract; `1.1.0-alpha` is in development. A missing or unknown version is rejected.

| Section | Fields | Notes |
| --- | --- | --- |
| `containment` | `processcontainer`, `isolation_session`, `wslc`, `windows_sandbox`, `microvm`, `hyperlight`, `bubblewrap`, `lxc`, `seatbelt`, or the intents `process`, `vm`, `microvm` | `process` resolves per OS |
| `process` | `commandLine`, `cwd`, `env` (array of `NAME=value`), `inheritDefaultEnv`, `timeout` (ms) | Process containers reject an `env` block without `SYSTEMROOT` and `LOCALAPPDATA` |
| `filesystem` | `readwritePaths`, `readonlyPaths`, `deniedPaths` | Process containers need fully qualified paths; a grant on a volume root does not cascade |
| `network` | `egress` (`default`, `allow[]`, `deny[]` of CIDR + protocol + port), `ingress` (`default`, `hostLoopback`) | All default to deny. Hostname fields such as `allowedHosts` are retired |
| `ui` | `disable` (default true), `clipboard` (`none`, `read`, `write`, `all`), `injection` | Not enforced by WSLc or isolation sessions |
| `processContainer` | `capabilities`, `captureDenials` (`mode`, `outputPath`), `learningMode` | Windows process container only |
| `runtimeConfig` | `networkProxy` | A caller-managed HTTP/S proxy |
| `lifecycle` | `destroyOnExit`, `preservePolicy` |  |

The docs describe no registry section, no policy composition, no signing and no way to change a policy on a running container.

### Backends

| Backend | Platform | Boundary | Relevant limits |
| --- | --- | --- | --- |
| Process container (default) | Windows 11, macOS (Seatbelt), Linux (Bubblewrap) | Lightweight process isolation | One command per container; no provision/exec lifecycle |
| Session container | Windows 11 | Separate account, session, desktop and clipboard | Cannot restrict networking; non-interactive sessions at first release |
| WSL container | Windows 11 | Linux container through WSL | Windows `cwd` maps to `/mnt/<drive>`; TCP port mappings only |
| MicroVM, Hyperlight, Windows Sandbox | Windows 11, Linux | Virtualized | Experimental; Hyperlight rejects `process.cwd` |

Enforcement is uneven across backends, and Microsoft’s blog says each backend has distinct security properties. A PowerShell integration must report what a given backend will not enforce rather than assume the policy holds everywhere.

### Launching and talking to a contained process

- **CLI.** `wxc-exec.exe config.json` on Windows, with `--probe`, `--audit` and lifecycle `--operation` values (`provision`, `start`, `exec`, `stop`, `deprovision`).
- **SDKs.** .NET (`Microsoft.Mxc.Sdk`, namespace `Microsoft.Mxc.Sdk.V1`), Node (`@microsoft/mxc-sdk`) and Rust (`mxc-sdk`). Shared operations are create-and-run, provision, start, exec, stop, deprovision and validate.
- **I/O.** A run returns captured output, a live process with standard pipes (`MxcProcess` in .NET), or a pseudo-terminal. The docs describe no named-pipe, socket or handle passing across the boundary.
- **Persistence.** Provision-then-exec works only for `isolation_session`, `windows_sandbox` and `wslc`. A process container stays alive only as long as its one command does.

### Modes

Enforcement blocks ungranted operations. Learning blocks and records them. Permissive allows and records them, and must not be used with untrusted code. Records land in a `denials.json` activity report (resource, resource type, access type, pid), currently for Windows process containers only.

### What is missing or unconfirmed

- No published startup-latency figures for any backend.
- Intune management of process containers and Entra separation of agent from user activity are described by Microsoft as coming soon.
- InfoWorld called MXC a preview at release 0.8.0 on September 3, 2026; the GA statement appears in Microsoft’s October 7 post.

## Goals and principles

The goal is that a user adds one parameter and a module, job or process runs contained, with no other change to their scripts.

**Goals**

- An MXC policy is a PowerShell object that can be built, piped, validated, merged, saved and learned.
- Anything PowerShell starts can be started under a policy.
- A contained module is indistinguishable from an in-process module for common use: same command names, parameters, tab completion, help, formatting, streams, prompts and Ctrl-C.
- Importing a contained module the second time costs no container start and no remote metadata query.
- A pipeline of contained commands crosses the boundary once.

**Non-goals**

- Containing code that runs in the host process. A script block run in-process is governed by language mode and application control, not MXC.
- Full .NET object fidelity across the boundary. Objects cross as serialized data unless they stay in the container.
- Sharing .NET types, classes or static state between the host and a contained module.

**Principles**

1. *The host never runs code that came from the container.* Proxies, format data and type data are generated by the host from validated metadata.
2. *Host to container is the default direction for state.* Anything flowing back (location, environment) is opt-in and filtered.
3. *Fail closed.* If a backend cannot enforce part of a policy, the cmdlet stops with an error unless the caller passes `-AllowUnenforced`.
4. *One policy model.* PowerShell emits standard MXC JSON; PowerShell-only settings live in a separate sidecar section that MXC never sees.

## Policy cmdlets

A new module, `Microsoft.PowerShell.Mxc`, exposes policies as `[MxcPolicy]` objects that serialize to schema `1.0.0` JSON. Rule cmdlets take a policy from the pipeline and emit the modified policy, so policies compose in a pipeline.

| Cmdlet | Purpose |
| --- | --- |
| `New-MxcPolicy` | Create a policy. `-Containment`, `-Name`, and the shortcuts `-ForPowerShell` and `-ForModule` |
| `Add-MxcFileRule` | Add `-ReadOnly`, `-ReadWrite` or `-Deny` paths. Resolves relative and provider paths to fully qualified paths |
| `Add-MxcNetworkRule` | Add egress or ingress rules by `-Cidr`, `-Port`, `-Protocol`; `-HostName` resolves to CIDRs at build time and records the name |
| `Set-MxcUiRule` | Set `-Clipboard`, `-AllowUi`, `-AllowInjection` |
| `Set-MxcEnvironmentRule` | PowerShell-side filter for which environment variables enter the container (`-Allow`, `-Deny` wildcards) |
| `Test-MxcPolicy` | Validate through the SDK’s validate operation and report, per backend, each rule that will not be enforced |
| `Merge-MxcPolicy` | Combine policies. `-Mode Intersect` (default, least privilege) or `-Mode Union` |
| `Export-MxcPolicy`, `Import-MxcPolicy` | Write and read standard MXC JSON |
| `Register-MxcPolicy`, `Get-MxcPolicy`, `Unregister-MxcPolicy` | Named policy store per user and per machine, so `-MxcPolicy BuildTools` works by name |
| `Invoke-MxcLearning` | Run a script block under learning mode and emit `[MxcDenial]` objects from `denials.json` |
| `Update-MxcPolicy` | Turn piped denials into candidate rules, with `-WhatIf` and `-Confirm` |
| `Get-MxcBackend` | List backends available on this machine and what each can enforce |
| `Get-MxcContainer`, `Stop-MxcContainer` | List and stop containers PowerShell started |

### Shortcuts that use what PowerShell already knows

- `-ForPowerShell` grants read-only access to a resolved **unpackaged** PowerShell install and adds `SYSTEMROOT` and `LOCALAPPDATA` to the environment block, which process containers require. It does not blindly grant `$PSHOME`: MXC refuses to contain a packaged (MSIX/Store) `pwsh`, so on a Store-build host it resolves a usable unpackaged `pwsh` instead, and errors when there is none.
- `-ForModule <name>` adds read-only access to the module base and to each module in `RequiredModules`, read from the manifest without importing it.
- Every path parameter rejects a volume root with a warning, because a root grant does not cascade in a process container.

### The PowerShell sidecar

Settings MXC does not understand live in a `powershell` sidecar object stored next to the policy and never sent to MXC: the environment filter, state-sync direction, language mode, and fusion preference. `Export-MxcPolicy` writes `name.mxc.json` (pure MXC) and `name.mxc.ps.json` (sidecar).

### Example: build a policy

```powershell
$policy = New-MxcPolicy -Name BuildTools -Containment Process -ForPowerShell |
    Add-MxcFileRule -ReadOnly  C:\src\repo |
    Add-MxcFileRule -ReadWrite C:\src\repo\out, $env:TEMP |
    Add-MxcFileRule -Deny      C:\src\repo\.secrets |
    Add-MxcNetworkRule -Egress -Allow -Cidr 140.82.112.0/20 -Protocol Tcp -Port 443 |
    Set-MxcEnvironmentRule -Deny '*TOKEN*', '*SECRET*', '*KEY*'

$policy | Test-MxcPolicy -Backend ProcessContainer
$policy | Register-MxcPolicy
```

`Export-MxcPolicy` produces the MXC document:

```json
{
  "version": "1.0.0",
  "containment": "process",
  "filesystem": {
    "readonlyPaths": ["C:\\Program Files\\PowerShell\\7", "C:\\src\\repo"],
    "readwritePaths": ["C:\\src\\repo\\out", "C:\\Users\\me\\AppData\\Local\\Temp"],
    "deniedPaths": ["C:\\src\\repo\\.secrets"]
  },
  "network": {
    "egress": {
      "default": "deny",
      "allow": [{ "to": [{ "cidr": "140.82.112.0/20" }],
                  "ports": [{ "protocol": "tcp", "port": 443 }] }]
    },
    "ingress": { "default": "deny", "hostLoopback": "deny" }
  },
  "ui": { "disable": false, "clipboard": "none", "injection": false }
}
```

A container that runs `pwsh` keeps `ui.disable: false`: `pwsh` 7.x needs the UI object namespace and fails to start (STATUS_DLL_INIT_FAILED) under `ui.disable: true`. Blocking clipboard and input injection still holds, and file and network denials are unaffected. `-ForPowerShell` sets this for you.

### Example: learn a policy

```powershell
$denials = Invoke-MxcLearning -MxcPolicy $policy { Import-Module Pester; Invoke-Pester C:\src\repo }
$denials | Group-Object ResourceType, AccessType | Format-Table Count, Name
$policy  = $denials | Where-Object Resource -like 'C:\src\*' | Update-MxcPolicy $policy -Confirm
```

Learning mode blocks and records, so the loop is safe with untrusted code. `Invoke-MxcLearning -Permissive` maps to MXC’s allow-and-record mode and requires `-Force`, because it turns containment off. Current backends (MXC 1.3.0) record file denials only, and only the Windows process container records at all: a blocked network connection is enforced but not captured, so learning cannot discover network rules — add those by hand.

## Launch cmdlets

Every cmdlet that creates a process or a session gains `-MxcPolicy`, which accepts an `[MxcPolicy]` object, a registered policy name, or a path to MXC JSON. The cmdlet fills the policy’s `process` section itself (command line, working directory, environment) and leaves the resource rules to the policy.

| Surface | Change | Behaviour |
| --- | --- | --- |
| `Start-Process` | `-MxcPolicy` | Launches through the MXC SDK. `-Wait`, `-PassThru`, `-RedirectStandard*`, `-WorkingDirectory`, `-Environment` work. `-Verb` and `-Credential` are errors, because ShellExecute and alternate credentials bypass the SDK launch path |
| `Start-Job` | `-MxcPolicy` | The job’s `pwsh` child runs contained. `Receive-Job`, `Wait-Job`, `Stop-Job` are unchanged |
| `Invoke-Command` | `-MxcPolicy` parameter set | Runs a script block in a contained `pwsh` and streams results; `$using:` works as in remoting |
| `New-PSSession`, `Enter-PSSession` | `-MxcPolicy` | A reusable or interactive contained session; the building block for contained modules |
| Native commands | `$PSNativeCommandMxcPolicy` preference variable | When set, `git`, `npm` and other native commands launched by the engine run under the policy |
| `pwsh` | `-MxcPolicy <file>` switch | The whole shell re-launches itself contained; useful as an agent’s shell |
| `Start-ThreadJob`, `ForEach-Object -Parallel` | None | In-process by design; `-MxcPolicy` is not offered |

### Rules common to all of them

- **Working directory.** The current file-system location becomes `process.cwd`. If the policy grants no access to it, the cmdlet errors before launch unless `-WorkingDirectory` names a granted path.
- **Environment.** The current environment passes through the policy’s environment filter into `process.env` with `inheritDefaultEnv` false, so the block is explicit and auditable.
- **Exit and errors.** A launch refused by MXC is a terminating error whose `TargetObject` is the policy and whose message names the rejected field.
- **Denials.** With `-MxcDenialVariable name`, denials recorded during the run are stored as `[MxcDenial]` objects, mirroring `-ErrorVariable`.

### Examples

```powershell
# A native tool with no network and one writable folder
Start-Process npm -ArgumentList 'run','build' -MxcPolicy BuildTools -Wait -NoNewWindow

# A contained background job
$job = Start-Job -MxcPolicy BuildTools { Get-ChildItem C:\src\repo -Recurse | Measure-Object Length -Sum }
Receive-Job $job -Wait

# One-off contained script block, with a caller variable
$pattern = 'TODO'
Invoke-Command -MxcPolicy BuildTools { Select-String -Path C:\src\repo\*.cs -Pattern $using:pattern }

# Everything an agent runs through this shell is contained
pwsh -MxcPolicy C:\policies\agent.mxc.json -NoProfile

# All native commands in this scope run contained
& { $PSNativeCommandMxcPolicy = 'BuildTools'; git status; npm test }
```

## Contained modules

`Import-Module -MxcPolicy` loads the real module into a `pwsh` server running inside an MXC container and loads a proxy module with the same name into the local runspace. The user calls the same commands; each proxy forwards the call to the container.

```powershell
Import-Module <name> -MxcPolicy <policy>
    [-MxcSession <session>]          # share one container between modules
    [-LanguageMode <PSLanguageMode>] # language mode for the module's code in the container
    [-EndpointLanguageMode <PSLanguageMode>] # what callers may send to the container
    [-StateSync <HostToContainer | Bidirectional | None>]
    [-MxcStart <Lazy | Eager | Warm>]
    [-AllowUnenforced]
```

### How an import proceeds

1. Resolve the module path and version locally, without running any of its code.
2. Look up the proxy cache (next section). On a hit, load the cached proxy module; this is the whole import.
3. On a miss, start the container, import the module there, collect metadata as data, generate and cache the proxy, then load it.
4. With `-MxcStart Lazy` (default) the container starts on the first proxy call. `Eager` starts it during import. `Warm` takes one from a pre-started pool.

`Get-Module` shows the proxy with two extra properties, `MxcPolicy` and `MxcSession`. `Remove-Module` removes the proxy and, when no other module uses the session, stops the container.

### Language mode

A contained import can also set the PowerShell language mode inside the container. Two settings cover two different bodies of code.

| Parameter | Governs | Default | Typical use |
| --- | --- | --- | --- |
| `-LanguageMode` | The module’s own script as it loads and runs in the container | `FullLanguage` | `ConstrainedLanguage` for an untrusted script module, so it cannot call arbitrary .NET or Win32 APIs even inside its container |
| `-EndpointLanguageMode` | What the host may send: plain command calls, or script | `NoLanguage` | Keep at `NoLanguage` (commands and parameters only); raise to `ConstrainedLanguage` when fused pipelines carry filter script blocks |

The two layers are complementary. Language mode limits what script can express; MXC limits what any code can reach. Language mode does not constrain compiled code, so a binary module is held only by the MXC policy, and `-LanguageMode ConstrainedLanguage` on a binary module produces a warning that says so. This is the same split JEA uses: a `NoLanguage` endpoint in front of full-language functions.

The mode is applied by building the container runspace’s `InitialSessionState` with that `LanguageMode` before the module is imported, so the module cannot run anything earlier in a looser mode. Both values are stored in the policy sidecar and are part of the proxy-cache key.

```powershell
# Untrusted script module: contained by MXC and constrained by language mode
Import-Module SomeGalleryModule -MxcPolicy Untrusted -LanguageMode ConstrainedLanguage

# Trusted module code, but callers may send nothing except command calls
Import-Module Az.Storage -MxcPolicy AzureOnly -EndpointLanguageMode NoLanguage
```

### Other ways to request containment

- **Manifest.** A module can declare its own policy, which Merge-MxcPolicy intersects with any caller policy:

  ```powershell
  PrivateData = @{ PSData = @{ Mxc = @{
      Policy       = 'policy.mxc.json'
      LanguageMode = 'ConstrainedLanguage'
      Required     = $true      # refuse to load in-process
  } } }
  ```
- **Default policy.** `$PSModuleMxcPolicy` holds rules such as “unsigned modules from outside `$PSHOME` use policy `Untrusted`”. Auto-loading honours it, so a command typed for the first time loads its module contained.
- **Machine policy.** A `powershell.config.json` setting, `ModuleContainment`, lets an administrator require containment by module name, publisher or path. It wins over user settings.

### Sessions

By default each policy gets one session, and every module imported with that policy shares it. This amortizes container start and lets commands from different modules fuse into one pipeline. `-MxcSession (New-PSSession -MxcPolicy $p)` gives explicit control, for example to isolate two modules from each other under the same policy.

## Fast: pre-generated proxy modules

A contained import must not pay for a container start or a metadata round trip. Today’s `Import-PSSession` does both on every import: it starts the session, runs `Get-Command` and `Get-FormatData` remotely, and generates proxies on the fly. This design generates the proxy module once, caches it on disk, and connects it to a container only when a command first runs.

### What a proxy module contains

| Artifact | Source | Loaded where |
| --- | --- | --- |
| `<Name>.psd1` | Generated: exported functions, cmdlets and aliases, version, GUID of the real module | Host |
| `<Name>.proxy.psm1` | One function per command, generated by the host from command metadata: full `param()` block, parameter sets, attributes, `[OutputType]`, dynamic-parameter stub | Host |
| `<Name>.format.ps1xml` | Declarative views copied from the module’s format files; script-block expressions removed (see below) | Host |
| `<Name>.types.ps1xml` | Declarative members (alias, note, property sets, default display set); script members removed | Host |
| Help (MAML, about topics) | Copied; help is data | Host |
| `completers.json` | Static completion data: `ValidateSet` values, enum names | Host |
| `mxc.json` | Cache key, policy hash, language modes, list of commands, list of members evaluated in the container | Host |

Each proxy function is a thin, fixed template around one engine call:

```powershell
function Get-Widget {
    [CmdletBinding(DefaultParameterSetName = 'ByName', SupportsShouldProcess)]
    [MxcProxy(Module = 'Widgets', Command = 'Get-Widget')]
    [OutputType('Widgets.Widget')]
    param(
        [Parameter(ParameterSetName = 'ByName', Position = 0, ValueFromPipeline)]
        [string[]] $Name,
        [Parameter(ParameterSetName = 'ById')]
        [guid] $Id
    )
    begin   { $mxc = [MxcProxyInvoker]::Begin($PSCmdlet, $PSBoundParameters) }
    process { $mxc.Process($_) }
    end     { $mxc.End() }
    clean   { $mxc.Dispose() }
}
```

The `[MxcProxy]` attribute is what the engine reads to resolve the session and to detect fusable pipelines.

### Three ways a proxy module comes to exist

1. **Shipped by the author.** A module package may include an `MxcProxy` folder built with `New-MxcProxyModule` at publish time. The host accepts only the data files from it (metadata JSON, declarative XML, help) and regenerates the `.psm1` itself from that metadata.
2. **Generated at install.** `Install-PSResource -MxcPolicy <policy>` generates the proxy after install, so the first import is already a cache hit.
3. **Generated at first import.** On a cache miss, the host starts the container, imports the module there, and asks for metadata as data.

In every case the module’s code runs only inside a container, including during generation, and the host writes the proxy script itself from validated identifiers. The host never executes text produced in the container.

### Cache location and key

The cache lives at `$env:LOCALAPPDATA\PowerShell\MxcProxyCache\<Name>\<Version>\<Key>` (and the XDG cache directory elsewhere). The key is a hash over:

- the module’s file hashes (manifest, root module, nested modules, format and type files),
- the PowerShell version and the proxy generator version,
- `-LanguageMode` and `-EndpointLanguageMode`, because language mode can change what a module exports,
- the policy hash, because a policy can change which commands load successfully.

A stale key simply misses and regenerates. `Get-MxcProxyCache` and `Clear-MxcProxyCache` manage the cache.

### Script-bearing format and type data

Format and type files can contain script blocks (`ScriptProperty`, `ScriptMethod`, `<ScriptBlock>` view expressions). Loading those into the host would run module code outside the container, so the generator splits them:

- Declarative entries load in the host unchanged.
- A `ScriptProperty` is evaluated in the container when an object is serialized and arrives as a note property with the same name.
- A format view whose column is a script block is rewritten to read a precomputed note property that the container fills in the same way.
- `ScriptMethod` members are dropped from host objects; they remain callable while the object stays in the container.

The result is that `Get-Widget | Format-Table` renders the same columns as in-process, with no module script in the host.

### Fast connection

- **Lazy start.** Loading the proxy touches no container. The first proxy call starts it; later calls reuse it.
- **Warm pool.** `Set-MxcWarmPool -MxcPolicy <policy> -Count 1` keeps a contained `pwsh` server started and idle, so the first call pays only for the module import in the container. The pool starts in the background after the profile runs.
- **Shared session.** Modules imported with the same policy share one `pwsh` server, so the second module adds an import, not a process.
- **Parallel import.** With `Eager`, the container-side import runs in the background while the host continues.
- **Dynamic completion.** Completers that need live data call the container and cache results per command line for the session.

### Performance targets

MXC publishes no startup figures, so these are targets to measure against, not claims.

| Operation | Target |
| --- | --- |
| Import on cache hit, lazy start | A few ms over importing a script module with the same number of functions, dominated by content hashing. The 1.2× ratio is not reachable for small modules: the non-security work alone (starting the cmdlet, finding the module, the session) exceeds the 20% budget |
| First import in a fresh process | On the order of 120 ms, dominated by one-time JIT and, on Windows, a one-per-process enforcement probe. This, not the warm re-import above, is what a user waits for |
| First call, warm pool | Container-side module import time plus one round trip |
| First call, cold | Measured and reported per backend by `Measure-MxcStartup` |
| Steady-state call, small payload | Under 5 ms of overhead per call on a process container |

### Object fidelity without the round trip

Objects that cross the boundary arrive as deserialized property bags. Two additions keep them useful:

- **Object affinity.** The container keeps recently emitted objects in a bounded table and stamps each serialized copy with a hidden id. When a stamped object is passed back to a command in the same session, the container substitutes the live original. `Get-Widget | Set-Widget` therefore operates on real objects even when it is not fused.
- **Format matching.** Views are registered for both the real type name and its `Deserialized.` form, so default formatting is identical.

## Functional: emulating in-process behaviour

A module normally shares the process with PowerShell, so it sees the same working directory, environment and preferences at every instant. A contained module gets the same view by receiving a state delta with every call.

### The state envelope

Every proxy invocation carries an envelope ahead of the command. The host computes it by comparing current state with what it last sent to that session, so an unchanged shell sends a few bytes.

| State | Direction by default | How change is detected | Notes |
| --- | --- | --- | --- |
| Current location (`$PWD`) | Host to container | `LocationChangedAction` engine hook sets a dirty flag | File-system locations only; other providers are not mirrored |
| Process working directory | Host to container | Set with the location | So .NET and native calls in the module resolve relative paths the same way |
| Environment variables | Host to container, filtered | Version counter on the `Env:` provider, plus a hash of the environment block per call to catch changes made by .NET or native code | Passes the policy’s environment filter |
| Preference variables | Host to container | Read at call time | `$ErrorActionPreference`, `$VerbosePreference`, `$DebugPreference`, `$InformationPreference`, `$WarningPreference`, `$ProgressPreference`, `$WhatIfPreference`, `$ConfirmPreference` |
| `$PSDefaultParameterValues` | Not sent |  | Applied by the host when binding the proxy, so it already works |
| Culture and UI culture | Host to container | Read at call time |  |
| Console width and encoding | Host to container | Read at call time | For commands that format their own output |

### Why lazy sync is enough

The container only observes state while it is running a command. Sending the delta with the next call is therefore equivalent to pushing it at the moment of change, and costs nothing when the user runs `cd` a hundred times between calls. The exception is a module with background activity (timers, event subscriptions). For those, `-StateSync` accepts an `-Eager` modifier that pushes a delta as soon as the dirty flag is set.

### State flowing back

Some modules exist to change the caller’s state: a module that enters a developer shell sets `PATH`; a navigation module calls `Set-Location`. With `-StateSync Bidirectional`, each response carries a trailer of changes the command made in the container, and the host applies it.

Backflow is off by default because it lets untrusted code steer the host, for example by putting a writable folder first in `PATH`. When enabled:

- Location changes apply only if the new path exists on the host.
- Environment changes apply only to names matched by `-AllowEnvironmentBackflow` (no default).
- Each applied change is written to the information stream with the tag `MxcStateBackflow`.

### Location and the policy

Syncing the location does not grant access to it. When the host location is outside the policy’s file grants, the container cannot make it current. The `-OnUngrantedLocation` setting chooses the behaviour:

| Value | Behaviour |
| --- | --- |
| `Warn` (default) | Container keeps its previous location; the proxy writes one warning per location change |
| `Error` | The proxy call fails before running |
| `Ignore` | Silent |

Relative path arguments are a related hazard: `Get-Widget .\a.json` would resolve against a stale directory. The proxy therefore resolves parameters typed or named as paths (`Path`, `LiteralPath`, `FilePath`, or marked with `[MxcPath()]`) to full paths in the host before sending. MXC has no documented way to widen a running container’s policy, so granting the new location on demand is listed as a request to MXC, not designed here.

### Environment at container start

The container’s initial block is the host environment after filtering, sent as `process.env` with `inheritDefaultEnv` false. `SYSTEMROOT` and `LOCALAPPDATA` are always included, since process containers reject a block without them. The default filter denies names matching `*TOKEN*`, `*SECRET*`, `*PASSWORD*`, `*KEY*` and `*CREDENTIAL*`; the policy sidecar can replace it.

### In-process behaviours and how each is emulated

| Behaviour | Emulation | Fidelity |
| --- | --- | --- |
| Output, error, warning, verbose, debug, information streams | Streamed back and written to the caller’s streams as they arrive | Full |
| `Write-Progress` | Forwarded | Full |
| `-WhatIf`, `-Confirm`, `ShouldProcess`, `ShouldContinue` | Host callback; the prompt is shown by the host and labelled with the module name | Full |
| `Read-Host`, credential prompts | Host callback, labelled as coming from a contained module | Full, with a visible origin label |
| Ctrl-C, `Stop-Job`, pipeline stop from `Select-Object -First` | Stop signal sent to the container pipeline | Full |
| `-ErrorAction`, `-ErrorVariable`, `-OutVariable`, `-PipelineVariable` | Bound on the proxy in the host | Full |
| Terminating errors, `$?`, `$LASTEXITCODE` | Error records rehydrated; `$LASTEXITCODE` returned in the trailer | Full |
| Script-block parameters | Text is sent and run in the container with captured variable values, subject to `-EndpointLanguageMode` | Partial: no access to host scope |
| Returned objects | Serialized; live original retained in the container for object affinity | Properties yes, methods no |
| Events raised by the module | Forwarded to the host event queue | Full for engine events |
| Dynamic parameters | Queried from the container and cached per parameter-set signature | Full, one round trip on first use |
| Caller’s variables (`$global:x`, `Get-Variable -Scope`) | Not shared; `-ShareVariable name` copies named variables in the envelope | Opt-in, by value |
| Classes and enums (`using module`) | Not available in the host | None; listed as an open question |
| PSDrives and non-file-system providers | Not mirrored | None |

### Example

```powershell
Import-Module Widgets -MxcPolicy BuildTools

Set-Location C:\src\repo\out
$env:WIDGET_MODE = 'fast'
$VerbosePreference = 'Continue'

Export-Widget -Path .\today.json -Verbose
# In the container: location is C:\src\repo\out, WIDGET_MODE is 'fast',
# verbose records stream back, and .\today.json was resolved by the host
# to C:\src\repo\out\today.json before the call was sent.

Set-Location C:\Users\me\Documents     # not granted by the policy
Get-Widget
# WARNING: Widgets (MXC BuildTools): C:\Users\me\Documents is not granted;
#          the contained location remains C:\src\repo\out.
```

## Pipeline fusion

When consecutive commands in a pipeline are proxies for the same MXC session, the engine sends that whole segment to the container as one pipeline, and only the last command’s output returns to the host.

### The cost being removed

Without fusion, `A | B | C` with three proxies moves every object through the host between stages. For N objects per stage and k stages, objects are serialized across the boundary 2k - 1 times: out of A, into B, out of B, into C, out of C. For three stages that is 5N crossings. Fused, it is the N objects C emits. Fusion also restores fidelity: B receives A’s live objects, not deserialized copies.

![Diagram: Fused, only the last command's output crosses the boundary (pipeline fusion · before and after)](images/chart-ec6c466119c320bc.png)

*The text below describes the image above and may be incomplete or inexact.*

+ Not fused: each object crosses the boundary 5 times
+ MXC boundary
+ Host
+ Container · Fused: each result crosses once · MXC boundary · Host · output
  + A \[1\]
  + B \[1\]
  + C \[1\]
  + One fused run: A \| B \| C (highlighted)
+ Proxy A
+ Proxy B
+ Proxy C
+ output
+ Container
+ A \[2\]
+ B \[2\]
+ C \[2\]
+ A \[1\] → Proxy A: 1
+ Proxy A → Proxy B
+ Proxy B → B \[1\]: 2
+ B \[1\] → Proxy B: 3
+ Proxy B → Proxy C
+ Proxy C → C \[1\]: 4
+ C \[1\] → Proxy C: 5
+ Proxy C → output
+ A \[2\] → B \[2\]
+ B \[2\] → C \[2\]
+ C \[2\] → One fused run: A \| B \| C: 1 (highlighted)

### Detection in the engine (normative)

Detection happens when the engine builds the pipeline processor for a `PipelineAst`, after command resolution and before any command starts.

1. Resolve each pipeline element to its `CommandInfo`.
2. Mark an element *fusable* if its command is a function carrying `[MxcProxy]`, and its session is open or startable.
3. Find each maximal run of two or more adjacent fusable elements that share one session.
4. Check the run against the fusion rules below. Shrink the run from either end until it passes, or give up if fewer than two elements remain.
5. Replace the run with a single *fused command processor*. It evaluates the run’s arguments in the host, sends one remote pipeline to the container, feeds upstream input to it, and writes its output downstream.

A pipeline can hold several fused runs. `A | B | Sort-Object | C | D` with all four proxies on one session becomes `[A | B] | Sort-Object | [C | D]`.

### Fusion rules

| Situation | Result |
| --- | --- |
| Arguments are constants, variables or expressions | Evaluated in the host, sent as values. Fuses |
| An argument is a script block | Sent as text with captured variable values; needs `-EndpointLanguageMode` above `NoLanguage`. Otherwise the run breaks at that element |
| `-OutVariable`, `-ErrorVariable`, `-PipelineVariable` on a non-final element | Run breaks after that element, because the host must see its output |
| Redirection on a non-final element (`2>&1`, `3>`) | Run breaks after that element |
| Elements bound to different sessions | Separate runs |
| A command declares `[MxcProxy(NoFusion)]` | Never fused; for commands that depend on host callbacks per object |
| `$PSMxcFusionPreference = 'None'` | Nothing fuses |

### Fusing through pure filters

Pipelines usually have glue between module commands: `Get-Widget | Where-Object Size -gt 5 | Set-Widget`. With `$PSMxcFusionPreference = 'ProxiesAndPureFilters'`, a run may extend across a built-in command when all of these hold:

- the command is on a fixed list: `Where-Object`, `ForEach-Object`, `Select-Object`, `Sort-Object`, `Group-Object`, `Measure-Object`, `Get-Unique`;
- it sits between two fusable proxies of the same session;
- any script block passes a static purity check: it assigns only local variables, calls only commands on the same list or proxies of the same session, and reads no automatic variable tied to the host (`$Host`, `$PSCmdlet`, `$MyInvocation`).

Variables the script block reads are captured by value and sent with it, as `$using:` does today. The simple comparison form (`Where-Object Size -gt 5`) has no script block and always qualifies. The default preference is `Proxies`, which never moves a user’s script block; `ProxiesAndPureFilters` is opt-in because it changes where the user’s code runs.

### Semantics preserved

- **Streaming.** Output from the final stage streams to the host as produced. `Select-Object -First 1` downstream stops the fused pipeline in the container.
- **Errors.** Non-terminating errors from every stage stream back with their original `InvocationInfo` and are written to the host error stream. A terminating error ends the fused run and is rethrown in the host from the proxy that owned it.
- **Common parameters.** Each stage keeps its own `-ErrorAction`, `-Verbose` and so on, because they are sent as part of that stage’s bound parameters.
- **State.** One state envelope precedes the fused pipeline; one trailer follows it.
- **Known difference.** The interleaving of error and output records from intermediate stages can differ from the unfused order. Output order from the final stage is unchanged.

### Explicit fusion

`Invoke-MxcPipeline` runs a script block’s pipeline in the container regardless of preference. It is the phase 0 mechanism and remains useful when the user wants local-looking glue to run inside.

```powershell
Invoke-MxcPipeline -Module Widgets { Get-Widget | Where-Object Size -gt $using:min | Set-Widget -Color Red }
```

### Detection without engine changes (phase 0 fallback)

A module-only implementation cannot rewrite the pipeline, but proxies can cooperate by passing a token:

1. In `begin`, a proxy parses its own invocation statement and resolves its neighbours. If the next element is a proxy on the same session, it marks itself *deferred*.
2. A deferred proxy sends nothing to the container. It writes one `MxcPipelineToken` object downstream describing itself and its bound arguments.
3. A proxy that receives a token appends itself. If it is also deferred it passes the token on; if it is the last in the run it sends the accumulated pipeline to the container and streams the results.

This depends on reading the invoking statement, so it is reliable for interactive lines and simple script statements and falls back to unfused execution whenever the neighbours cannot be resolved with certainty.

### Examples

```powershell
Import-Module Widgets -MxcPolicy BuildTools

# Fused: one remote pipeline, only Export-Widget's output returns
Get-Widget -Name w* | Update-Widget -Size 10 | Export-Widget -Path C:\src\repo\out\w.json

# Two fused runs around a host command
Get-Widget | Update-Widget -Size 10 | Out-GridView -PassThru | Set-Widget -Color Red | Export-Widget
#  [ run 1 in container        ]     host                    [ run 2 in container            ]

# -OutVariable on a middle stage breaks the run after it
Get-Widget | Update-Widget -Size 10 -OutVariable changed | Export-Widget
#  [ fused                                           ]     separate call

# See what the engine decided
Trace-MxcFusion { Get-Widget | Where-Object Size -gt 5 | Set-Widget -Color Red }
# Stage  Command       Session     Decision
# 1      Get-Widget    BuildTools  Not fused: run of 1
# 2      Where-Object  -           Not fused: $PSMxcFusionPreference is 'Proxies'
# 3      Set-Widget    BuildTools  Not fused: run of 1
```

## Transport and protocol

The host talks to a `pwsh` server in the container over the contained process’s standard input and output, using the PowerShell Remoting Protocol (PSRP) that `Start-Job` already uses with a child `pwsh`.

### Why standard pipes

The MXC SDK returns a live process with standard pipes, and its docs describe no named-pipe, socket or handle passing across the boundary. Standard I/O is therefore the one channel that works on every backend without a network or file grant in the policy. Loopback sockets would need `ingress.hostLoopback` opened, which weakens the policy.

### Pieces

- **Container side.** `pwsh -NoProfile -NoLogo -ServerMode`, launched as the policy’s `process.commandLine`. A small bootstrap sets the runspace’s language mode, imports the requested modules and registers the object-affinity table.
- **Host side.** `MxcConnectionInfo`, a `RunspaceConnectionInfo` subclass with a client transport manager that starts the process through `Microsoft.Mxc.Sdk` and frames PSRP over its pipes. PowerShell 7.3 made custom remoting transports public, so this needs no engine change.
- **Lifetime.** On a process container the `pwsh` server is the container’s one command, so the container lives as long as the session. On backends with a lifecycle (session container, WSL container, Windows Sandbox) the session provisions once and uses `exec` for the server.

### Extensions to PSRP

Phase 0 carries these as ordinary arguments to a container-side helper command, so the protocol itself is unchanged. Phase 2 can promote them to message types.

| Extension | Carried as | Purpose |
| --- | --- | --- |
| State envelope | First argument of every invocation | Location, environment delta, preferences |
| State trailer | Final object of every response, consumed by the proxy | Backflow changes, `$LASTEXITCODE`, timing |
| Fused pipeline | A list of stages, each a command name plus bound parameters | Rebuilt in the container with the `PowerShell` API as `AddCommand` and `AddParameters`, never by concatenating script text |
| Object id | Hidden note property on serialized objects | Object affinity |
| Precomputed members | Note properties added at serialization | Script properties and format expressions evaluated in the container |

Building fused pipelines from structured stages rather than text matters for two reasons: it works under `NoLanguage`, and no host value is ever parsed as code in the container.

### Serialization

Phase 0 uses PSRP’s CLIXML. Two later optimizations are worth measuring before committing:

- **Batching.** Group small objects into one frame to cut per-object framing and pipe writes.
- **Binary encoding.** A compact encoding for primitives, strings, and property bags of known shapes, negotiated at session start, with CLIXML as the fallback.

Serialization depth follows the type’s configured depth, as in remoting. Host-side rehydration is limited to an allow-list of types (primitives, common collections, `PSCustomObject`, and the standard rehydrated set), and type converters from the contained module are never invoked in the host.

## How PowerShell makes MXC better

MXC today is an SDK, a JSON schema and a CLI aimed at agent developers. PowerShell can make it usable by administrators and script authors, and the integration work exposes gaps MXC should close.

### What PowerShell adds

| Contribution | What it gives MXC users |
| --- | --- |
| Policies as objects | Build, diff, merge and review policies in a pipeline with tab completion and validation, instead of editing JSON |
| Path and name resolution | Relative paths, `~`, environment variables and host names resolved to the fully qualified paths and CIDRs the schema requires |
| Enforcement report | `Test-MxcPolicy` states per backend which rules will not be enforced, a known source of surprises |
| Learning loop | `Invoke-MxcLearning` and `Update-MxcPolicy` turn `denials.json` into reviewable rule changes with `-WhatIf` |
| Policy inference | `New-MxcPolicy -ForModule` derives a starting policy from a module manifest without running the module |
| Structured shell for agents | `pwsh -MxcPolicy` gives an agent a contained shell that returns objects and typed errors, not text to parse |
| Layered restriction | Language mode and JEA-style command visibility limit what can be expressed; MXC limits what can be reached |
| Fleet operations | `Get-MxcContainer`, denial objects and policy cmdlets work over remoting and in DSC, ahead of the Intune support Microsoft lists as coming |
| Auditing | Launches under a policy are written to the PowerShell event log with the policy hash, alongside script-block logging |

### Requests to MXC

Each item is a gap found while designing this integration, with the workaround this spec uses until it is closed.

| Request | Why | Workaround here |
| --- | --- | --- |
| A brokered IPC channel (pipe or handle) declared in policy | A second channel for control messages and large payloads | Everything multiplexed over standard I/O |
| Provision and exec for process containers | Start many commands in one lightweight container | One long-lived `pwsh` server per container |
| Incremental grants on a running container, with user consent | Follow the user’s `cd` into a new project | Warn, or restart the session with a wider policy |
| Policy composition and intersection in the schema | Caller, module and administrator policies must combine predictably | `Merge-MxcPolicy` computes it client-side |
| Policy signing and provenance | Trust a policy shipped inside a module | Hash recorded in the sidecar and the event log |
| Hostname egress rules | CIDR lists go stale as services move | Resolve at build time and record the name; or front egress with `runtimeConfig.networkProxy` |
| Registry rules | The schema has no registry section; many Windows modules read the registry | Rely on backend defaults; documented as unspecified |
| Environment filtering in policy | Secrets leak through inherited variables | Filter in PowerShell before building `process.env` |
| Published startup latency and a warm-start primitive | Interactive use needs a predictable first call | PowerShell-managed warm pool |
| Activity reports beyond Windows process containers | Learning mode is the only practical way to author policies | Learning cmdlets report as unavailable on other backends |

## Security considerations

The threat model is a hostile module: code in the container will try to run code in the host, read what the policy denies, or mislead the user. The host process and the user’s own scripts are trusted.

| Risk | Mitigation |
| --- | --- |
| Proxy generation runs container-supplied text in the host | The host writes proxy script from a fixed template. Command, parameter and type names from the container must match strict identifier patterns; anything else fails generation |
| Format or type files run module script in the host | Script-bearing entries are stripped and evaluated in the container |
| Deserialization gadgets | Rehydration limited to an allow-list; module type converters never run in the host |
| State backflow steers the host (`PATH`, location) | Off by default; allow-list by name; every applied change logged |
| Spoofed prompts (`Read-Host`, credential requests) | Host labels every prompt with the module and policy name; `-NoHostPrompt` refuses them |
| Secrets leak in through the environment or captured variables | Default-deny patterns on environment names; fusion captures only variables a script block actually reads; `Trace-MxcFusion` shows what would be sent |
| Script sent to the container does more than intended | `-EndpointLanguageMode NoLanguage` by default; fused pipelines are built from structured stages |
| A module’s script escapes via .NET inside the container | `-LanguageMode ConstrainedLanguage` narrows script; MXC still bounds the process. Binary modules are bounded by MXC alone |
| Backend does not enforce part of the policy | `Test-MxcPolicy` runs at import; unenforced rules are a terminating error without `-AllowUnenforced` |
| Permissive or audit mode used on untrusted code | Requires `-Force`; contained imports refuse a permissive policy outright |
| Object-affinity table exhausted | Bounded size with least-recently-used eviction; an evicted id falls back to the deserialized copy |
| Poisoned proxy cache | Cache is per user under `LOCALAPPDATA`, keyed by content hashes; the `.psm1` is regenerated if its recorded hash does not match |
| User believes a module is contained when it is not | `Get-Module` shows `MxcPolicy`; machine policy `ModuleContainment` can make in-process import an error |

### Limits to state plainly

- A process container is the lightest boundary. Microsoft notes that each backend has distinct security properties; policies for hostile code should name a session container or a virtualized backend.
- Data the policy lets the module read can leave through any channel the policy also allows, including the results it returns to the host.
- Containment does not make a module’s output trustworthy. Scripts should treat returned objects as untrusted input.

## End-to-end examples

### 1. Try an unfamiliar gallery module safely

```powershell
# A policy that can read the module and write only to a scratch folder; no network
$scratch = New-Item -ItemType Directory "$env:TEMP\mxc-scratch" -Force
$p = New-MxcPolicy -Name Untrusted -Containment Process -ForPowerShell -ForModule CoolTools |
     Add-MxcFileRule -ReadWrite $scratch.FullName

Import-Module CoolTools -MxcPolicy $p -LanguageMode ConstrainedLanguage

Get-Module CoolTools | Format-List Name, Version, MxcPolicy, MxcSession
# Name       : CoolTools
# Version    : 2.1.0
# MxcPolicy  : Untrusted
# MxcSession : Untrusted (ProcessContainer, ConstrainedLanguage, not started)

Get-Command -Module CoolTools      # answered from the proxy; the container has not started
Get-Help Convert-Thing -Examples   # answered from cached help

Convert-Thing -Path $scratch\in.txt   # the first call starts the container
```

### 2. Find out what a module needs, then grant it

```powershell
$denials = Invoke-MxcLearning -MxcPolicy $p {
    Import-Module CoolTools
    Convert-Thing -Path C:\data\in.txt -Upload
}
$denials | Sort-Object ResourceType | Format-Table ResourceType, AccessType, Resource
# ResourceType AccessType Resource
# file         read       C:\data\in.txt
# network      unknown    tcp://203.0.113.10:443

# Grant the file read; decline the network access
$p = $denials | Where-Object ResourceType -eq file | Update-MxcPolicy $p
$p | Register-MxcPolicy -Force
```

### 3. A working session with synced state and a fused pipeline

```powershell
Import-Module Widgets -MxcPolicy BuildTools -MxcStart Warm

Set-Location C:\src\repo
$env:WIDGET_PROFILE = 'ci'

# Three proxies, one session: runs entirely in the container
Get-Widget -Path .\widgets | Update-Widget -Size 10 | Export-Widget -Path .\out\w.json -WhatIf
# What if: Performing the operation "Export" on target "C:\src\repo\out\w.json".

# Host glue between proxies: two fused runs, objects cross the boundary twice
Get-Widget | Update-Widget -Size 10 | Tee-Object -Variable seen | Set-Widget -Color Red | Export-Widget

# Allow pure filters to fuse as well
$PSMxcFusionPreference = 'ProxiesAndPureFilters'
$min = 5
Get-Widget | Where-Object { $_.Size -gt $min } | Set-Widget -Color Red   # one run, but only if the module was imported with -EndpointLanguageMode ConstrainedLanguage or higher; the default NoLanguage refuses the filter script block. $min sent by value
```

### 4. Contain everything a build script launches

```powershell
$PSNativeCommandMxcPolicy = 'BuildTools'
git fetch            # allowed: the policy opens 140.82.112.0/20 on 443
npm install          # fails: registry address is not granted
# npm: MXC BuildTools denied network tcp://104.16.0.35:443

Start-Job -MxcPolicy BuildTools -MxcDenialVariable d { dotnet test C:\src\repo } | Receive-Job -Wait
$d | Group-Object ResourceType   # -MxcDenialVariable belongs on the launching Start-Job, filled by the time the job ends (Windows records denials)
```

### 5. A module that declares its own containment

```powershell
# Widgets.psd1
@{
    RootModule    = 'Widgets.psm1'
    ModuleVersion = '3.0.0'
    PrivateData   = @{ PSData = @{ Mxc = @{
        Policy       = 'Widgets.mxc.json'
        LanguageMode = 'ConstrainedLanguage'
        Required     = $true
    } } }
}

# Author, at publish time: ship the proxy data so first import is a cache hit
New-MxcProxyModule -Path .\Widgets -OutputPath .\Widgets\MxcProxy

# User: a plain import is contained, because the manifest requires it
Import-Module Widgets
```

### 6. An administrator requires containment

```json
{
  "ModuleContainment": {
    "Rules": [
      { "Match": { "Signed": false },             "MxcPolicy": "Untrusted", "LanguageMode": "ConstrainedLanguage" },
      { "Match": { "Path": "C:\\Program Files\\*" }, "MxcPolicy": null }
    ],
    "AllowUserOverride": false
  }
}
```

Placed in the machine `powershell.config.json`, this makes every unsigned module load contained and constrained, and leaves modules under Program Files in-process.

## Phasing

1. **Phase 0: a module, no engine change (PowerShell 7.4 or later).** `Microsoft.PowerShell.Mxc` ships the policy cmdlets, `MxcConnectionInfo` transport, `New-PSSession`-style contained sessions, `Import-MxcModule` (the cmdlet form of `Import-Module -MxcPolicy`, including `-LanguageMode`), the proxy cache, lazy state sync, `Invoke-MxcPipeline`, and token-passing fusion. Exit test: the six examples run, substituting the phase-0 cmdlets (`Import-MxcModule`, `Invoke-MxcNative`, `Start-MxcJob`, `Invoke-MxcPipeline`) for the engine forms. As delivered, the built-in forms (phase 1 below) ship as proxy cmdlets in the same module, so the examples that use `$PSNativeCommandMxcPolicy` or a plain `Import-Module` run too.
2. **Phase 1: `-MxcPolicy` on the built-in commands.** `-MxcPolicy` on `Import-Module`, `Start-Process`, `Start-Job`, `Invoke-Command`, `New-PSSession`, `Enter-PSSession` and `pwsh`; `$PSNativeCommandMxcPolicy`; the manifest key and `ModuleContainment` machine policy. **As delivered this is done with compiled proxy cmdlets, with no PowerShell engine change** (a design decision — strong default, not hard admin enforcement; see design.md D51/D53). The two parts that genuinely need the engine — fusion in the pipeline compiler and a version counter on the `Env:` provider — are therefore **not built**, and would require an engine fork.
3. **Phase 2: performance and fidelity.** Warm pool, batching and binary encoding, object affinity, `ProxiesAndPureFilters` fusion, measured against the targets in this spec.
4. **Phase 3: with MXC.** Adopt the items in the requests table as MXC delivers them: brokered IPC, incremental grants, policy composition and signing, Intune-managed policy.

## Open questions

- **Classes and enums.** Modules that export PowerShell classes cannot offer them through a proxy. Options: generate enum-only stubs in the host; or document as unsupported.
- **Binary modules that return live handles.** Streams, connections and COM objects cannot serialize. Is object affinity enough, or do such modules need an explicit “must fuse” marker?
- **Host in Constrained Language Mode.** Under application control the generated proxy is unsigned. Should the engine treat generator output as trusted, or sign the cache with a per-machine key?
- **Backflow default for well-known modules.** Should a signed module be able to request `Bidirectional` in its manifest, subject to user consent on first import?
- **Purity analysis.** How conservative must the static check be before `ProxiesAndPureFilters` could become the default?
- **Which .NET SDK surface carries live pipes.** The repository’s .NET `api.md` was not read for this spec; the exact `MxcProcess` members need confirming before the transport is coded.
- **Per-call overhead.** The 5 ms steady-state target is unmeasured. It needs a prototype on a process container before the design is committed.
- **Non-Windows backends.** Seatbelt and Bubblewrap behaviour for a long-lived `pwsh` server has not been examined.

## Sources

Pages read for this spec, as of the date above.

- [MXC repository README](https://github.com/microsoft/mxc) and [raw README](https://raw.githubusercontent.com/microsoft/mxc/main/README.md): backends, platforms, licence.
- [MXC schema documentation](https://raw.githubusercontent.com/microsoft/mxc/main/docs/schema.md): fields, versions, environment and working-directory rules, per-backend limits.
- [MXC API reference overview](https://raw.githubusercontent.com/microsoft/mxc/main/docs/api-reference/README.md) and [.NET v1 README](https://raw.githubusercontent.com/microsoft/mxc/main/docs/api-reference/dotnet/v1/README.md): shared operations, live process and PTY model.
- [MXC learning mode](https://raw.githubusercontent.com/microsoft/mxc/main/docs/learning-mode.md): modes and the `denials.json` format.
- [Microsoft Execution Containers: policy-driven containment for AI agents](https://blogs.windows.com/windowsdeveloper/2026/10/07/microsoft-execution-containers-policy-driven-containment-for-ai-agents/), Windows Developer Blog, October 7, 2026: general availability, container types, policy areas, modes.
- [Windows platform security for AI agents](https://blogs.windows.com/windowsdeveloper/2026/06/02/windows-platform-security-for-ai-agents/), Windows Developer Blog, June 2, 2026: Build announcement, session isolation, identity.
- [Running AI agents in sandboxes with Microsoft Execution Containers](https://www.infoworld.com/article/4215416/running-ai-agents-in-sandboxes-with-microsoft-execution-containers.html), InfoWorld, September 3, 2026: lifecycle, preview status at 0.8.0.

The PowerShell cmdlets, parameters, attributes and protocol extensions named in this document are proposals; none exists today. Existing PowerShell features it builds on are `Import-PSSession`, PSRP over standard I/O (`pwsh -ServerMode`), custom remoting transports, `LocationChangedAction`, and language modes.
