# Dot-sourced by ImportModule.Tests.ps1 and AutoLoading.Tests.ps1, after ProxyTest.ps1: modules on PSModulePath that note
# when their code runs in this process, some of which ask for containment.
$script:oldModulePath = $env:PSModulePath
$script:mods = Join-Path $TestRoot path
# Only these and PowerShell's own: the engine lists the commands of every module on the path, which takes long the first time.
$env:PSModulePath = $mods, (Join-Path $PSHOME Modules) -join [IO.Path]::PathSeparator
# Under WSL the PATH also holds the Windows folders, where looking for an unknown command takes seconds.
$script:oldPath = $env:PATH
$env:PATH = $IsWindows ? [Environment]::SystemDirectory : '/usr/local/bin:/usr/bin:/bin'
$global:MxcRanInHost = [Collections.Generic.List[string]]::new()
function New-AskModule([string] $Name, [string] $Manifest = '', [string] $Folder = $Name, [string] $Version = '1.0', [string[]] $Commands = "Get-$Name") {
    $d = Join-Path $mods $Folder; $null = New-Item -ItemType Directory -Force $d
    Set-Content "$d/$Name.psm1" "`$global:MxcRanInHost.Add('$Name'); $(($Commands | ForEach-Object { "function $_ { 'host $Name' }" }) -join '; ')"
    Set-Content "$d/$Name.psd1" "@{ RootModule = '$Name.psm1'; ModuleVersion = '$Version'; FunctionsToExport = '$($Commands -join "', '")'; $Manifest }"
    Set-Content "$d/own.json" x
    $Sessions.Metadata[$Name] = New-Metadata -Name $Name -Version $Version -Commands @($Commands | ForEach-Object { @{ name = $_; kind = 'Function'; parameters = @() } })
}
$script:asks = 'PrivateData = @{ PSData = @{ Mxc = @{ Policy = "own.json"; Required = $true } } }'
New-AskModule AskPlain
New-AskModule AskYes $asks
New-AskModule AskNoPolicy 'PrivateData = @{ PSData = @{ Mxc = @{ Required = $true } } }'
New-AskModule AskOptional 'PrivateData = @{ PSData = @{ Mxc = @{ Policy = "own.json" } } }'
New-AskModule AskNeeds 'RequiredModules = "AskYes"'
New-AskModule AskNests 'NestedModules = "AskYes"'
New-AskModule AskDeep 'RequiredModules = "AskNeeds"'
New-AskModule AskBroken 'PrivateData = @{ PSData = @{ Mxc = @{ Reqired = $true } } }'
New-AskModule AskOther
$script:askNames = 'AskPlain', 'AskYes', 'AskNoPolicy', 'AskOptional', 'AskNeeds', 'AskNests', 'AskDeep', 'AskBroken', 'AskOther', 'AskVer', 'AskTwin', 'AskTwin2'
$Policies.User['Mine'] = New-TestPolicy Mine
$Policies.User['Untrusted'] = New-TestPolicy Untrusted
function Reset-Ask {
    Get-Module $askNames -All | Microsoft.PowerShell.Core\Remove-Module -Force -ErrorAction Ignore
    Remove-Variable PSModuleMxcPolicy -Scope Global -ErrorAction Ignore
    $MxcRanInHost.Clear()
}
function Remove-Ask { Reset-Ask; $env:PSModulePath = $oldModulePath; $env:PATH = $oldPath; Remove-Variable MxcRanInHost -Scope Global -ErrorAction Ignore; Remove-TestRoot }
