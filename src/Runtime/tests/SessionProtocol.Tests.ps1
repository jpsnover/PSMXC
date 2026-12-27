# What the engine's remoting offers and a session does not use. The engine would keep it where nobody reads it (t/70).
BeforeAll {
    . "$PSScriptRoot/Helpers.ps1"; $hostile = Join-Path $PSScriptRoot Modules Hostile Hostile.psm1; $flags = [Reflection.BindingFlags]'Instance,Static,NonPublic,Public'
    function Start-Psrp([string] $Kind, [int] $Count, [int] $Size, [string] $Hide = '') {
        $get = { $s.GetType().GetField($args[0], $flags).GetValue($s) }
        $s.EnsureStarted(); , (Start-Stage $s (New-Stage Send-Psrp @{ Kind = $Kind; Pool = (& $get _runspace).InstanceId; Pipeline = (& $get _pipeline).InstanceId; Count = $Count; Size = $Size; Hide = $Hide } Hostile))
    }
}
Describe 'A container that uses PowerShell''s remoting for more than a session does' {
    BeforeEach { $s = New-TestSession -Module $hostile }
    AfterEach { $s.Dispose() }
    It 'is ended by the first <Kind>' -ForEach @(
        # The type in the message shows that it was this that arrived.
        @{ Kind = 'Debug'; Type = '41007' }, @{ Kind = 'Verbose'; Type = '41008' }, @{ Kind = 'Warning'; Type = '41009' }, @{ Kind = 'Progress'; Type = '41010' }, @{ Kind = 'Information'; Type = '41011' }
        @{ Kind = 'Event'; Type = '21008' }, @{ Kind = 'OutputOnSession'; Type = '41004' }, @{ Kind = 'HostCall'; Type = '41100' }, @{ Kind = 'PoolHostCall'; Type = '21100' }) {
        $i = Start-Psrp $Kind 1 10; $id = $s.ProcessId
        try { $e = (Read-All $i 15)[-1].Data; $e.ErrorId | Should -Be MxcProtocolError; $e.Message | Should -BeLike "*does not use*0x$Type*"; Wait-Gone $id | Should -BeTrue; $s.State | Should -Be Broken } finally { $i.Dispose() }
    }
    It 'cannot hide it behind an unfinished message of a type that is allowed' {
        $i = Start-Psrp Warning 1 10 'unfinished message'; $id = $s.ProcessId; $pipeline = $s.GetType().GetField('_pipeline', $flags).GetValue($s)
        try {
            for ($n = 0; $n -lt 100 -and $s.State -eq 'Open'; $n++) { Start-Sleep -Milliseconds 100 }
            $pipeline.Streams.Warning.Count | Should -Be 0; $s.State | Should -Be Broken; $e = (Read-All $i 5)[-1].Data; $e.ErrorId | Should -Be MxcProtocolError; $e.Message | Should -BeLike '*fragment*'; Wait-Gone $id | Should -BeTrue
        } finally { $i.Dispose() }
    }
    It 'cannot hide it behind another packet on the same line, which is skipped' {
        $i = Start-Psrp Warning 3 10 'other packet'; $pipeline = $s.GetType().GetField('_pipeline', $flags).GetValue($s)
        try { Start-Sleep 5; $pipeline.Streams.Warning.Count | Should -Be 0; $s.State | Should -Be Open } finally { $i.Dispose() }
    }
    It 'is ended by a state of its pipeline of 2 MB, which would not count as unread' {
        $i = Start-Psrp PipelineState 1 2MB; $id = $s.ProcessId
        try { $e = (Read-All $i 15)[-1].Data; $e.ErrorId | Should -Be MxcProtocolError; $e.Message | Should -BeLike '*about its state of more than 1 MB*'; Wait-Gone $id | Should -BeTrue } finally { $i.Dispose() }
    }
    It 'may send 100 states for each pipeline that the host starts' {
        $request = New-ServerRequest (New-SessionPolicy) (New-Work); $type = $s.GetType().Assembly.GetType('Microsoft.PowerShell.Mxc.Runtime.MxcServerProcess')
        $server = $type.GetConstructors($flags)[0].Invoke(@($request)); $type.GetProperty('MaxUnread', $flags).SetValue($server, 1000L); $id = [guid]::NewGuid()
        $send = { $type.GetMethod('Completed', $flags).Invoke($server, @("Stream='Default' PSGuid='$id'", [uint]0x41006, $id, 10L)) }
        foreach ($round in 1, 2) { $type.GetMethod('Watch', $flags).Invoke($server, @($id)); 1..100 | ForEach-Object { & $send }; $send | Should -Throw '*too many messages about its pipelines*' }
    }
    It 'is ended when it asks for the key without end' {
        $i = Start-Psrp KeyRequest 200 1; $id = $s.ProcessId
        try { $e = (Read-All $i 15)[-1].Data; $e.ErrorId | Should -Be MxcProtocolError; $e.Message | Should -BeLike '*too many messages*'; Wait-Gone $id | Should -BeTrue } finally { $i.Dispose() }
    }
}
