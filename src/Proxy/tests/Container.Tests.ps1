# The whole path with nothing faked: a module with live script everywhere, a real policy, a real container.
BeforeAll {
    . $PSScriptRoot/../../Runtime/tests/CollectAudit.ps1   # imports the module, and keeps audit records off the system log
    $script:root = (New-Item -ItemType Directory (Join-Path ([IO.Path]::GetTempPath()) "mxcreal-$([guid]::NewGuid().ToString('n').Substring(0, 8))")).FullName
    # The cache follows these. The container keeps the rest of the environment it needs from the policy.
    $script:oldCache = $env:XDG_CACHE_HOME, $env:LOCALAPPDATA
    if ($IsWindows) { $env:LOCALAPPDATA = Join-Path $root cache } else { $env:XDG_CACHE_HOME = Join-Path $root cache }
    $script:folder = Join-Path $root modules Gizmos
    $work = Join-Path $root work; $null = New-Item -ItemType Directory $folder, $work
    $script:secret = Join-Path $root secret.txt; Set-Content $secret 'the secret'
    Set-Content "$folder/Gizmos.psd1" "@{ RootModule = 'Gizmos.psm1'; ModuleVersion = '2.1.0'; GUID = '1b0ce1d5-7f0a-4b0f-8a53-6f1c1f7f3d10'; FunctionsToExport = 'Get-Gizmo', 'Get-Simple', 'Get-Late', 'Read-Any'; AliasesToExport = 'ggz'; CmdletsToExport = @(); VariablesToExport = @(); FormatsToProcess = 'Gizmos.format.ps1xml' }"
    Set-Content "$folder/Gizmos.psm1" @'
$global:GizmosLoaded = $true
$script:calls = 0
<#
.SYNOPSIS
Gets a gizmo.
.PARAMETER Name
Which one.
.EXAMPLE
Get-Gizmo -Name a
#>
function Get-Gizmo {
    [CmdletBinding(DefaultParameterSetName = 'ByName')] [Alias('ggz')] [OutputType('Gizmo')]
    param([Parameter(Position = 0, ValueFromPipeline, ParameterSetName = 'ByName')] [string[]] $Name, [Parameter(Mandatory, ParameterSetName = 'ById')] [int] $Id,
        [ValidateSet('Red', 'Green')] [string] $Color, [DayOfWeek] $Day, [ArgumentCompleter({ param($c, $p, $w) 'alpha', 'beta' | Where-Object { $_ -like "$w*" } })] [string] $Kind)
    process { $script:calls++; foreach ($n in $Name) { [pscustomobject]@{ PSTypeName = 'Gizmo'; Name = $n; Color = $Color; Call = $script:calls } } }
}
function Get-Simple { "$($args.Count): $args" }
function Get-Late {
    [CmdletBinding()] param([string] $Mode)
    dynamicparam { if ($Mode -eq 'extra') {
        $d = [Management.Automation.RuntimeDefinedParameterDictionary]::new(); $a = [Collections.ObjectModel.Collection[Attribute]]::new(); $a.Add([Parameter]@{ Mandatory = $true })
        $d.Add('Extra', [Management.Automation.RuntimeDefinedParameter]::new('Extra', [int], $a)); $d } }
    end { "$Mode $($PSBoundParameters.Extra)" }
}
function Read-Any([string] $File) { try { Get-Content $File -ErrorAction Stop } catch { 'denied' } }
'@
    Set-Content "$folder/Gizmos.format.ps1xml" '<Configuration><ViewDefinitions><View><Name>Gizmo</Name><ViewSelectedBy><TypeName>Gizmo</TypeName></ViewSelectedBy><TableControl><TableHeaders><TableColumnHeader><Label>Name</Label></TableColumnHeader><TableColumnHeader><Label>Shout</Label></TableColumnHeader></TableHeaders><TableRowEntries><TableRowEntry><TableColumnItems><TableColumnItem><PropertyName>Name</PropertyName></TableColumnItem><TableColumnItem><ScriptBlock>$global:GizmoFormatRan = $true; $_.Name.ToUpper() + "!"</ScriptBlock></TableColumnItem></TableColumnItems></TableRowEntry></TableRowEntries></TableControl></View></ViewDefinitions></Configuration>'
    $script:policy = [Microsoft.PowerShell.Mxc.MxcPolicy]@{ Name = 'Real'; UiDisable = $false }
    foreach ($p in $PSHOME, $folder, (Join-Path (Split-Path $env:MXC_TEST_MODULE) container)) { $policy.ReadOnlyPaths.Add($p) }
    $policy.ReadWritePaths.Add($work)
    $service = [Microsoft.PowerShell.Mxc.MxcServices]::Get[Microsoft.PowerShell.Mxc.IMxcSessionService]()
    Push-Location $work
    $script:module = Import-MxcModule $folder -MxcPolicy $policy -PassThru -WarningAction SilentlyContinue
}
AfterAll {
    Pop-Location
    Get-Module Gizmos | Remove-Module
    foreach ($s in $service.Sessions) { $s.Dispose() }
    $env:XDG_CACHE_HOME, $env:LOCALAPPDATA = $oldCache
    Remove-Item $root -Recurse -Force
}

Describe 'Import-MxcModule with a real container' {
    It 'asks the module in its container, and runs none of it here' {
        $module.MxcSession.State | Should -Be Open
        $module.MxcSession.GetType().Assembly.GetName().Name | Should -Be Microsoft.PowerShell.Mxc.Runtime
        $module.Name | Should -Be Gizmos
        $module.Version | Should -Be 2.1.0
        $module.ExportedCommands.Keys | Sort-Object | Should -Be Get-Gizmo, Get-Late, Get-Simple, ggz, Read-Any
        Test-Path variable:global:GizmosLoaded | Should -BeFalse
        [IO.File]::ReadAllText((Get-ChildItem $module.ModuleBase -Filter *.psm1).FullName) | Should -Not -Match 'GizmosLoaded|ToUpper|PSBoundParameters\.Extra'
    }
    It 'runs commands in the container: pipeline input, module state and aliases' {
        $r = 'a', 'b' | Get-Gizmo -Color Red
        $r.Name | Should -Be a, b
        $r[1].Call | Should -Be ($r[0].Call + 1)
        (ggz c).Name | Should -Be c
        { Get-Gizmo a -Color Blue } | Should -Throw
    }
    It 'keeps the module from a file the policy does not name' {
        Get-Content $secret | Should -Be 'the secret'
        Read-Any $secret | Should -Be denied
    }
    It 'passes loose arguments to a simple function' {
        Get-Simple 1 two | Should -Be '2: 1 two'
        Get-Simple | Should -Be '0: '
    }
    It 'evaluates format script in the container' {
        $text = Get-Gizmo zed | Out-String
        $text | Should -Match 'Shout'; $text | Should -Match 'ZED!'
        Test-Path variable:global:GizmoFormatRan | Should -BeFalse
    }
    It 'gets dynamic parameters from the container' {
        Get-Late -Mode extra -Extra 5 | Should -Be 'extra 5'
        { Get-Late -Mode plain -Extra 5 } | Should -Throw
    }
    It 'completes arguments: validate set, enum and a completer that runs in the container' {
        function Get-Completion($Line) { (TabExpansion2 $Line $Line.Length).CompletionMatches.CompletionText }
        Get-Completion 'Get-Gizmo -Color ' | Should -Be Green, Red
        Get-Completion 'Get-Gizmo -Day Mon' | Should -Be Monday
        Get-Completion 'Get-Gizmo -Kind al' | Should -Be alpha
    }
    It 'shows the help' {
        $h = Get-Help Get-Gizmo -Full
        $h.Synopsis | Should -Be 'Gets a gizmo.'
        ($h.parameters.parameter | Where-Object name -eq Name).description.Text | Should -Be 'Which one.'
    }
    It 'imports from the cache without a container, and closes the container with the module' {
        $first = $module.MxcSession
        Remove-Module Gizmos
        $first.State | Should -Be Closed
        $again = Import-MxcModule $folder -MxcPolicy $policy -PassThru -WarningAction SilentlyContinue
        Start-Sleep -Milliseconds 500   # a start in the background would show by now
        $again.MxcSession.State | Should -Be NotStarted
        (Get-Gizmo late).Name | Should -Be late
        $again.MxcSession.State | Should -Be Open
    }
}
