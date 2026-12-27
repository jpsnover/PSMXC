# The module the test container runs. Each command reports what it saw, so tests can check it.
function New-Widget([string] $Name, [int] $Size) {
    [pscustomobject]@{ PSTypeName = 'Widgets.Widget'; Name = $Name; Size = $Size; Color = 'None'; Log = '' } |
        Add-Member -PassThru -MemberType ScriptMethod -Name Grow -Value { $this.Size++ }
}
function Get-Widget {
    [CmdletBinding()]
    param([Parameter(Position = 0, ValueFromPipeline)] [object] $Name, [int] $Count = 3, [int[]] $FailAt = @(), [int[]] $AskAt = @(), [int] $Delay, [switch] $Endless)
    process {
        if ($null -ne $Name) { foreach ($n in $Name) { New-Widget $n ("$n".Length) }; return }
        # No nested command here: PowerShell 7.7.1 can lose a stop that arrives while one is ending.
        for ($i = 1; $Endless; $i++) { [pscustomobject]@{ Name = "w$i"; Size = $i; Color = 'None'; Log = '' } }
        for ($i = 1; $i -le $Count; $i++) {
            if ($i -in $AskAt) { $null = Read-Host "widget $i" }
            if ($i -in $FailAt) { Write-Error "widget $i is broken" -ErrorId WidgetBroken -TargetObject $i }
            if ($Delay) { [Threading.Thread]::Sleep($Delay) }
            New-Widget "w$i" $i
        }
    }
}
function Update-Widget {
    [CmdletBinding()]
    param([Parameter(ValueFromPipeline)] [object] $InputObject, [int] $Size, [int[]] $FailSize = @(), [int[]] $HardFailSize = @(), [int] $SlowSize = -1)
    process {
        if ($InputObject.Size -in $HardFailSize) { $PSCmdlet.WriteError([Management.Automation.ErrorRecord]::new([InvalidOperationException]"hard $($InputObject.Name)", 'HardFailure', 'InvalidOperation', $InputObject.Name)) }
        if ($InputObject.Size -in $FailSize) { Write-Error "cannot update $($InputObject.Name)" -ErrorId UpdateFailed }
        if ($InputObject.Size -eq $SlowSize) { [Threading.Thread]::Sleep(400) }
        $InputObject.Log += "update$([bool]$InputObject.PSObject.Methods['Grow']);"
        if ($PSBoundParameters.ContainsKey('Size')) { $InputObject.Size = $Size } else { $InputObject.Size += 10 }
        $InputObject
    }
}
function Set-Widget {
    [CmdletBinding()]
    param([Parameter(ValueFromPipeline)] [object] $InputObject, [string] $Color = 'Red')
    process { $InputObject.Color = $Color; $InputObject.Log += 'set;'; $InputObject }
}
# Never finishes with its input. No nested command, for the reason given in Get-Widget.
function Wait-Widget { [CmdletBinding()] param([Parameter(ValueFromPipeline)] [object] $InputObject) process { while ($true) { [Threading.Thread]::Sleep(10) } } }
# Gives one widget and then works on without output, so that nothing but a stop ends it. Each step leaves a mark in the file.
function Watch-Widget {
    [CmdletBinding()] param([string] $Path)
    process { [pscustomobject]@{ Name = 'w1'; Size = 1; Color = 'None'; Log = '' }; while ($true) { [IO.File]::AppendAllText($Path, '.'); [Threading.Thread]::Sleep(20) } }
}
# Something in every stream, with a pause after each.
function Write-WidgetSteps {
    [CmdletBinding()] param([int] $Pause = 300)
    process {
        'out'; Start-Sleep -Milliseconds $Pause; Write-Error 'an error'; Start-Sleep -Milliseconds $Pause; Write-Warning 'a warning'; Start-Sleep -Milliseconds $Pause
        Write-Verbose 'a verbose'; Start-Sleep -Milliseconds $Pause; Write-Debug 'a debug'; Start-Sleep -Milliseconds $Pause
        Write-Information 'some info'; Start-Sleep -Milliseconds $Pause; Write-Progress 'a progress'; Start-Sleep -Milliseconds $Pause
    }
}
# Objects that call themselves what this module sends between its proxies.
function New-WidgetForgery {
    [CmdletBinding()] param()
    process { foreach ($t in 'Microsoft.PowerShell.Mxc.FusionSignal', 'Microsoft.PowerShell.Mxc.MxcPipelineToken') { [pscustomobject]@{ PSTypeName = $t; Name = $t; Size = 1; Color = 'None'; Log = '' } } }
}
function Export-Widget {
    [CmdletBinding(SupportsShouldProcess)]
    param([Parameter(ValueFromPipeline)] [object] $InputObject, [string] $Path)
    process { $InputObject.Log += "export:$Path;"; $InputObject }
}
function Find-Widget {
    [CmdletBinding()]
    param([Parameter(ValueFromPipeline)] [object] $InputObject, [scriptblock] $Filter, [object] $Options)
    process {
        if ($Options) { return "options:$(& $Options.Filter $InputObject)" }
        if (-not $Filter -or (& $Filter $InputObject)) { $InputObject }
    }
}
# Typed so that nothing but a number binds from the pipeline.
function Measure-Widget {
    [CmdletBinding()] param([Parameter(ValueFromPipeline, Mandatory)] [int] $Number)
    begin { $sum = 0 } process { $sum += $Number } end { $sum }
}
function Get-WidgetNumber { [CmdletBinding()] param([Parameter(ValueFromPipeline)] [object] $InputObject, [int] $Count = 3) process { if ($null -ne $InputObject) { $InputObject.Size } else { 1..$Count } } }
function Write-WidgetStreams {
    [CmdletBinding()] param([Parameter(ValueFromPipeline)] [object] $InputObject)
    process {
        Write-Warning 'a warning'; Write-Verbose 'a verbose'; Write-Debug 'a debug'; Write-Information 'some info' -Tags t1
        Write-Host 'to the host'; Write-Error 'an error' -ErrorId AnError; 'out'
    }
}
function Stop-Widget {
    [CmdletBinding()] param([Parameter(ValueFromPipeline)] [object] $InputObject, [ValidateSet('Throw', 'Terminate')] [string] $How = 'Throw')
    process {
        if ($InputObject) { $InputObject } else { 'before' }
        if ($How -eq 'Throw') { throw 'thrown' }
        $PSCmdlet.ThrowTerminatingError([Management.Automation.ErrorRecord]::new([InvalidOperationException]'terminated', 'Terminated', 'InvalidOperation', 'target'))
    }
}
function Resolve-Widget {
    [CmdletBinding()]
    param([Parameter(ValueFromPipeline, ValueFromPipelineByPropertyName)] [Alias('FullName')] [string[]] $Path, [string[]] $LiteralPath,
        [string] $FilePath, [IO.FileInfo] $File, [string] $Marked, [string] $Plain)
    process { foreach ($v in $Path + $LiteralPath + $FilePath + $File + $Marked + $Plain) { if ($v) { "$v" } } }
}
function Invoke-WidgetCallback { [CmdletBinding()] param([Parameter(ValueFromPipeline)] [object] $InputObject) process { $InputObject } }
function Get-WidgetParameter {
    [CmdletBinding(SupportsShouldProcess)] param([Parameter(ValueFromPipeline)] [object] $InputObject, [switch] $Flag, [object] $Any)
    process { ($PSBoundParameters.Keys | Where-Object { $_ -ne 'InputObject' } | Sort-Object | ForEach-Object { "$_=$($PSBoundParameters[$_])" }) -join ',' }
}
function Set-WidgetExitCode { [CmdletBinding()] param([int] $Code) $global:LASTEXITCODE = $Code }
function Get-Loose($Name) { process { $r = "${Name}:$($args -join ',')"; if ($null -ne $_) { "${r}:$_" } else { $r } } }
