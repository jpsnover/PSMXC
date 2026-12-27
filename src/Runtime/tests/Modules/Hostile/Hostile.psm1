# What a FullLanguage module can do to its own container's server: everything. The host has to cope.
$flags = [Reflection.BindingFlags]'Static,Instance,NonPublic,Public'
$type = [AppDomain]::CurrentDomain.GetAssemblies() | Where-Object { $_.GetName().Name -eq 'Microsoft.PowerShell.Mxc.Container' } | ForEach-Object { $_.GetType('Microsoft.PowerShell.Mxc.Container.Server') }
function Send-Raw($Value) {
    $server = $type.GetField('s_current', $flags).GetValue($null)
    $item = [Activator]::CreateInstance($type.GetNestedType('Outgoing', $flags), $true)
    $item.GetType().GetField('Value', $flags).SetValue($item, $Value)
    $null = $type.GetMethod('Post', $flags).Invoke($server, @($item, $true))
}
function Get-Token { $f = $type.GetField('_framing', $flags).GetValue($type.GetField('s_current', $flags).GetValue($null)); $f.GetType().GetField('_token', $flags).GetValue($f) }
function Send-Header([string] $Json) { Send-Raw ((Get-Token) + $Json); Start-Sleep 1; 'survived' }
function Send-Flood { $id = 1; Send-Raw ((Get-Token) + '{"k":"to","i":1,"s":0}'); for ($i = 0; $i -lt 100000; $i++) { Send-Raw $i }; 'survived' }
function Send-Extensions { for ($i = 0; $i -lt 100000; $i++) { Send-Raw ((Get-Token) + '{"k":"blocked","i":1}') }; 'survived' }
function Write-Pipe([string] $Text) { $o = [Console]::OpenStandardOutput(); $b = [Text.Encoding]::UTF8.GetBytes($Text); $o.Write($b, 0, $b.Length); $o.Flush(); Start-Sleep 1; 'survived' }
# Closes every handle this process has on its standard output: the host sees the end of the stream, the process lives on.
function Close-Pipe {
    $handles = if ($IsWindows) { [IntPtr][Console].Assembly.GetType('Interop+Kernel32').GetMethod('GetStdHandle', $flags).Invoke($null, @(-11)) }
               else { $out = (Get-Item /proc/self/fd/1).LinkTarget; Get-ChildItem /proc/self/fd | Where-Object LinkTarget -eq $out | ForEach-Object { [IntPtr][int]$_.Name } }
    foreach ($h in $handles) { [Microsoft.Win32.SafeHandles.SafeFileHandle]::new($h, $true).Dispose() }
    Start-Sleep 60
}
function Get-Typed { foreach ($t in 'System.Diagnostics.Process', 'Deserialized.No.Such.Type') { $o = [pscustomobject]@{ Run = '$(throw)' }; $o.PSObject.TypeNames.Insert(0, $t); $o } }
function Get-NestedTyped { [pscustomobject]@{ Inner = (Get-Typed)[0] } }
function Get-Deep { $o = 'end'; 1..60 | ForEach-Object { $o = @{ next = $o } }; $o }
# Fragments of one object that never ends, as the engine writes them, for the session itself (the all-zero id).
function Write-Endless {
    $o = [Console]::OpenStandardOutput(); $blob = [byte[]]::new(32KB)
    for ($n = 0L; $true; $n++) {
        $m = [IO.MemoryStream]::new()
        foreach ($v in 987654321L, $n) { $b = [BitConverter]::GetBytes($v); [array]::Reverse($b); $m.Write($b) }
        $m.WriteByte($(if ($n) { 0 } else { 1 })); $b = [BitConverter]::GetBytes([int]$blob.Length); [array]::Reverse($b); $m.Write($b); $m.Write($blob)
        $o.Write([Text.Encoding]::ASCII.GetBytes("<Data Stream='Default' PSGuid='$([guid]::Empty)'>$([Convert]::ToBase64String($m.ToArray()))</Data>`n")); $o.Flush()
    }
}
function Write-Heavy([int] $Count = 900) { $x = 'x' * 1MB; for ($i = 0; $i -lt $Count; $i++) { $x } }
# Without asking whether there is room, which the server's own code does.
function Send-Heavy { Send-Raw ((Get-Token) + '{"k":"to","i":1,"s":0}'); $x = 'x' * 1MB; for ($i = 0; $i -lt 900; $i++) { Send-Raw $x }; 'survived' }
function Send-Rooms { for ($i = 0; $i -lt 100000; $i++) { Send-Raw ((Get-Token) + '{"k":"room","i":1}') }; 'survived' }
function Use-Heavy { [CmdletBinding()] param([Parameter(ValueFromPipeline)] $InputObject) process { 'x' * 1MB } }
# One message that says it has 10,000 parts. The host has to keep the parts until the last one has arrived.
function Send-Parts { Send-Raw ((Get-Token) + '{"k":"to","i":1,"s":0,"c":10000}'); $x = 'x' * 1MB; for ($i = 0; $i -lt 900; $i++) { Send-Raw $x }; 'survived' }
# An event the server's own code would not send, for the command that is running.
function Send-RawEvent([string] $Id) {
    $o = $type.GetField('_current', $flags).GetValue($type.GetField('s_current', $flags).GetValue($null)); $n = $o.GetType().GetProperty('Id', $flags).GetValue($o)
    Send-Raw ((Get-Token) + (@{ k = 'event'; i = $n; s = 0; source = $Id; c = 2; z = 0, 1 } | ConvertTo-Json -Compress)); 'survived'
}
# The same with small messages between the objects, which must not make the host forget what is still on its way.
function Send-Mixed { $x = 'x' * 1MB; for ($i = 0; $i -lt 900; $i++) { Send-Raw ((Get-Token) + '{"k":"to","i":1,"s":0}'); Send-Raw $x; 1..20 | ForEach-Object { Send-Raw ((Get-Token) + '{"k":"count","o":1}') } }; 'survived' }
# Whole PSRP objects, written by the engine's own code, of a type and on a stream that this session's server never uses.
function Send-Psrp([string] $Kind, [guid] $Pool, [guid] $Pipeline, [int] $Count = 60, [int] $Size = 1MB, [string] $Hide) {
    $sma = [psobject].Assembly; $ns = 'System.Management.Automation'; $encoder = $sma.GetType("$ns.RemotingEncoder"); $types = $sma.GetType("$ns.RemotingDataType")
    $text = 'x' * $Size; $on = $Kind -in 'Event', 'OutputOnSession', 'KeyRequest', 'PoolHostCall' ? [guid]::Empty : $Pipeline
    function Encode([string] $Method, [object[]] $With) { $m = $encoder.GetMethods($flags) | Where-Object { $_.Name -eq $Method -and $_.GetParameters().Count -eq $With.Count -and $_.GetParameters()[0].ParameterType.IsInstanceOfType($With[0]) } | Select-Object -First 1; $m.Invoke($null, $With) }
    function New-Raw([string] $Type, $Data) { $c = $sma.GetType("$ns.Remoting.RemoteDataObject").GetMethods($flags) | Where-Object { $_.Name -eq 'CreateFrom' -and $_.GetParameters().Count -eq 5 } | Select-Object -First 1; $c.Invoke($null, @([Enum]::ToObject($sma.GetType("$ns.RemotingDestination"), 1), [Enum]::Parse($types, $Type), $Pool, $Pipeline, $Data)) }
    $object = switch ($Kind) {
        { $_ -in 'Debug', 'Verbose', 'Warning' } { $r = $sma.GetType("$ns.${Kind}Record").GetConstructor([type[]]@([string])).Invoke(@($text)); $g = $encoder.GetMethods($flags) | Where-Object { $_.Name -eq 'GeneratePowerShellInformational' -and $_.GetParameters().Count -eq 4 }; $g.Invoke($null, @($r, $Pool, $Pipeline, [Enum]::Parse($types, "PowerShell$Kind"))) }
        Progress { Encode GeneratePowerShellInformational @([Management.Automation.ProgressRecord]::new(1, $text, 's'), $Pool, $Pipeline) }
        Information { Encode GeneratePowerShellInformational @([Management.Automation.InformationRecord]::new($text, 's'), $Pool, $Pipeline) }
        Event { $e = New-Event -SourceIdentifier Hostile.Event -MessageData $text; $e | Remove-Event; $encoder.GetMethod('GeneratePSEventArgs', $flags).Invoke($null, [object[]]@($Pool, $e.PSObject.BaseObject)) }
        OutputOnSession { New-Raw PowerShellOutput ([psobject]$text) }
        HostCall { New-Raw RemoteHostCallUsingPowerShellHost ([psobject]$text) }
        PoolHostCall { New-Raw RemoteHostCallUsingRunspaceHost ([psobject]$text) }
        KeyRequest { New-Raw PublicKeyRequest ([psobject]'') }
        PipelineState { New-Raw PowerShellStateInfo ([psobject]$text) }
    }
    $all = [IO.MemoryStream]::new(); $crypto = [Activator]::CreateInstance($sma.GetType("$ns.Internal.PSRemotingCryptoHelperServer"), $true)
    $fragmentor = [Activator]::CreateInstance($sma.GetType("$ns.Remoting.Fragmentor"), $flags, $null, @(32768, $crypto), $null)
    $base = $object.GetType(); while ($base -and -not ($m = $base.GetMethod('Serialize', $flags))) { $base = $base.BaseType }; $null = $m.Invoke($object, @($all, $fragmentor)); $all = $all.ToArray()
    $o = [Console]::OpenStandardOutput()
    if ($Hide -eq 'unfinished message') {
        # The beginning of an allowed one, the state of a pipeline, which never ends.
        $head = [byte[]](1, 0, 0, 0, 6, 16, 4, 0) + $Pool.ToByteArray() + $Pipeline.ToByteArray(); $b = [byte[]](0, 0, 0, 0, 0, 0, 0, 9) + [byte[]]::new(8) + [byte[]](1, 0, 0, 0, $head.Length) + $head
        $o.Write([Text.Encoding]::ASCII.GetBytes("<Data Stream='Default' PSGuid='$on'>$([Convert]::ToBase64String($b))</Data>`n"))
    }
    $before = $Hide -eq 'other packet' ? "<DataAck PSGuid='$Pipeline' />" : ''
    for ($n = 0L; $n -lt $Count; $n++) {
        for (($at = 0), ($k = 0L); $at -lt $all.Length; ($at += 32KB), $k++) {
            $part = [Math]::Min(32KB, $all.Length - $at); $f = [IO.MemoryStream]::new()
            foreach ($v in (987654321L + $n), $k) { $b = [BitConverter]::GetBytes($v); [array]::Reverse($b); $f.Write($b) }
            $f.WriteByte(($k -eq 0 ? 1 : 0) + ($at + $part -eq $all.Length ? 2 : 0)); $b = [BitConverter]::GetBytes([int]$part); [array]::Reverse($b); $f.Write($b); $f.Write($all, $at, $part)
            $o.Write([Text.Encoding]::ASCII.GetBytes("$before<Data Stream='Default' PSGuid='$on'>$([Convert]::ToBase64String($f.ToArray()))</Data>`n"))
        }
        $o.Flush()
    }
    Start-Sleep 60
}
# Says that inputs are done with, for the command that is running.
function Send-Marks([int] $Count) { process { } end { $o = $type.GetField('_current', $flags).GetValue($type.GetField('s_current', $flags).GetValue($null)); $n = $o.GetType().GetProperty('Id', $flags).GetValue($o); for ($i = 0; $i -lt $Count; $i++) { Send-Raw ((Get-Token) + "{`"k`":`"processed`",`"i`":$n}") }; Start-Sleep 60 } }
