#requires -Version 7.4
<# Downloads the pinned MXC executor, unpackaged PowerShell and Pester for this OS (idempotent, integrity-checked). #>
[CmdletBinding()]
param([string] $ToolsPath = (Join-Path (Split-Path $PSScriptRoot) '.tools'), [switch] $IncludeMinimumPwsh)
$ErrorActionPreference = 'Stop'; $ProgressPreference = 'SilentlyContinue'
$arch = [Runtime.InteropServices.RuntimeInformation]::OSArchitecture.ToString().ToLower()
$os, $exe, $mxcName, $ext = if ($IsWindows) { 'win', '.exe', 'wxc-exec.exe', 'zip' } elseif ($IsMacOS) { 'osx', '', 'mxc-exec-mac', 'tar.gz' } else { 'linux', '', 'lxc-exec', 'tar.gz' }
$tar = $IsWindows ? "$env:SystemRoot\System32\tar.exe" : 'tar'
$null = New-Item -ItemType Directory $ToolsPath -Force

function Install-Pwsh([string] $Version) {
    $dir = Join-Path $ToolsPath "pwsh-$Version"
    if (Test-Path "$dir/pwsh$exe") { return }
    $rel = Invoke-RestMethod "https://api.github.com/repos/PowerShell/PowerShell/releases/tags/v$Version"
    $asset = $rel.assets | Where-Object name -In "PowerShell-$Version-$os-$arch.$ext", "powershell-$Version-$os-$arch.$ext" | Select-Object -First 1
    if (-not $asset) { throw "No $os-$arch archive in PowerShell $Version" }
    $file = Join-Path $ToolsPath $asset.name
    Invoke-WebRequest $asset.browser_download_url -OutFile $file
    if ($asset.digest -and "sha256:$((Get-FileHash $file).Hash)" -ne $asset.digest) { throw "Hash mismatch for $file" }
    $null = New-Item -ItemType Directory $dir -Force
    if ($IsWindows) { Expand-Archive $file $dir -Force } else { & $tar -xzf $file -C $dir; if ($LASTEXITCODE) { throw 'tar failed' }; chmod +x "$dir/pwsh" }
    Remove-Item $file
    if ($IsWindows -and (Get-AuthenticodeSignature "$dir/pwsh.exe").Status -ne 'Valid') { throw "$dir/pwsh.exe is not validly signed" }
}

$mxcVersion = '1.3.0'; $mxc = Join-Path $ToolsPath "mxc-$mxcVersion"
$mxcExe = [IO.Path]::Combine($mxc, 'bin', $arch, $mxcName)
if (-not (Test-Path $mxcExe)) {
    $meta = Invoke-RestMethod "https://registry.npmjs.org/@microsoft/mxc-sdk/$mxcVersion"
    $tgz = Join-Path $ToolsPath 'mxc.tgz'; Invoke-WebRequest $meta.dist.tarball -OutFile $tgz
    $sha = 'sha512-' + [Convert]::ToBase64String([Convert]::FromHexString((Get-FileHash $tgz -Algorithm SHA512).Hash))
    if ($sha -ne $meta.dist.integrity) { throw 'Integrity mismatch for the MXC SDK package' }
    $null = New-Item -ItemType Directory $mxc -Force
    & $tar -xzf $tgz -C $mxc --strip-components=1
    if ($LASTEXITCODE) { throw 'tar failed' }
    Remove-Item $tgz
    if (-not (Test-Path $mxcExe)) { throw "The MXC package has no $mxcName for $arch" }
    if (-not $IsWindows) { chmod +x $mxcExe }
}
$modules = Join-Path $ToolsPath 'modules'
if (-not (Test-Path "$modules/Pester/5.7.1")) {
    $null = New-Item -ItemType Directory $modules -Force
    Save-PSResource Pester -Version 5.7.1 -Repository PSGallery -Path $modules -TrustRepository
}
Install-Pwsh 7.7.1
if ($IncludeMinimumPwsh) {
    $latest74 = (Invoke-RestMethod 'https://api.github.com/repos/PowerShell/PowerShell/releases?per_page=100').tag_name |
        Where-Object { $_ -match '^v7\.4\.\d+$' } | Sort-Object { [version]$_.Substring(1) } | Select-Object -Last 1
    if (-not $latest74) { throw 'No 7.4 release found' }
    Install-Pwsh $latest74.Substring(1)
}
[pscustomobject]@{ MxcExec = $mxcExe; Pwsh = [IO.Path]::Combine($ToolsPath, 'pwsh-7.7.1', "pwsh$exe"); Pester = "$modules/Pester/5.7.1/Pester.psd1" }
