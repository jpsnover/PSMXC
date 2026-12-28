# For the tests that run PowerShell in real WSL containers.
$wslcImage = 'mcr.microsoft.com/powershell:7.5-azurelinux-3.0' + ([Runtime.InteropServices.RuntimeInformation]::OSArchitecture -eq 'Arm64' ? '-arm64' : '')

# Whether MXC can make a container of that image without pulling it. Only trying tells.
function Test-WslcPwsh {
    if (-not $IsWindows -or -not (Test-Path (Join-Path $env:ProgramFiles WSL wslc.exe)) -or -not (Test-Path (Join-Path $env:LOCALAPPDATA mxc wslc-store-slots))) { return $false }
    . "$PSScriptRoot/Helpers.ps1"
    $TestDrive = Join-Path ([IO.Path]::GetTempPath()) "mxc-look-$([guid]::NewGuid())"; $null = New-Item -ItemType Directory $TestDrive
    $s = New-WslcSession (New-WslcPolicy) @()
    try { $s.EnsureStarted(); $true }
    catch { if ("$_" -match 'is cold for image') { $false } else { throw } }        # any other failure is one to see
    finally { $s.Dispose(); Remove-Item -Recurse $TestDrive }
}
function New-WslcPolicy {
    # A name of its own, which the containers of this file are known by.
    $p = New-SessionPolicy "Wsl$(Get-Random)"; $null = $p.ReadOnlyPaths.Remove($PSHOME)
    $p.Containment = 'wslc'; $p.UiInjection = $true; $p.Clipboard = 'All'; $p.ExtensionJson['wslc'] = "{`"image`":`"$wslcImage`"}"
    $p
}
function New-WslcSession($Policy, [string[]] $Module) {
    $o = [Microsoft.PowerShell.Mxc.MxcSessionOptions]::new(); $o.Dedicated = $true; $o.AllowUnenforced = $true
    $s = $sessions.GetOrCreate($Policy, $o); foreach ($m in $Module) { $s.AddModule($m) }; $s
}
# The ids of the containers that WSL runs with a folder of this file's test drive, whatever our module says of them.
function Get-WslcContainer {
    $wslc = Join-Path $env:ProgramFiles WSL wslc.exe
    foreach ($session in [regex]::Matches((& $wslc system session list | Out-String), 'mxc-wslc-daemon-[0-9a-f]+').Value) {
        $ids = @(& $wslc --session $session list --quiet --no-trunc 2>$null | Where-Object { $_ -match '^[0-9a-f]{64}$' })
        foreach ($id in $ids) {
            # One that has just gone cannot be looked at, and is none.
            $c = & $wslc --session $session inspect $id 2>$null | Out-String; if ($LASTEXITCODE -ne 0) { continue }
            if (@(($c | ConvertFrom-Json).Mounts.Source) -like "$TestDrive\*") { $id }
        }
    }
}
function Wait-WslcGone([int] $Seconds = 10) {
    for ($end = [datetime]::Now.AddSeconds($Seconds); [datetime]::Now -lt $end; Start-Sleep -Milliseconds 100) { if (@(Get-WslcContainer).Count -eq 0) { return $true } }
    $false
}
