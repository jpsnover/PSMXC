# Install-PSResource -MxcPolicy with the shipped services and a real container. On Linux and macOS the original itself
# installs from a local repository into a temporary home. On Windows it would install into the user's Documents, so the
# stand-in takes its place there. The commands run in a process of their own, because the home is read when it starts.
BeforeAll {
    . $PSScriptRoot/RealTest.ps1
    $scenario = Join-Path $root scenario.ps1
    Set-Content $scenario @'
param($Tests, $Out)
$ErrorActionPreference = 'Stop'; $WarningPreference = 'SilentlyContinue'
. $Tests/RealTest.ps1
try {
    $r = [ordered]@{}
    $body = 'if (Test-Path variable:global:Host1) { $global:RanHere = $true }; $script:p = $PID; function Get-Fresh { "$script:p $PID" }'
    $null = New-RealModule Fresh $body Get-Fresh 'Author = "a"; Description = "d"'
    $global:Host1 = $true; $global:RanHere = $false
    if ($IsWindows) {
        $target = (New-Item -ItemType Directory (Join-Path $root installed)).FullName
        . $Tests/StandInInstaller.ps1 (Join-Path $root standin) $modules $target
        $with = @{}
    }
    else {
        $repo = New-Item -ItemType Directory (Join-Path $root repo)
        Register-PSResourceRepository -Name MxcLocal -Uri "$repo" -Trusted
        Publish-PSResource -Path (Join-Path $modules Fresh) -Repository MxcLocal
        $target = Join-Path $HOME .local/share/powershell/Modules
        $env:PSModulePath = $target, $env:PSModulePath -join [IO.Path]::PathSeparator
        $with = @{ Repository = 'MxcLocal' }
        $global:RanHere = $false   # publishing may look at the module
    }
    $policy = New-RealPolicy Fresh $target
    $item = Install-PSResource Fresh -MxcPolicy $policy -PassThru @with
    $r.Original = (Get-Module Microsoft.PowerShell.PSResourceGet).Version.ToString()
    $r.Installed = "$($item.Name) $($item.Version)"
    $r.Left = @($service.Sessions).Count
    $m = Import-Module Fresh -MxcPolicy $policy -PassThru
    $r.Path = $m.MxcSession.State.ToString()   # a proxy from the cache starts nothing
    $r.FromInstalled = [bool](Get-ChildItem $target -Recurse -Filter Fresh.psd1)
    $r.Places = Get-Fresh
    $r.State = $m.MxcSession.State.ToString()
    $r.RanHere = $global:RanHere; $r.Here = $PID
    ConvertTo-Json $r | Set-Content $Out
}
finally { Remove-RealRoot }
'@
    $out = Join-Path $root result.json
    $saved = $env:HOME, $env:XDG_DATA_HOME
    if (-not $IsWindows) { $env:HOME = (New-Item -ItemType Directory (Join-Path $root home)).FullName; $env:XDG_DATA_HOME = Join-Path $env:HOME .local/share }
    try { $log = & ([Environment]::ProcessPath) -NoProfile -NonInteractive -File $scenario $PSScriptRoot $out 2>&1 | Out-String }
    finally { $env:HOME, $env:XDG_DATA_HOME = $saved }
    if (-not (Test-Path $out)) { throw "The scenario did not finish: $log" }
    $script:r = Get-Content $out -Raw | ConvertFrom-Json
}
AfterAll { Remove-RealRoot }

Describe 'Install-PSResource -MxcPolicy in a real container' {
    It 'installs the module and ends the container it asked' {
        $r.Installed | Should -BeLike 'Fresh 1.0.0*'
        $r.FromInstalled | Should -BeTrue
        $r.Left | Should -Be 0
    }
    It 'used the original, except on Windows, where it would install into the user''s Documents' {
        if ($IsWindows) { $r.Original | Should -Be 9.9 } else { [version]$r.Original | Should -BeLessThan ([version]'9.0') }
    }
    It 'makes the first import a cache hit that starts no container' { $r.Path | Should -Be NotStarted }
    It 'never runs the module here' {
        $r.State | Should -Be Open
        $r.Places | Should -Match '^\d+ \d+$'
        $r.RanHere | Should -BeFalse
    }
}
