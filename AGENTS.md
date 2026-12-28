# PSMCX

We implement `spec/PowerShell and Microsoft Execution Containers (MXC) specification.md` as the PowerShell
module `Microsoft.PowerShell.Mxc`. Read the spec sections your ticket names and `docs/design.md` before coding:
design.md records what we verified on real MXC and where it overrides the spec.

## Layout and ownership

One role per component folder: `src/Policy`, `src/Runtime`, `src/Proxy`, `src/Fusion`, `src/Launch`, `tests`.
Everything else (`src/Contracts`, `module`, `build.ps1`, `tools`, `docs`) is PSMCX's. A component references only
Contracts and reaches the others through `MxcServices.Get<T>()`. It registers its own service from an
`IModuleAssemblyInitializer`. Need a contract changed? Ping PSMCX with the exact signature and why.

## Cross-platform

Everything must work on Windows, Linux and macOS. The human develops on Windows 11; Linux is tested in WSL.

- Build once on Windows (the assemblies are platform-neutral); `-Test` runs the tests on Windows and in the WSL
  distro `psmcx-test` at the same time. A ticket is not done until both pass. `-Platform Linux` picks one.
- macOS can't be run here. Write its paths, cover its logic with unit tests, and say plainly it is untested.
- No P/Invoke or Windows-only API without an OS check and a working alternative. Use `Path.Combine`, compare
  paths with the OS's case rule, and never hard-code `\`, `C:`, `.exe`, `;` or `LOCALAPPDATA`.
- Per-OS backend facts are in design.md. What a backend can't enforce is reported and fails closed.
- Skipping a test on one OS needs a real platform reason, stated in the test name.
- In WSL use only the `psmcx-test` distro, as user `tester`.

## Build and test


- `./build.ps1 -Component Policy -Test` builds and tests one component; it is safe beside other agents.
- `./build.ps1 -Test` runs everything. Add `-TestPath <file>` to narrow while iterating.
- Test files run in parallel, each in its own process. Split slow tests into several independent files so they
  overlap; no test may depend on another file, a fixed temp path, a fixed port or the real user policy store.
- Run tests only through `build.ps1` or `tools/Invoke-Tests.ps1`. Pester's own cleanup of `TestDrive` deletes files through
  links, also outside `TestDrive`; our runner doesn't enter links. A test never makes a link to a whole disk or to a folder
  of the user, because a test that is ended early leaves it behind.
- Files that measure time are named `*.Perf.Tests.ps1` and run last, alone. Aim for a full run of about a minute.
- A test file that runs longer than 5 minutes is ended and reported as failed. Give a test that waits its own limit.
- End only processes you started, by process id. A name pattern (`pkill -f`) also hits other agents' runs.
- Never run two full suites at once, and don't raise the runner's throttle: other agents share this machine.
- The host `pwsh` here is an MSIX package, which MXC refuses to contain. Tests run in an unpackaged
  `pwsh` 7.7.1 with `$env:MXC_TEST_MODULE` (staged manifest) and `$env:MXC_EXEC_PATH` (this OS's MXC executor) set.
- The human turned Smart App Control off, so Windows should no longer block our unsigned DLLs. If one is blocked again ("An
  Application Control policy has blocked this file", 0x800711C7), ping PSMCX and record the run as blocked, not passed. Never
  change that setting or work around a block, for example by rebuilding until a file gets through.

## Rules

- **Fail closed.** No code path may fall back to an uncontained launch. A test double for the launcher lives in
  test code only, never in a shipped assembly.
- **The host never runs or parses as code anything that came from a container.**
- Errors follow **`docs/error-messages.md`**. Recover first (retry a transient failure, fall back, or accept partial
  results); if you can't, the error carries a stable ErrorId and says the **Goal**, the **Problem** with the actual
  values (path, id, status), and the **Next steps** (a concrete action, never "try again"/"contact support"). A refused
  launch has the policy as TargetObject and names the field. Keep the caught exception as `inner`; never an empty catch
  or a bare-string throw; WARN which fallback was taken and why; summarise per-item failures for batch work; never put a
  secret in a message or log.
- C# cmdlets, .NET 8, warnings are errors, PowerShell 7.4 API surface. Comment-based or MAML help is Tests' job.
- Unit tests for your component are yours, in `src/<Component>/tests/*.Tests.ps1`. Every behaviour the spec states
  for your component has a test, including its error cases. Anything that claims containment is tested in a real
  container, not with the double. A skipped or weakened test is reported on the ticket, never hidden.
- Don't commit, push, or publish. PSMCX commits a ticket's files when it is finished; name them if they are outside your folder. Stop any container or process you start.

## Finishing a ticket

Comment on it: what was built, the exact test command with its pass/fail/skip counts, deviations from the spec,
and anything not done. Set it `Done` only when its acceptance list passes, then ping PSMCX.
