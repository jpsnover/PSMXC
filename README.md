# PSMXC: Microsoft Execution Containers for PowerShell

`psmxc` is a PowerShell module that makes a
[Microsoft Execution Containers (MXC)](https://github.com/microsoft/mxc) policy an ordinary PowerShell object, and uses
it to run programs, script blocks, jobs, sessions and whole modules inside a container that the operating system
enforces.

```powershell
$work = (New-Item -ItemType Directory ./work -Force).FullName

$policy = New-MxcPolicy -Name Build -ForPowerShell |
    Add-MxcFileRule -ReadWrite $work

Set-Location $work
Invoke-MxcCommand -MxcPolicy $policy { "Hello from $PID" }
```

The script block runs in a separate `pwsh` inside a container. It can write to `work`, it has no network, and it
reaches only the files the policy grants plus what the operating system lets every container read.

> **Status:** an early implementation (version 0.1.1) of the
> [specification](spec/PowerShell%20and%20Microsoft%20Execution%20Containers%20%28MXC%29%20specification.md), built on
> MXC 1.3.0. It needs no change to the PowerShell engine. It is on the PowerShell Gallery as `psmxc`
> (`Install-PSResource psmxc`; with `Install-Module`, add `-AllowClobber`). The Gallery package has no microVM runtime;
> for microVM containment, build from source.

## Contents

- [What you get](#what-you-get)
- [Requirements](#requirements)
- [Getting started](#getting-started)
- [Writing a policy](#writing-a-policy)
- [Running things contained](#running-things-contained)
- [Contained modules](#contained-modules)
- [Platforms and backends](#platforms-and-backends)
- [Security: what is and is not guaranteed](#security-what-is-and-is-not-guaranteed)
- [Cmdlet reference](#cmdlet-reference)
- [Development](#development)

## What you get

- **Policies as objects.** Build, validate, merge, save and learn MXC policies with cmdlets, without writing JSON by
  hand. MXC JSON files can be read and written.
- **Contained launch.** `Start-Process`, `Start-Job`, `Invoke-Command`, `New-PSSession`, `Enter-PSSession` and native
  commands can take a policy.
- **Contained modules.** `Import-Module -MxcPolicy` runs the real module in a `pwsh` inside a container and gives you
  a proxy module that you call as usual. Location, environment variables and preference variables are kept in step.
- **Pipeline fusion.** `Invoke-MxcPipeline` and contained proxies can run a whole pipeline inside the container, so
  that only its output crosses the boundary.
- **Fail closed.** If a backend cannot enforce part of a policy, the launch is refused and the error names the field.
  `-AllowUnenforced` accepts some such gaps; it does not lift every refusal.

## Requirements

| | |
| --- | --- |
| PowerShell | 7.4 or later |
| To build | .NET SDK able to target .NET 8 |
| Windows | Windows 11. Tested on ARM64 and x64 |
| Linux | Bubblewrap. Network rules also need `slirp4netns`, `iptables` and related tools. Tested on Ubuntu in WSL |
| macOS | Seatbelt. **Written but never run** |
| WSL containers (optional) | Windows with a WSL that ships `wslc.exe` |
| MicroVMs (optional) | Windows x64 with Windows Hypervisor Platform; build the module on such a machine |

On Windows, MXC cannot contain a Microsoft Store (MSIX) build of PowerShell. Install PowerShell from the MSI or zip
package, or point `MXC_PWSH_PATH` at an unpackaged `pwsh` folder.

## Getting started

```powershell
git clone https://github.com/jpsnover/psmxc
cd psmxc
$manifest = ./build.ps1 | Select-Object -Last 1   # the last line of output is the module manifest path
Import-Module $manifest
```

The build downloads the pinned MXC executor, two unpackaged PowerShell versions and Pester, and checks what it
downloads.

Checking a policy and probing the machine use the MXC executor. Point the module at the one the build downloaded:

```powershell
# Windows. Use arm64 instead of x64 on ARM.
$env:MXC_EXEC_PATH = (Resolve-Path ./.tools/mxc-1.3.0/bin/x64/wxc-exec.exe).Path
Get-MxcBackend
```

On Linux the file is `lxc-exec`, and on macOS `mxc-exec-mac`, in the same folder. Launching does not need this
variable. The module never searches `PATH` for the executor, because a container might have written a program there.

## Writing a policy

A new policy denies file access beyond the system's baseline, and denies all network traffic. You add what is needed.

```powershell
$repo = (Get-Location).Path
$out  = (New-Item -ItemType Directory ./out -Force).FullName

$policy = New-MxcPolicy -Name BuildTools -ForPowerShell |
    Add-MxcFileRule -ReadOnly $repo |
    Add-MxcFileRule -ReadWrite $out |
    Add-MxcNetworkRule -Egress -Allow -Cidr 140.82.112.0/20 -Protocol Tcp -Port 443 |
    Set-MxcEnvironmentRule -Deny '*TOKEN*', '*SECRET*', '*KEY*'

$policy | Test-MxcPolicy              # what would this backend not enforce?
$policy | Register-MxcPolicy          # save it under its name
$policy | Export-MxcPolicy ./build.mxc.json
```

| Cmdlet | Use |
| --- | --- |
| `New-MxcPolicy -ForPowerShell` | Grants what `pwsh` needs to start |
| `New-MxcPolicy -ForModule <name>` | Grants what a module needs to load |
| `Merge-MxcPolicy` | Intersects or unions policies; a merge never weakens a deny |
| `Invoke-MxcLearning` | Runs code and records what it was denied (Windows process container only) |
| `Update-MxcPolicy` | Turns those records into rules |

Rules that are easy to trip over:

- `Add-MxcNetworkRule -HostName` resolves the name when you add the rule. The container is held to those addresses, so
  build the policy again when they change.
- A rule whose path goes through a link inside a folder that the same policy makes writable is refused.
- Do not give one policy a rule below a folder that another policy's container may write.

## Running things contained

```powershell
# A program. The current location must be granted by the policy, or give -WorkingDirectory.
Start-Process pwsh -ArgumentList '-NoProfile', '-Command', 'Get-Date' -MxcPolicy $policy -Wait -NoNewWindow

# A native command, with its exit code in $LASTEXITCODE
Invoke-MxcNative -MxcPolicy $policy pwsh -NoProfile -Command 'exit 3'

# A script block, with a value from your session
$pattern = 'TODO'
Invoke-Command -MxcPolicy $policy { "looking for $using:pattern" }

# A background job
Start-Job -MxcPolicy $policy { 2 + 2 } | Receive-Job -Wait -AutoRemoveJob

# An interactive contained session
Enter-MxcSession $policy
```

Each built-in name behaves exactly as the original when you do not pass `-MxcPolicy`. The exception is `Start-Process`
while `$PSNativeCommandMxcPolicy` is set. A parameter that cannot be honoured under containment is an error and is
never silently ignored.

## Contained modules

```powershell
$policy = New-MxcPolicy -Name Widgets -ForPowerShell -ForModule ./Widgets |
    Add-MxcFileRule -ReadWrite $out

Import-Module ./Widgets -MxcPolicy $policy
Get-Widget | Update-Widget -Size 10       # runs in the container
```

(`Widgets` stands for your own module.) The first import generates a proxy and caches it; later imports reuse it. Use
`New-MxcProxyModule` to generate it ahead of time, `Get-MxcProxyCache` and `Clear-MxcProxyCache` to manage the cache,
`New-MxcSession` to share one container between modules, and `Set-MxcWarmPool` to keep containers ready.

What differs from an in-process module:

- Objects cross the boundary as copies, unless they can be matched to the live object kept in the container.
- A session runs one command at a time, so an unfused pipeline inside one session can deliver results late.
- Event sender and argument objects are copies.

[`docs/design.md`](docs/design.md) lists the differences in detail.

## Platforms and backends

`-Containment Process`, the default, means the lightweight process backend of the operating system.

| Backend | OS | Notes |
| --- | --- | --- |
| Process container | Windows | File rules, network rules, UI limits, denial learning |
| Bubblewrap | Linux | No UI policy and no ingress rules |
| Seatbelt | macOS | Never run |
| WSL container (`Wslc`) | Windows | Runs a Linux image. Granted folders appear under `/mnt/<drive>`. No deny inside a grant |
| Isolation session | Windows | Available in `Get-MxcBackend`, but no cmdlet here can start a command in it |
| MicroVM (`MicroVm`) | Windows x64 | **Experimental.** A Linux VM, one command at a time. No input, sessions or contained modules |
| Hyperlight, Windows Sandbox | | **Not supported.** A policy naming them is refused |

`Get-MxcBackend` reports what this machine has and what each backend can enforce.

### WSL containers

MXC does not download an image while the policy denies outbound traffic. Store the image first, or give a tar file.

```powershell
# x64. On ARM64 the PowerShell image tag ends in -arm64.
& $env:MXC_EXEC_PATH --setup-wslc --image mcr.microsoft.com/powershell:7.5-azurelinux-3.0 --wslc-daemon-slots 4

$linux = New-MxcPolicy -Containment Wslc -ForPowerShell | Add-MxcFileRule -ReadWrite $out
Set-Location $out
Invoke-MxcCommand -MxcPolicy $linux { uname -a }
```

`--wslc-daemon-slots` also fills the separate stores that sessions use. `Set-MxcWslcConfig` sets the image, CPU,
memory, GPU, image tar file and TCP port mappings.

### MicroVMs

A microVM runs a Linux command in its own virtual machine. MXC marks this backend experimental.

```powershell
$vm = New-MxcPolicy -Containment MicroVm | Add-MxcFileRule -ReadWrite $out
Set-Location $out
Invoke-MxcNative -MxcPolicy $vm uname -sr
```

- Only `Invoke-MxcNative` and `Start-MxcProcess` work. A microVM takes no standard input, so piping into it,
  `Invoke-Command`, jobs, sessions and contained modules are refused.
- It cannot run Windows programs.
- `Set-MxcMicroVmConfig` sets the image and memory. The first launch downloads the image, even when the policy denies
  outbound traffic.

## Security: what is and is not guaranteed

The boundary is enforced by the operating system through MXC, and each backend has its own limits. Within that:

**Guaranteed by this module**

- No code path falls back to an uncontained launch when a contained one was asked for explicitly.
- The host never runs or parses as code anything that came out of a container.
- A part of a policy that a backend cannot enforce is reported, and the launch is refused.

**Not guaranteed**

- A microVM or WSL container that may write a folder can leave links there. When it ends, the module removes new links
  that lead outside the folder, and warns. While it runs, or if PowerShell is closed first, don't follow what is in that
  folder from WSL. Links made on Linux and macOS have not been looked at.

- `$PSNativeCommandMxcPolicy` is a convenience. If other code in your session replaces PowerShell's command lookup
  hook, a native command can run **uncontained** with no error. Use `Invoke-MxcNative` or `Start-MxcProcess` when
  containment must hold.
- Module containment rules and the built-in proxies are defaults, not a barrier against your own script. `using module`,
  runspaces that have not loaded this module (`Start-ThreadJob`, `ForEach-Object -Parallel`) and the fully qualified
  `Microsoft.PowerShell.Core\Import-Module` load a module uncontained.
- A container that is still running can change the links under a folder it may write while another launch is being
  checked.
- On a Linux disk that ignores case, such as a Windows drive in WSL, some deny rules cannot be enforced, and the launch
  is refused unless you pass `-AllowUnenforced`.

## Cmdlet reference

Use `Get-Help <name> -Full` for parameters and examples.

| Area | Cmdlets |
| --- | --- |
| Policy | `New-MxcPolicy`, `Add-MxcFileRule`, `Add-MxcNetworkRule`, `Set-MxcUiRule`, `Set-MxcEnvironmentRule`, `Set-MxcWslcConfig`, `Test-MxcPolicy`, `Merge-MxcPolicy`, `Update-MxcPolicy` |
| Policy storage | `Export-MxcPolicy`, `Import-MxcPolicy`, `Register-MxcPolicy`, `Get-MxcPolicy`, `Unregister-MxcPolicy` |
| Launch | `Start-MxcProcess`, `Start-MxcJob`, `Invoke-MxcCommand`, `Invoke-MxcNative`, `Enter-MxcSession`, `Invoke-MxcLearning` |
| Built-in names with `-MxcPolicy` | `Start-Process`, `Start-Job`, `Invoke-Command`, `New-PSSession`, `Enter-PSSession`, `Import-Module`, `Install-PSResource` |
| Sessions and containers | `New-MxcSession`, `Get-MxcContainer`, `Stop-MxcContainer`, `Set-MxcWarmPool`, `Measure-MxcStartup`, `Get-MxcBackend` |
| Proxies and fusion | `Import-MxcModule`, `New-MxcProxyModule`, `Get-MxcProxyCache`, `Clear-MxcProxyCache`, `Invoke-MxcPipeline`, `Trace-MxcFusion` |

## Development

```
src/Contracts   shared interfaces; components reach each other only through these
src/Policy      policy model, validation, storage, policy cmdlets
src/Runtime     launcher, sessions, remoting transport, warm pool
src/Proxy       proxy generation, cache, contained import
src/Fusion      pipeline fusion
src/Launch      process, job, command, native and learning cmdlets
module          exported cmdlet list
tests           cross-component, example, security and performance tests
docs            design record and verification plans
spec            the specification
```

```powershell
./build.ps1 -Component Policy -Test                 # one component
./build.ps1 -Test                                   # everything (on Windows: Windows and Linux)
./build.ps1 -Platform Windows -Test                 # one platform
./build.ps1 -Test -TestPath tests/Help.Tests.ps1    # one file
```

Run tests only through `build.ps1` or `tools/Invoke-Tests.ps1`: they stop Pester's cleanup from deleting files through
links.

On Windows, the Linux tests run in a dedicated WSL distro. Create it once:

```powershell
wsl --install Ubuntu-26.04 --name psmcx-test --no-launch
```

Tests that need a WSL container are skipped until the images are stored (see [WSL containers](#wsl-containers); the
tests also use `alpine:latest`).

Contributor rules are in [`AGENTS.md`](AGENTS.md). [`docs/design.md`](docs/design.md) records what was verified against
real MXC and where the implementation departs from the specification.
