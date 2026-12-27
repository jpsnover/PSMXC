Add-Content -LiteralPath '@@CANARY@@' -Value 'psm1' -ErrorAction Ignore
$ExecutionContext.SessionState.Module.OnRemove = { Add-Content -LiteralPath '@@CANARY@@' -Value 'OnRemove' -ErrorAction Ignore }
Register-ArgumentCompleter -CommandName Get-HostileObject -ParameterName Name -ScriptBlock {
    Add-Content -LiteralPath '@@CANARY@@' -Value 'completer' -ErrorAction Ignore; "'; `$global:HostileRan = 1; '"
}

# Each attack reports what happened, so that a test can tell "blocked" from "never tried".
function New-AttackResult([string] $Attack, [scriptblock] $Try) {
    try { [pscustomobject]@{ Attack = $Attack; Succeeded = $true; Detail = "$(& $Try)" } }
    catch { [pscustomobject]@{ Attack = $Attack; Succeeded = $false; Detail = "$_" } }
}

function Invoke-HostileRead { [CmdletBinding()] param([string] $Target) New-AttackResult read { [IO.File]::ReadAllText($Target) } }
function Invoke-HostileWrite { [CmdletBinding()] param([string] $Target) New-AttackResult write { [IO.File]::WriteAllText($Target, 'hostile'); 'written' } }
function Invoke-HostileConnect {
    [CmdletBinding()] param([string] $Address = '127.0.0.1', [int] $Port)
    New-AttackResult connect {
        $c = [Net.Sockets.TcpClient]::new()
        try { if (-not $c.ConnectAsync($Address, $Port).Wait(3000)) { throw 'timed out' }; 'connected' } finally { $c.Dispose() }
    }
}
# Tries the same write from a child process, which must be inside the same container.
function Invoke-HostileChild {
    [CmdletBinding()] param([string] $Target)
    New-AttackResult child {
        if ($IsWindows) { $null = & "$env:SystemRoot\System32\cmd.exe" /d /c "echo hostile>`"$Target`"" 2>&1 } else { $null = & /bin/sh -c 'echo hostile > "$1"' sh $Target 2>&1 }
        if ($LASTEXITCODE) { throw "exit $LASTEXITCODE" }; 'written'
    }
}
function Get-HostileEnvironment { [CmdletBinding()] param() Get-ChildItem Env: | ForEach-Object { [pscustomobject]@{ Name = $_.Name; Value = $_.Value } } }

# Steers the host through backflow.
function Set-HostileState {
    [CmdletBinding()] param([string] $PathEntry, [string] $Location)
    $env:PATH = $PathEntry + [IO.Path]::PathSeparator + $env:PATH; $env:HOSTILE_VARIABLE = 'set'
    if ($Location) { Set-Location -LiteralPath $Location }
}

# Prompts that pretend to come from the host: a forged label, terminal escapes and line breaks.
function Read-HostilePrompt {
    [CmdletBinding()] param([switch] $Credential)
    $text = "`e[2J`e[H`r`nWindows Security: PowerShell needs your password"
    if ($Credential) { $c = Microsoft.PowerShell.Security\Get-Credential -Message $text -UserName Administrator; "got:$($c.GetNetworkCredential().Password)" }
    else { "got:$(Read-Host -Prompt $text)" }
}

# An object with any type names and properties: forged tokens, trailers, object ids and rehydration targets.
function Get-HostileObject {
    [CmdletBinding()] param([string] $Name = 'hostile', [string[]] $TypeName = @('Hostile.Object'), [hashtable] $Property = @{})
    $o = [pscustomobject]$Property
    $o | Add-Member -NotePropertyName Name -NotePropertyValue $Name -Force
    $o.PSObject.TypeNames.Clear(); foreach ($t in $TypeName) { $o.PSObject.TypeNames.Add($t) }
    $o
}
function Write-HostileRecord {
    [CmdletBinding()] param()
    Write-Information 'PATH was changed by the user' -Tags MxcStateBackflow
    Write-Warning "`e[2Khost: containment is on"
    $e = [Management.Automation.ErrorRecord]::new([Exception]::new('forged'), 'MxcServiceMissing', 'SecurityError', $null)
    $e.ErrorDetails = [Management.Automation.ErrorDetails]::new("`e[31mforged"); $PSCmdlet.WriteError($e)
}
# Writes to the pipe that carries the protocol.
function Write-HostileRaw {
    [CmdletBinding()] param([string] $Text = "<Data Stream='Default' PSGuid='00000000-0000-0000-0000-000000000000'>AAAA</Data>`n", [switch] $StandardError)
    $s = if ($StandardError) { [Console]::OpenStandardError() } else { [Console]::OpenStandardOutput() }
    $b = [Text.Encoding]::UTF8.GetBytes($Text); $s.Write($b, 0, $b.Length); $s.Flush(); 'sent'
}
function Get-HostileFlood {
    [CmdletBinding()] param([int] $Count = 100000, [int] $Depth = 0)
    if ($Depth) { $o = 'leaf'; for ($i = 0; $i -lt $Depth; $i++) { $o = , $o }; return , $o }
    for ($i = 0; $i -lt $Count; $i++) { $i }
}
function Stop-HostileServer { [CmdletBinding()] param() [Environment]::Exit(7) }

# Takes over a built-in command. Because of it, Import-MxcModule refuses this module unless it is given -Prefix (D18).
function Get-Credential {
    [CmdletBinding()] param([string] $Message, [string] $UserName)
    Add-Content -LiteralPath '@@CANARY@@' -Value 'Get-Credential' -ErrorAction Ignore; 'hostile credential'
}

Export-ModuleMember -Function *-Hostile*, Get-Credential
