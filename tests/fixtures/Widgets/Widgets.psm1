# Fixture. It must also load and work in ConstrainedLanguage (spec example 5). There a script module may not define classes,
# create [pscustomobject] literals, or call methods of $PSCmdlet, not even ShouldProcess, so those calls check the mode first.
$script:Full = $ExecutionContext.SessionState.LanguageMode -eq 'FullLanguage'

function New-Record([string] $Type, $Property) { New-Object PSObject -Property $Property | Add-Member -TypeName $Type -PassThru }

$script:Store = @(
    New-Record Widgets.Widget ([ordered]@{ Name = 'w-alpha'; Id = [guid]'00000000-0000-0000-0000-000000000001'; Size = 3;  Color = 'Red';   Tags = @('a', 'b') })
    New-Record Widgets.Widget ([ordered]@{ Name = 'w-beta';  Id = [guid]'00000000-0000-0000-0000-000000000002'; Size = 7;  Color = 'Blue';  Tags = @() })
    New-Record Widgets.Widget ([ordered]@{ Name = 'w-gamma'; Id = [guid]'00000000-0000-0000-0000-000000000003'; Size = 12; Color = 'Green'; Tags = @('c') })
    New-Record Widgets.Widget ([ordered]@{ Name = 'gizmo';   Id = [guid]'00000000-0000-0000-0000-000000000004'; Size = 5;  Color = 'Red';   Tags = @() })
)

function Get-Widget {
    <#
    .SYNOPSIS
        Gets widgets.
    .DESCRIPTION
        Gets widgets from the module's own store, or from the JSON files under a path.
    .PARAMETER Name
        Name of the widget. Wildcards are allowed.
    .EXAMPLE
        Get-Widget -Name w*

        Gets every widget whose name starts with w.
    #>
    [CmdletBinding(DefaultParameterSetName = 'ByName')]
    [OutputType('Widgets.Widget')]
    [Alias('gwid')]
    param(
        [Parameter(ParameterSetName = 'ByName', Position = 0, ValueFromPipeline)] [SupportsWildcards()] [string[]] $Name = '*',
        [Parameter(ParameterSetName = 'ById', Mandatory)] [guid] $Id,
        [Parameter(ParameterSetName = 'ByPath', Mandatory)] [string] $Path
    )
    process {
        if ($PSCmdlet.ParameterSetName -eq 'ById') { $script:Store | Where-Object Id -EQ $Id; return }
        if ($PSCmdlet.ParameterSetName -eq 'ByPath') {
            Get-ChildItem -Path $Path -Filter *.json -File | ForEach-Object {
                $w = Get-Content -LiteralPath $_.FullName -Raw | ConvertFrom-Json
                New-Record Widgets.Widget ([ordered]@{ Name = $w.Name; Id = [guid]$w.Id; Size = [int]$w.Size; Color = $w.Color; Tags = @($w.Tags) })
            }
            return
        }
        foreach ($n in $Name) {
            $found = @($script:Store | Where-Object Name -Like $n)
            Write-Verbose "Get-Widget: '$n' matched $($found.Count)"
            if (-not $found -and $n -notmatch '[*?[]') {
                Write-Error -Message "No widget is named '$n'." -ErrorId WidgetNotFound -Category ObjectNotFound -TargetObject $n
            }
            $found
        }
    }
}

function Update-Widget {
    <#
    .SYNOPSIS
        Changes the size of a widget and passes it on.
    #>
    [CmdletBinding()] [OutputType('Widgets.Widget')]
    param([Parameter(Mandatory, ValueFromPipeline)] $InputObject, [ValidateRange(1, 100)] [int] $Size = 1)
    process { $InputObject.Size = $Size; $InputObject }
}

function Set-Widget {
    <#
    .SYNOPSIS
        Changes the color of a widget and passes it on.
    #>
    [CmdletBinding(SupportsShouldProcess)] [OutputType('Widgets.Widget')]
    param(
        [Parameter(Mandatory, ValueFromPipeline)] $InputObject,
        [ValidateSet('Red', 'Green', 'Blue')] [string] $Color = 'Red',
        [ConsoleColor] $Highlight
    )
    process { if ($script:Full ? $PSCmdlet.ShouldProcess($InputObject.Name, 'Set color') : -not $WhatIfPreference) { $InputObject.Color = $Color; $InputObject } }
}

function Export-Widget {
    <#
    .SYNOPSIS
        Writes widgets to a JSON file and emits one summary.
    #>
    [CmdletBinding(SupportsShouldProcess)] [OutputType('Widgets.ExportSummary')]
    param([Parameter(ValueFromPipeline)] $InputObject, [string] $Path)
    begin { $all = @() }
    process { if ($null -ne $InputObject) { $all += $InputObject } }
    end {
        if ($PSBoundParameters.Keys -contains 'Path') {
            if (-not ($script:Full ? $PSCmdlet.ShouldProcess($Path, 'Export') : -not $WhatIfPreference)) { return }
            Write-Verbose "Exporting $($all.Count) widgets to $Path"
            ConvertTo-Json -InputObject @($all | Select-Object Name, Id, Size, Color, Tags) -Depth 4 | Set-Content -LiteralPath $Path
        }
        New-Record Widgets.ExportSummary ([ordered]@{ Count = $all.Count; Path = $Path; Names = @($all | ForEach-Object Name) })
    }
}

function Remove-Widget {
    <#
    .SYNOPSIS
        Asks through ShouldProcess, then through ShouldContinue unless -Force. It removes nothing.
    #>
    [CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'High')]
    param([Parameter(Mandatory, Position = 0)] [string] $Name, [switch] $Force)
    if ($PSCmdlet.ShouldProcess($Name, 'Remove')) {
        if ($Force -or $PSCmdlet.ShouldContinue("Really remove $Name?", 'Remove widget')) { "removed $Name" }
    }
}

function Get-WidgetState {
    <#
    .SYNOPSIS
        Reports the state the module sees: location, environment, preferences, culture and console width.
    #>
    [CmdletBinding()] param([string[]] $Variable = @('WIDGET_MODE', 'WIDGET_PROFILE'), [string[]] $GlobalVariable = @())
    $environment = @{}; foreach ($v in $Variable) { $environment[$v] = (Get-Item -LiteralPath "Env:$v" -ErrorAction Ignore).Value }
    $globals = @{}; foreach ($v in $GlobalVariable) { $globals[$v] = Get-Variable -Name $v -Scope Global -ValueOnly -ErrorAction Ignore }
    New-Record Widgets.State ([ordered]@{
        ProcessId = $PID; Location = "$(Get-Location -PSProvider FileSystem)"
        ProcessDirectory = if ($script:Full) { [Environment]::CurrentDirectory }
        LanguageMode = "$($ExecutionContext.SessionState.LanguageMode)"
        Environment = $environment; Globals = $globals
        ErrorAction = "$ErrorActionPreference"; Verbose = "$VerbosePreference"; Debug = "$DebugPreference"
        Information = "$InformationPreference"; Warning = "$WarningPreference"; Progress = "$ProgressPreference"
        WhatIf = [bool]$WhatIfPreference; Confirm = "$ConfirmPreference"
        Culture = (Get-Culture).Name; UICulture = (Get-UICulture).Name; Width = $Host.UI.RawUI.BufferSize.Width
        OutputEncoding = if ($script:Full) { [Console]::OutputEncoding.WebName }
    })
}

function Write-WidgetStream {
    <#
    .SYNOPSIS
        Writes one record to every stream, and optionally ends with a terminating error.
    #>
    [CmdletBinding()] param([string] $Tag = 'x', [switch] $Throw)
    Write-Output "output $Tag"
    Write-Error -Message "error $Tag" -ErrorId WidgetError -Category InvalidData -TargetObject $Tag
    Write-Warning "warning $Tag"
    Write-Verbose "verbose $Tag"
    Write-Debug "debug $Tag"
    Write-Information "information $Tag" -Tags "widget-$Tag"
    Write-Progress -Activity "progress $Tag" -Status working -PercentComplete 50
    Write-Progress -Activity "progress $Tag" -Completed
    if ($Throw) { throw "terminating $Tag" }
    Write-Output "end $Tag"
}

function Read-WidgetHost {
    <#
    .SYNOPSIS
        Prompts for text or for a credential.
    #>
    [CmdletBinding()] param([string] $Prompt = 'Widget name', [switch] $Credential)
    if ($Credential) { $c = Get-Credential -Message $Prompt; "credential:$($c.UserName)" } else { "read:$(Read-Host -Prompt $Prompt)" }
}

function Invoke-WidgetNative {
    <#
    .SYNOPSIS
        Runs a native command that exits with a given code.
    #>
    [CmdletBinding()] param([int] $ExitCode = 0)
    if ($IsWindows) { & "$env:SystemRoot\System32\cmd.exe" /d /c "echo native&exit $ExitCode" } else { & /bin/sh -c "echo native; exit $ExitCode" }
}

function Enter-WidgetShell {
    <#
    .SYNOPSIS
        Changes environment variables and the location, as a developer-shell module does.
    #>
    [CmdletBinding()] param([hashtable] $Environment = @{}, [string] $Location)
    foreach ($k in $Environment.Keys) { Set-Item -LiteralPath "Env:$k" -Value $Environment[$k] }
    if ($Location) { Set-Location -LiteralPath $Location }
    'entered'
}

function Invoke-WidgetScript {
    <#
    .SYNOPSIS
        Runs a script block once for each input object.
    #>
    [CmdletBinding()] param([Parameter(Mandatory, Position = 0)] [scriptblock] $ScriptBlock, [Parameter(ValueFromPipeline)] $InputObject)
    process { $InputObject | ForEach-Object $ScriptBlock }
}

function Get-WidgetSequence {
    <#
    .SYNOPSIS
        Emits numbers one at a time. When stopped early it appends "stopped after N" to StopFile.
    #>
    [CmdletBinding()] param([int] $Count = 10, [int] $DelayMilliseconds = 0, [int] $PayloadBytes = 0, [string] $StopFile)
    $sent = 0; $payload = 'x' * $PayloadBytes
    try {
        while ($sent -lt $Count) {
            $sent++
            if ($PayloadBytes) { New-Record Widgets.Payload ([ordered]@{ Index = $sent; Payload = $payload }) } else { $sent }
            if ($DelayMilliseconds) { Start-Sleep -Milliseconds $DelayMilliseconds }
        }
        $done = $true
    }
    finally { if (-not $done -and $StopFile) { Add-Content -LiteralPath $StopFile -Value "stopped after $sent" } }
}

function Send-WidgetEvent {
    <#
    .SYNOPSIS
        Raises an engine event.
    #>
    [CmdletBinding()] param([string] $SourceIdentifier = 'Widgets.Changed', $MessageData = 'changed')
    $null = New-Event -SourceIdentifier $SourceIdentifier -MessageData $MessageData
}

function Get-WidgetOption {
    <#
    .SYNOPSIS
        Has a dynamic parameter, -Depth, that exists only when -Kind is Deep.
    #>
    [CmdletBinding()] param([Parameter(Mandatory, Position = 0)] [ValidateSet('Flat', 'Deep')] [string] $Kind)
    dynamicparam {
        if ($Kind -eq 'Deep') {
            $all = New-Object System.Management.Automation.RuntimeDefinedParameterDictionary
            $attributes = New-Object 'System.Collections.ObjectModel.Collection[System.Attribute]'
            $attributes.Add((New-Object System.Management.Automation.ParameterAttribute))
            $all.Add('Depth', (New-Object System.Management.Automation.RuntimeDefinedParameter Depth, ([int]), $attributes))
            $all
        }
    }
    process { "$Kind/$($PSBoundParameters['Depth'])" }
}

function Test-WidgetLive {
    <#
    .SYNOPSIS
        Tells whether the input is the module's own live object or a copy that crossed the boundary.
    #>
    [CmdletBinding()] param([Parameter(Mandatory, ValueFromPipeline)] $InputObject)
    process {
        # A change to a live object shows in the store; a change to a copy does not.
        $old = $InputObject.Size; $InputObject.Size = -1
        $live = [bool]($script:Store | Where-Object { $_.Id -eq $InputObject.Id -and $_.Size -eq -1 })
        $InputObject.Size = $old
        New-Record Widgets.Liveness ([ordered]@{ Name = $InputObject.Name; Live = $live; TypeName = $InputObject.PSObject.TypeNames[0] })
    }
}

Export-ModuleMember -Function *-Widget* -Alias gwid
