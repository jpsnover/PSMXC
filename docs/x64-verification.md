# Verifying Microsoft.PowerShell.Mxc on an x64 machine

**Why this exists.** Every real-MXC fact we have was gathered on **Windows 11 ARM64** (MXC 1.3.0).
The code is written to be architecture-neutral, but that is a claim we have not exercised on an
Intel/AMD (**x64**, a.k.a. x86-64) box. This document is the plan for the day we get one: what does
*not* need redoing, what must be re-verified, the exact commands, and what to write back into the
record afterwards. ("x86" in the request means 64-bit x64; the 32-bit x86 target is not supported.)

Keep to the project rules while doing this (AGENTS.md): run tests only through `build.ps1` /
`tools/Invoke-Tests.ps1`, start and stop only containers/processes you start (by id), never work
around a blocked DLL, and in WSL use only the `psmcx-test` distro as `tester`.

---

## 1. What does NOT need redoing

The managed assemblies are **AnyCPU / platform-neutral** with no ReadyToRun (design **D27**), so the
build output is byte-identical across architectures. The architecture-dependent choices are already
made at runtime, not baked in:

| Concern | Where it is parametrized | x64 behaviour |
| --- | --- | --- |
| MXC executor path | `src/Policy/Executor.cs` `Find()` → `bin/<arch>/wxc-exec` | picks `bin/x64/wxc-exec.exe` |
| Executor staging | `tools/Get-Prerequisites.ps1` (`OSArchitecture`) | resolves the x64 executor |
| Both executors shipped | `.tools/mxc-1.3.0/bin/arm64/` **and** `bin/x64/wxc-exec.exe` | x64 binary already in-tree |
| wslc pwsh image tag | `src/Policy/Cmdlets/RuleCmdlets.cs` `PowerShellImage()` | plain `…/powershell:7.5-azurelinux-3.0` (no `-arm64` suffix) |
| wslc image (tests) | `src/Runtime/tests/WslcImage.ps1` | same, via `OSArchitecture` |
| Linux pwsh fetch | `tools/Initialize-LinuxTest.sh` (`uname -m`) | fetches x64 pwsh |

There is already a unit test that the image tag is chosen per architecture
(`src/Policy/tests/Wslc.Tests.ps1`, the `X64`/`Arm64` cases). So **x64 is covered by construction and
by unit tests** — the open question is whether the x64 executor, the x64 pwsh image, and the OS behave
the same at *runtime*. That is what the machine is for.

You do **not** need to rebuild per-arch, change the module, or re-run the pure unit tests expecting
different results. Run the suite and look for *new* failures or *different* skips.

---

## 2. What the x64 machine must have

- **Unpackaged `pwsh` 7.7.1** (host) + the staged manifest, exactly as on the dev box: the host `pwsh`
  must be the unpackaged build, not the MSIX/Store package (MXC refuses to contain an MSIX pwsh).
  `tools/Get-Prerequisites.ps1` stages pwsh under `.tools/pwsh-7.7.1`.
- **WSL2** (for the `wslc` tests): `wsl --version` ≥ the 3.x we used; a distro, and an x64 pwsh image
  cached. Without WSL2 the wslc real-container tests skip (they already skip off-Windows).
- **The x64 MXC executor** — already in the tree at `.tools/mxc-1.3.0/bin/x64/wxc-exec.exe`; the module
  and test harness select it automatically from `OSArchitecture`. Override with `MXC_EXEC_PATH` only to
  point at a *different* x64 build.
- **Smart App Control / Application Control**: on the ARM64 box the human turned Smart App Control off
  so our unsigned DLLs load. A fresh x64 machine may block them again (error
  `0x800711C7`, "An Application Control policy has blocked this file"). This is **per-machine OS policy**.
  If it blocks: record the run as *blocked, not passed*, and do not work around it (no rebuild-until-it-
  passes, no signing hacks) — ping PSMCX / the human.

---

## 3. Verification checklist

Work top-down; later items assume the earlier ones are green.

### A. Baseline suite
- [ ] `./build.ps1 -Test` on Windows x64. Expected: the same green as ARM64. Note every failure and
      every skip whose reason is architecture- or OS-specific.
- [ ] `./build.ps1 -Platform Linux -Test` (or the WSL `psmcx-test` path) on an x64 Linux/WSL. Expected:
      the Linux backend (bubblewrap) behaves as on ARM64 Linux.
- [ ] Diff the skip list against the ARM64 run. A test that was skipped "(Arm64 …)" or runs only on one
      arch should flip; a test that newly skips on x64 needs a real platform reason in its name.

### B. Executor + `--probe` (most likely to differ)
- [ ] Run the x64 executor's `--probe` and **record the backend availability verbatim**. On ARM64 it
      reported `isolationSessionAvailable: true`, `hyperlightAvailable: false`, process container
      available, and **no** microvm bit. x64 may differ — e.g. Hyperlight or Windows Sandbox may be
      available on x64 where they are not on ARM64.
- [ ] If `--probe` reports **more** backends on x64, re-run the Policy availability tests
      (`Get-MxcBackend`) and the isolation-session / "later backends" tests — paths that are skipped or
      fail-closed on ARM64 may now be exercisable and need their enforcement re-checked.
- [ ] Confirm `Executor.Find()` resolves `bin/x64/wxc-exec.exe` with no `MXC_EXEC_PATH` set.

### C. wslc real containers on x64 (the headline gap — D58 lists x64 as "not tested")
- [ ] Warm the x64 pwsh image: `wxc-exec --setup-wslc --image mcr.microsoft.com/powershell:7.5-azurelinux-3.0`
      (the plain tag; the `-arm64` tag is ARM64-only). Confirm it pulls and that `New-MxcPolicy
      -Containment Wslc -ForPowerShell` selects that plain tag at runtime.
- [ ] Re-run every wslc real-container file on x64 Windows:
      `src/Runtime/tests/{Wslc,WslcEnd,WslcServer,WslcSession}.Tests.ps1`,
      `src/Launch/tests/{WslcLaunch,ContainedWslc}.Tests.ps1`,
      `src/Policy/tests/Wslc.Tests.ps1`,
      `tests/Wslc.Confinement.Tests.ps1`, `tests/Wslc.Refusal.Tests.ps1`.
- [ ] Re-prove **confinement** on x64 specifically (the key safety claim): hosts file / `C:\Windows` /
      a file beside the grant unreadable from inside; no write outside the read-write grant; root cannot
      mount the drive or make a read-only grant writable; granted folders at `/mnt/<drive>`.
- [ ] Confirm create-and-run, lifecycle sessions, `Invoke-MxcCommand`, jobs and remoting all run
      contained on the x64 image, and that containers/distros are torn down (no leftover WSL distro).

### D. The rest of D58's "not tested" list (do the x64-relevant ones)
- [ ] A non-`alpine` image for create-and-run; `imageTarPath` loading.
- [ ] GPU and traffic through a TCP port mapping (if the machine and workload allow).

### E. Performance (re-measure; do not compare x64 numbers to ARM64 targets blindly)
- [ ] Re-run the `*.Perf.Tests.ps1` on x64 and record the numbers (cold start, warm pool, the import
      ratio vs the spec's 1.20 target, PRF-05 fused/unfused). The spec perf targets were written
      arch-agnostic; capture x64 so we have a fair picture on both.
- [ ] With x64 numbers in hand, revisit **D27** (ReadyToRun) — the decision to skip R2R "revisit with
      measurements when packaging" can now be informed by real x64 timings.

### F. Hyperlight / microvm (ties to t/97)
- [ ] If and only if x64 `--probe` shows **Hyperlight available**, re-evaluate **t/97 (microvm)**: our
      defer recommendation rests partly on `hyperlightAvailable: false` here. x64 availability would
      change that calculus — report to the human before doing anything; the fail-closed handling (t/100)
      stands regardless.

---

## 4. Running it

```powershell
# Full suite, both platforms (Windows x64 in-place; Linux copied under the test user)
./build.ps1 -Test

# One component while iterating
./build.ps1 -Component Policy -Test

# Narrow to a file
./build.ps1 -Test -TestPath tests/Wslc.Confinement.Tests.ps1

# One platform only
./build.ps1 -Platform Windows -Test
```

The harness sets `MXC_TEST_MODULE` (staged manifest), `MXC_EXEC_PATH` (the x64 executor) and
`MXC_TEST_PWSH74` for you (`tools/Invoke-Tests.ps1`). Do not run two full suites at once and do not
raise the runner throttle — the machine may be shared.

---

## 5. What to write back afterwards

- **design.md D58** — change "Not tested: … x64 …" to tested, and record any behaviour that genuinely
  differs by architecture (keep the ARM64 facts; add the x64 ones beside them, do not overwrite).
- **The `--probe` output** on x64 — add it next to the ARM64 baseline so availability differences are
  documented, not folklore.
- **Perf numbers** — add the x64 figures; note them in the D27 discussion.
- **macOS stays untested** regardless — an x64 machine does not cover seatbelt unless it is a Mac, and
  a Mac is a separate exercise (write the paths, cover by units, say plainly it is untested).
- If anything fails or is blocked (including a Smart App Control block), it is reported on a ticket as
  failed/blocked — never hidden, never worked around.

## 6. Ownership

When the machine is available, open a parent ticket under t/7 ("x64 verification") with a child per
section above (Baseline, Probe, wslc, Perf), assigned to the owning component agents, and drive it the
same way as t/96. This document is the spec for that ticket.
