BeforeAll {
    . "$PSScriptRoot/Helpers.ps1"; $hostile = Join-Path $PSScriptRoot Modules Hostile Hostile.psm1
    $flags = [Reflection.BindingFlags]'Instance,Static,Public,NonPublic'; $assembly = $remoting.GetType().Assembly
    $limitType = $assembly.GetType('Microsoft.PowerShell.Mxc.Runtime.ReceiveLimit'); $maxObject = $limitType.GetProperty('MaxObject', $flags)
    $maxUnread = $assembly.GetType('Microsoft.PowerShell.Mxc.Runtime.MxcSession').GetProperty('MaxUnread', $flags)
    $defaults = $maxObject.GetValue($null), $maxUnread.GetValue($null)
    # A fragment as bytes: ids, flags (1 first, 2 last), length, content.
    function New-Fragment([int] $Size, [int] $Flags, [long] $Number = $(if ($Flags -band 1) { 0 } else { 1 }), [long] $Object = 1) {
        $ids = foreach ($v in $Object, $Number) { $b = [BitConverter]::GetBytes($v); [array]::Reverse($b); $b }
        [byte[]]($ids + $Flags + 0, 0 + [byte]($Size -shr 8) + [byte]($Size -band 255) + @(0) * $Size)
    }
    function New-Packet([byte[]] $Bytes, [string] $Id = '00000000-0000-0000-0000-000000000000') { "<Data Stream='Default' PSGuid='$Id'>$([Convert]::ToBase64String($Bytes))</Data>" }
}
AfterAll { $maxObject.SetValue($null, $defaults[0]); $maxUnread.SetValue($null, $defaults[1]) }

Describe 'The size limit on received objects' {
    BeforeEach { $limit = $limitType.GetConstructors($flags)[0].Invoke(@(1000L, $null, $null)); $accept = { param($p) $limitType.GetMethod('Accept', $flags).Invoke($limit, @($p)) } }
    It 'is 200 MB for an object and 512 MB for what nobody has read' { $defaults | Should -Be 200MB, 512MB }
    It 'counts only what is unfinished' {
        1..20 | ForEach-Object { & $accept (New-Packet (New-Fragment 600 3)) | Should -BeTrue }
        $null = & $accept (New-Packet (New-Fragment 600 1)); $null = & $accept (New-Packet (New-Fragment 300 2)); $null = & $accept (New-Packet (New-Fragment 600 1))
        { & $accept (New-Packet (New-Fragment 600 0)) } | Should -Throw '*more than*'
    }
    It 'counts fragments that are cut anywhere, or share a packet' {
        $bytes = (New-Fragment 300 1) + (New-Fragment 300 2) + (New-Fragment 900 3)
        foreach ($cut in 1, 20, 21, 22, 321, 341, 700) { $null = & $accept (New-Packet $bytes[0..($cut - 1)]); $null = & $accept (New-Packet $bytes[$cut..($bytes.Length - 1)]) }
        { & $accept (New-Packet ((New-Fragment 600 1) + (New-Fragment 600 0))) } | Should -Throw '*more than*'
    }
    It 'adds up objects of different commands' {
        $null = & $accept (New-Packet (New-Fragment 600 1) ([guid]::NewGuid())); { & $accept (New-Packet (New-Fragment 600 1) ([guid]::NewGuid())) } | Should -Throw '*more than*'
    }
    It 'tells of each object that is complete, with its type and exactly the bytes it told of before' {
        $script:came = 0L; $script:done = [Collections.Generic.List[object]]::new()
        $limit = $limitType.GetConstructors($flags)[0].Invoke(@(1000L, [Action[long]] { param($n) $script:came += $n }, [Action[string, uint, guid, long]] { param($s, $t, $p, $n) $script:done.Add(@($s, $t, $n, $p)) }))
        $one = New-Fragment 299 1; $one[25] = 4; $one[26] = 16; $one[27] = 4; $one[45] = 7; $bytes = $one + (New-Fragment 301 2) + (New-Fragment 5 3) + (New-Fragment 100 3)
        foreach ($cut in 1, 23, 26, 28, 320, 341, 700) { $null = & $accept (New-Packet $bytes[0..($cut - 1)]); $null = & $accept (New-Packet $bytes[$cut..($bytes.Length - 1)]) }
        $done.Count | Should -Be 21; ($done | ForEach-Object { $_[2] } | Measure-Object -Sum).Sum | Should -Be $came
        for ($i = 0; $i -lt 21; $i += 3) { $done[$i][1] | Should -Be 0x41004; $done[$i][2] | Should -Be 800; $done[$i + 1][1] | Should -Be 0; $done[$i + 2][2] | Should -Be 133 }
        $done[0][0] | Should -BeLike "*PSGuid='00000000-*'"; $done[0][3] | Should -Be 00000007-0000-0000-0000-000000000000; $done[1][3] | Should -Be ([guid]::Empty)
    }
    It 'refuses a negative length and too many unfinished objects' {
        $bad = New-Fragment 0 1; $bad[17] = 255; { & $accept (New-Packet $bad) } | Should -Throw '*invalid fragment*'
        { 1..1001 | ForEach-Object { & $accept (New-Packet (New-Fragment 0 1)[0..3] ([guid]::NewGuid())) } } | Should -Throw '*too many objects*'
    }
    It 'lets no data packet through that is written another way' {
        $p = New-Packet (New-Fragment 1 3)
        foreach ($odd in $p.Replace("Stream='Default' ", "Stream='Default'  "), $p.Replace("'", '"'), $p.Replace('Default', 'Other'), $p.Replace('Default', 'PromptResponse'), $p.Replace('</Data>', ' </Data>'), "$p$p", (New-Packet @())) { & $accept $odd | Should -BeFalse }
    }
    It 'lets an acknowledgement through only when it is alone on its line' {
        $p = New-Packet (New-Fragment 1 3); $id = "PSGuid='$([guid]::Empty)'"
        foreach ($name in 'DataAck', 'CommandAck', 'CloseAck', 'SignalAck') {
            $ack = "<$name $id />"; & $accept $ack | Should -BeTrue
            foreach ($odd in "$ack$p", "$ack $p", "$ack$ack", "$ack ", "<$name $id></$name>", "<$name $id>$p</$name>", "<$name  $id />", "<$name PSGuid='x' />", "<$name $id Stream='Default' />", "$ack`n") { & $accept $odd | Should -BeFalse }
        }
        & $accept "<Close $id />" | Should -BeFalse
    }
    It 'takes the fragments of a message in order, on each stream by itself' {
        $other = [guid]::NewGuid()
        foreach ($p in (New-Packet (New-Fragment 9 1 0 5)), (New-Packet (New-Fragment 9 1 0 7) $other), (New-Packet (New-Fragment 9 0 1 5)), (New-Packet (New-Fragment 9 2 1 7) $other), (New-Packet (New-Fragment 9 2 2 5)), (New-Packet (New-Fragment 9 3 0 6))) { & $accept $p | Should -BeTrue }
    }
    # Each is what comes after a first fragment with object id 5, or with nothing before it. The engine takes most of them.
    It 'refuses <Name>' -ForEach @(
        @{ Name = 'a new message inside another'; Open = $true; Next = 9, 1, 0, 6; Say = 'begins a message inside another' }, @{ Name = 'a whole message inside another'; Open = $true; Next = 9, 3, 0, 6; Say = 'begins a message inside another' }
        @{ Name = 'the same message begun again'; Open = $true; Next = 9, 1, 0, 5; Say = 'begins a message inside another' }, @{ Name = 'a first fragment that goes on counting'; Open = $true; Next = 9, 1, 1, 5; Say = 'begins a message inside another' }
        @{ Name = 'a fragment of another message'; Open = $true; Next = 9, 0, 1, 6; Say = 'belongs to another message' }, @{ Name = 'the end of another message'; Open = $true; Next = 9, 2, 1, 6; Say = 'belongs to another message' }
        @{ Name = 'a number that comes twice'; Open = $true; Next = 9, 0, 0, 5; Say = 'number is out of order' }, @{ Name = 'a number left out'; Open = $true; Next = 9, 2, 2, 5; Say = 'number is out of order' }, @{ Name = 'a number below zero'; Open = $true; Next = 9, 2, ([long]::MinValue + 1), 5; Say = 'number is out of order' }
        @{ Name = 'a fragment of no message'; Open = $false; Next = 9, 0, 0, 5; Say = 'belongs to no message' }, @{ Name = 'an end without a beginning'; Open = $false; Next = 9, 2, 1, 5; Say = 'belongs to no message' }, @{ Name = 'a first fragment not numbered 0'; Open = $false; Next = 9, 1, 1, 5; Say = 'number is out of order' }
        @{ Name = 'object id 0'; Open = $false; Next = 9, 3, 0, 0; Say = 'object id is not valid' }, @{ Name = 'an object id below zero'; Open = $false; Next = 9, 3, 0, ([long]::MinValue + 5); Say = 'object id is not valid' }
        @{ Name = 'an unknown flag on a first fragment'; Open = $false; Next = 9, 7, 0, 5; Say = 'unknown flags' }, @{ Name = 'an unknown flag on a later fragment'; Open = $true; Next = 9, 128, 1, 5; Say = 'unknown flags' }
        @{ Name = 'an empty message'; Open = $false; Next = 0, 3, 0, 5; Say = 'length is not valid' }, @{ Name = 'an empty fragment'; Open = $true; Next = 0, 0, 1, 5; Say = 'length is not valid' }) {
        # As a packet of its own, and in the packet of the first.
        $first = New-Fragment 9 1 0 5; $bad = New-Fragment @Next
        if ($Open) { & $accept (New-Packet $first) | Should -BeTrue }
        $e = { & $accept (New-Packet $bad) } | Should -Throw "*invalid fragment*$Say*" -PassThru; $e.Exception.GetBaseException().ErrorId | Should -Be MxcProtocolError
        $limit = $limitType.GetConstructors($flags)[0].Invoke(@(1000L, $null, $null)); $before = $Open ? $first : (New-Fragment 9 3 0 4)
        { & $accept (New-Packet ($before + $bad)) } | Should -Throw "*invalid fragment*$Say*"
    }
}

Describe 'A container that writes too much' {
    # Below 10 MB: that is the engine's own limit for objects of the session itself, which would race with this one.
    BeforeAll { $maxObject.SetValue($null, 5MB); $maxUnread.SetValue($null, 30MB) }
    AfterAll { $maxObject.SetValue($null, $defaults[0]); $maxUnread.SetValue($null, $defaults[1]) }
    AfterEach { if ($s) { $s.Dispose() } }
    It 'is ended by <Name>' -ForEach @{ Name = 'an object without end'; Command = 'Write-Endless'; Say = '*object of more than 5 MB*' }, @{ Name = 'parts of a message without end'; Command = 'Send-Parts'; Say = '*more than 30 MB*' }, @{ Name = 'records that nobody reads, among small messages'; Command = 'Send-Mixed'; Say = '*more than 30 MB*' }, @{ Name = 'records that nobody reads'; Command = 'Send-Heavy'; Say = '*more than 30 MB*' } {
        $s = New-TestSession -Module $hostile; $i = Start-Stage $s (New-Stage $Command @{} Hostile); $id = $s.ProcessId
        Wait-Gone $id 20 | Should -BeTrue
        $e = (Read-All $i 10)[-1].Data; $e.ErrorId | Should -Be MxcOutputTooLarge; $e.Message | Should -BeLike $Say; $s.State | Should -Be Broken
    }
    # One object is unread at a time, however slow this side is. In all it is several times the limit.
    It 'is not ended when its output is read' {
        $s = New-TestSession -Module $hostile; $i = Start-Stage $s (New-Stage Use-Heavy @{} Hostile) -ExpectsInput; $read = 0; $r = $null
        for ($n = 0; $n -lt 100; $n++) { $i.WriteInput($n); if ($i.TryRead([ref] $r, 20000) -and $r.Kind -eq 'Output') { $read++ } }
        $i.CompleteInput(); $null = Read-All $i; $i.Dispose(); $read | Should -Be 100; $s.State | Should -Be Open
    }
    # Each call writes less than half the limit, all of them together twice the limit.
    It 'is not ended when its output is thrown away' {
        $s = New-TestSession -Module $hostile; $r = $null
        for ($n = 0; $n -lt 6; $n++) { $i = Start-Stage $s (New-Stage Write-Heavy @{ Count = 10 } Hostile); $i.TryRead([ref] $r, 20000) | Should -BeTrue; Start-Sleep -Milliseconds 300; $i.Dispose() }
        Get-Output $s (New-Stage Get-Date @{ Date = [datetime]'2020-01-01'; Format = 'yyyy' } '') | Should -Be 2020; $s.State | Should -Be Open
    }
    It 'is ended by an object without end in a session opened for remoting too' {
        $work = New-Work; $p = New-SessionPolicy; $p.ReadWritePaths.Add($work)
        $rs = $remoting.OpenRunspace((New-ServerRequest $p $work), $null, [Action[Microsoft.PowerShell.Mxc.IMxcProcess]] { param($x) $script:process = $x })
        try {
            $ps = [powershell]::Create(); $ps.Runspace = $rs
            { $ps.AddCommand('Import-Module').AddParameter('Name', $hostile).AddStatement().AddCommand('Write-Endless').Invoke() } | Should -Throw '*object of more than 5 MB*'
            Wait-Gone $process.Id | Should -BeTrue
        }
        finally { $rs.Dispose() }
    }
}

# The container's own server waits for the reader. How much it writes before it asks depends on its speed, so the limit
# that ends it is well above that here, and what it writes in all is well above the limit.
Describe 'A container whose reader is slow' {
    BeforeAll {
        $perInvocation = $assembly.GetType('Microsoft.PowerShell.Mxc.Runtime.MxcSession').GetProperty('MaxUnreadPerInvocation', $flags); $usual = $perInvocation.GetValue($null)
        $maxUnread.SetValue($null, 100MB); $perInvocation.SetValue($null, 1MB)    # less than one object takes
        $s = New-TestSession -Module $hostile, $Gadgets; $s.EnsureStarted()
        function Get-Unread { $x = $s.GetType().GetField('_server', $flags).GetValue($s); $x.GetType().GetField('_received', $flags).GetValue($x) - $x.GetType().GetField('_read', $flags).GetValue($x) }
    }
    AfterAll { $perInvocation.SetValue($null, $usual); $maxUnread.SetValue($null, $defaults[1]); $s.Dispose() }
    AfterEach { $s.State | Should -Be Open }
    It 'is 32 MB for one invocation' { $usual | Should -Be 32MB }
    It 'waits, and everything arrives' {
        $i = Start-Stage $s (New-Stage Write-Heavy @{ Count = 150 } Hostile); $before = -1
        for ($n = 0; $n -lt 60 -and (Get-Unread) -ne $before; $n++) { $before = Get-Unread; Start-Sleep -Milliseconds 700 }   # until nothing more comes
        $before | Should -BeGreaterThan 1MB; $before | Should -BeLessThan 100MB
        $all = Read-All $i 60; @($all | Where-Object Kind -eq Output).Count | Should -Be 150; $all[-1].Data | Should -BeNullOrEmpty; $i.Dispose()
    }
    It 'runs others while one waits for its reader' {
        $i = Start-Stage $s (New-Stage Write-Heavy @{ Count = 40 } Hostile); $r = $null; $n = 0
        while ($i.TryRead([ref] $r, 20000) -and $r.Kind -eq 'Output') { if (++$n % 10 -eq 1) { @(Get-Output $s (New-Stage Write-Heavy @{ Count = 3 } Hostile)).Count | Should -Be 3; Get-Output $s (New-Stage Get-Simple) | Should -Be 0 } }
        $n | Should -Be 40; $r.Kind | Should -Be Completed; $i.Dispose()
    }
    It 'finishes the one that is read when the other waits on top of it: <_>' -ForEach 'first', 'second' {
        $one = Start-Stage $s (New-Stage Write-Heavy @{ Count = 25 } Hostile); $two = Start-Stage $s (New-Stage Write-Heavy @{ Count = 25 } Hostile); Start-Sleep 1
        $read, $rest = if ($_ -eq 'first') { $one, $two } else { $two, $one }
        foreach ($x in $read, $rest) { @(Read-All $x | Where-Object Kind -eq Output).Count | Should -Be 25; $x.Dispose() }
    }
    It 'can be stopped while it waits' {
        $i = Start-Stage $s (New-Stage Write-Heavy @{ Count = 150 } Hostile); Start-Sleep 1; $i.Stop(); (Read-All $i 10)[-1].Data.ErrorId | Should -Be MxcInvocationStopped; $i.Dispose()
        Get-Output $s (New-Stage Get-Simple) | Should -Be 0
    }
}

Describe 'A pipe that fails with an error of its own kind' {
    It 'does not end this process, and the server is ended' {
        # Seen for real: the MXC SDK throws its own type when the container goes away during a write.
        Add-Type 'using System; using System.IO; public class OddStream : MemoryStream { public override void Write(byte[] b, int o, int c) => throw new NotImplementedException("odd"); public override void Write(ReadOnlySpan<byte> b) => throw new NotImplementedException("odd"); }'
        $writer = $assembly.GetType('Microsoft.PowerShell.Mxc.Runtime.MxcClientTransport').GetNestedType('LineWriter', $flags); $ended = [Threading.ManualResetEventSlim]::new()
        $w = $writer.GetConstructors($flags)[0].Invoke(@([OddStream]::new(), [Delegate]::CreateDelegate([Action], $ended, 'Set')))
        $w.WriteLine('x'); $ended.Wait(5000) | Should -BeTrue; Start-Sleep -Milliseconds 200; $w.Dispose()
    }
}

Describe 'Sharing a session' {
    It 'never gives a caller a session looser than it asked for' {
        $p = New-SessionPolicy
        function Get-Shared([hashtable] $Set = @{}) { $o = [Microsoft.PowerShell.Mxc.MxcSessionOptions]::new(); foreach ($k in $Set.Keys) { $o.$k = $Set[$k] }; $sessions.GetOrCreate($p, $o) }
        $all = @((Get-Shared), (Get-Shared @{ AllowUnenforced = $true }), (Get-Shared @{ NoHostPrompt = $true }), (Get-Shared @{ AllowUnenforced = $true; NoHostPrompt = $true }))
        try {
            @($all.Id | Select-Object -Unique).Count | Should -Be 4
            (Get-Shared @{ NoHostPrompt = $true }).Id | Should -Be $all[2].Id; (Get-Shared).Id | Should -Be $all[0].Id
        }
        finally { $all.Dispose() }
    }
    It 'keeps the options a session was made with when the caller changes its object' {
        $p = New-SessionPolicy; $o = [Microsoft.PowerShell.Mxc.MxcSessionOptions]@{ NoHostPrompt = $true }; $o.ShareVariable.Add('a')
        $s = $sessions.GetOrCreate($p, $o); $o.NoHostPrompt = $false; $o.AllowUnenforced = $true; $o.ShareVariable.Add('b')
        try { $s.Options.NoHostPrompt | Should -BeTrue; $s.Options.AllowUnenforced | Should -BeFalse; $s.Options.ShareVariable | Should -Be a } finally { $s.Dispose() }
    }
}

Describe 'The count of what nobody has read' {
    It 'is back at zero when all was read, whatever came in between' {
        $s = New-TestSession -Module $hostile, $Gadgets; $s.EnsureStarted(); $f = [Reflection.BindingFlags]'Instance,NonPublic'
        try {
            $server = $s.GetType().GetField('_server', $f).GetValue($s); $value = { $server.GetType().GetField($args[0], $f).GetValue($server) }
            $null = Get-Output $s (New-Stage Write-Heavy @{ Count = 60 } Hostile); $null = Get-Output $s (New-Stage Get-Simple); $null = Invoke-Stage $s (New-Stage Get-NestedTyped @{} Hostile)
            $i = Start-Stage $s (New-Stage Write-Heavy @{ Count = 20 } Hostile); Start-Sleep 1; (& $value _received) - (& $value _read) | Should -BeGreaterThan 20MB; $i.Stop(); $null = Read-All $i; $i.Dispose()
            for ($n = 0; $n -lt 40 -and (& $value _received) -ne (& $value _read); $n++) { Start-Sleep -Milliseconds 50 }
            & $value _received | Should -Be (& $value _read); & $value _received | Should -BeGreaterThan 100MB
        } finally { $s.Dispose() }
    }
}
