#requires -Version 7.4
<#
.SYNOPSIS  Builds components, stages the module, and optionally tests it.
.EXAMPLE   ./build.ps1 -Component Policy -Test     # build and test one component (safe beside other agents)
.EXAMPLE   ./build.ps1 -Test                       # everything
#>
[CmdletBinding()]
param(
    [ValidateSet('Policy', 'Runtime', 'Proxy', 'Fusion', 'Launch')] [string[]] $Component,
    [switch] $Test,
    [string[]] $TestPath,
    # Linux runs in WSL when building on Windows.
    [ValidateSet("Windows", "Linux", "MacOS")] [string[]] $Platform = ($IsWindows ? @("Windows", "Linux") : $IsMacOS ? @("MacOS") : @("Linux")),
    # Require every component to exist and export all of its cmdlets.
    [switch] $Strict
)
$ErrorActionPreference = 'Stop'
$all = 'Policy', 'Runtime', 'Proxy', 'Fusion', 'Launch'
$dotnet = (Get-Command dotnet -ErrorAction Ignore)?.Source ?? ($IsWindows ? "$env:LOCALAPPDATA/Microsoft/dotnet/dotnet.exe" : "$HOME/.dotnet/dotnet")
$tools = & "$PSScriptRoot/tools/Get-Prerequisites.ps1"
$lib = Join-Path $PSScriptRoot "out/lib"
$targets = $Component ? $Component : $all
# What each component uses at run time. A component's own test run stages only these, so another component's
# broken or blocked build can't fail it. Every other run stages everything.
$uses = @{
    Policy  = 'Policy', 'Runtime'
    Runtime = 'Policy', 'Runtime'
    Proxy   = 'Policy', 'Runtime', 'Proxy', 'Fusion'
    Fusion  = 'Policy', 'Runtime', 'Fusion'
    Launch  = 'Policy', 'Runtime', 'Launch'
}
$ownTests = -not ($TestPath | Where-Object { $_ } | Where-Object { $p = (Resolve-Path $_).Path; -not ($Component | Where-Object { $p.StartsWith((Join-Path $PSScriptRoot "src/$_/tests")) }) })
$staged = $Component -and $Test -and $ownTests ? @($Component | ForEach-Object { $uses[$_] }) : $all

# One build at a time: several agents share this tree, and every component references Contracts.
$mutex = [Threading.Mutex]::new($false, 'Local\PSMCX-build')
try { $null = $mutex.WaitOne() } catch [Threading.AbandonedMutexException] { }
try {
    foreach ($name in $targets) {
        $dir = Join-Path $PSScriptRoot "src/$name"
        if (-not (Get-ChildItem $dir -Filter *.cs -Recurse | Where-Object FullName -NotMatch '[\\/](obj|bin|tests)[\\/]')) { continue }
        & $dotnet build "$dir/$name.csproj" -c Release -o "$lib/$name" --nologo -v quiet
        if ($LASTEXITCODE) { throw "Build failed: $name" }
    }
    # A private stage per build, so a loaded DLL never blocks another build.
    $stage = Join-Path $PSScriptRoot "out/stage/$([guid]::NewGuid().ToString('n').Substring(0, 8))/psmxc"
    $null = New-Item -ItemType Directory $stage -Force
    $exports = Import-PowerShellDataFile "$PSScriptRoot/module/exports.psd1"
    $built = $all | Where-Object { $_ -in $staged -and (Test-Path "$lib/$_/Microsoft.PowerShell.Mxc.$_.dll") }
    foreach ($name in $built) {
        Copy-Item "$lib/$name/*" $stage -Recurse -Force -Exclude '*.deps.json'
        # Script, format, type and data files a component ships live in src/<name>/files.
        if (Test-Path "$PSScriptRoot/src/$name/files") { Copy-Item "$PSScriptRoot/src/$name/files/*" $stage -Recurse -Force }
    }
    if (Test-Path "$PSScriptRoot/tests/help/en-US") { Copy-Item "$PSScriptRoot/tests/help/en-US" $stage -Recurse -Force }
}
finally { $mutex.ReleaseMutex(); $mutex.Dispose() }

$manifest = @{
    Path                 = "$stage/psmxc.psd1"
    GUID                 = '5a2f7a0e-6f0f-4b52-9b1c-3f1d1c0e7a51'
    ModuleVersion        = '0.1.1'
    ReleaseNotes         = 'Fixes a host-identity environment leak in isolation_session and an empty MxcSessionBroken reason. Removes links a microVM or WSL container leaves that lead out of its folder. A microVM launch without its runtime (not included in this package) is refused with next steps.'
    Author               = 'PSMCX'
    Copyright            = 'Copyright (c) Jeffrey Snover. Licensed under the MIT License.'
    Description          = 'Microsoft Execution Containers (MXC) as first-class PowerShell objects.'
    PowerShellVersion    = '7.4'
    CompatiblePSEditions = 'Core'
    ProjectUri           = 'https://github.com/jpsnover/PSMXC'
    LicenseUri           = 'https://github.com/jpsnover/PSMXC/blob/main/LICENSE'
    Tags                 = @('MXC', 'ExecutionContainers', 'container', 'sandbox', 'isolation', 'security', 'Windows', 'Linux', 'macOS')
    NestedModules        = @($built | ForEach-Object { "Microsoft.PowerShell.Mxc.$_.dll" })
    CmdletsToExport      = @($built | ForEach-Object { $exports[$_] })
    FunctionsToExport    = @(); AliasesToExport = @(); VariablesToExport = @()
}
$formats = @(Get-ChildItem $stage -Filter *.format.ps1xml | ForEach-Object Name)
if ($formats) { $manifest.FormatsToProcess = $formats }
New-ModuleManifest @manifest

if ($Strict) {
    $missing = & $tools.Pwsh -NoProfile -Command {
        param($psd1, $names) $m = Import-Module $psd1 -PassThru
        $names | Where-Object { -not $m.ExportedCmdlets.ContainsKey($_) }
    } -args $manifest.Path, @($all | ForEach-Object { $exports[$_] })
    if ($LASTEXITCODE -or $missing) { throw "Missing cmdlets: $($missing -join ', ')" }
}

if ($Test) {
    if (-not $TestPath) {
        $TestPath = @($targets | ForEach-Object { "$PSScriptRoot/src/$_/tests" })
        if (-not $Component) { $TestPath += "$PSScriptRoot/src/Contracts/tests", "$PSScriptRoot/tests" }
    }
    $native = $IsWindows ? 'Windows' : $IsMacOS ? 'MacOS' : 'Linux'
    $testFiles = @(Get-ChildItem $TestPath -Recurse -Filter *.Tests.ps1)
    if (-not $testFiles) { throw "No tests found under $TestPath" }
    $fullTestPath = @($TestPath | ForEach-Object { (Resolve-Path $_).Path })
    # Platforms run at the same time, except for the timing tests, which run last and alone.
    $failed = foreach ($perf in $false, $true) {
        if (-not ($testFiles | Where-Object { ($_.Name -like '*.Perf.Tests.ps1') -eq $perf })) { continue }
        $Platform | ForEach-Object -ThrottleLimit ($perf ? 1 : 2) -Parallel {
            $t = $using:tools; $psd1 = ($using:manifest).Path; $scripts = "$using:PSScriptRoot/tools"
            $a = if ($_ -eq $using:native) { "$scripts/Invoke-Tests.ps1", '-ModulePath', $psd1, '-MxcExec', $t.MxcExec, '-Pester', $t.Pester, '-MinimumPwsh', $t.MinimumPwsh }
                 else { "$scripts/Test-Linux.ps1", '-Stage', (Split-Path $psd1) }
            $a += '-Path', ($using:fullTestPath -join ';')
            if ($using:perf) { $a += '-Perf' }
            $o = & $t.Pwsh -NoProfile -File @a 2>&1 | Out-String
            $code = $LASTEXITCODE
            [Console]::Out.WriteLine("=== $_$($using:perf ? ' perf' : '') (exit $code)`n$o")
            if ($code) { $_ }
        }
    }
    if ($failed) { throw "Tests failed on: $($failed -join ", ")" }
}
$manifest.Path
