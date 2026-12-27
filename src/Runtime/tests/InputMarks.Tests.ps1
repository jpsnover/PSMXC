# MxcInvocationContext.MarkInput: a record after each input, once the container is done with it.
BeforeAll {
    . "$PSScriptRoot/Helpers.ps1"; $marks = Join-Path $PSScriptRoot Modules Marks Marks.psm1; $hostile = Join-Path $PSScriptRoot Modules Hostile Hostile.psm1
    function Start-Marked($Session, $Stage, [bool] $Mark = $true) {
        , $Session.Invoke([Microsoft.PowerShell.Mxc.MxcStage[]]@($Stage), [Microsoft.PowerShell.Mxc.MxcInvocationContext]@{ SessionState = $ExecutionContext.SessionState; ExpectsInput = $true; MarkInput = $Mark })
    }
    # Up to and including the marker, or Completed when that comes instead. Events are named by what they leave in the queue.
    function Read-Mark($Invocation, [int] $Seconds = 20) {
        $end = [DateTime]::Now.AddSeconds($Seconds); $r = $null
        while ([DateTime]::Now -lt $end) {
            if (-not $Invocation.TryRead([ref] $r, 200)) { continue }
            if ($r.Kind -eq 'HostCall') { $r.Data.Invoke(); 'HostCall'; continue }
            if ($r.Kind -eq 'Output') { "$($r.Data)" } else { "$($r.Kind)" }
            if ($r.Kind -in 'InputProcessed', 'Completed') { return }
        }
        throw 'No marker.'
    }
}

Describe 'A call that asks for marks' {
    BeforeAll { $s = New-TestSession -Module $marks }
    AfterAll { $s.Dispose(); Get-Event | Remove-Event }
    It 'gets one after what each input caused: nothing, one, several, and for a null input' {
        $i = Start-Marked $s (New-Stage Write-Times @{} Marks)
        try {
            $i.WriteInput(0); Read-Mark $i | Should -Be InputProcessed; $i.WriteInput(1); Read-Mark $i | Should -Be 1.0, InputProcessed
            $i.WriteInput($null); Read-Mark $i | Should -Be InputProcessed; $i.WriteInput(3); Read-Mark $i | Should -Be 3.0, 3.1, 3.2, InputProcessed
            $i.CompleteInput(); Read-Mark $i | Should -Be end, Completed
        } finally { $i.Dispose() }
    }
    It 'gets them in order when several inputs were written at once' {
        $i = Start-Marked $s (New-Stage Write-Times @{} Marks)
        try { 2, 0, 1 | ForEach-Object { $i.WriteInput($_) }; Read-Mark $i | Should -Be 2.0, 2.1, InputProcessed; Read-Mark $i | Should -Be InputProcessed; Read-Mark $i | Should -Be 1.0, InputProcessed } finally { $i.Dispose() }
    }
    It 'gets it after every kind of record, events included' {
        $i = Start-Marked $s (New-Stage Write-Kinds @{} Marks)
        try { foreach ($n in 1, 2) { $i.WriteInput($n); Read-Mark $i | Should -Be Warning, Error, Information, "o$n", HostCall, InputProcessed; @(Get-Event).SourceIdentifier | Should -Contain "Marks.$n" } } finally { $i.Dispose() }
    }
    It 'gets it after more records than may be unread' {
        $i = Start-Marked $s (New-Stage Write-Times @{} Marks); try { $i.WriteInput(2500); $r = Read-Mark $i; $r.Count | Should -Be 2501; $r[-2] | Should -Be 2500.2499; $r[-1] | Should -Be InputProcessed } finally { $i.Dispose() }
    }
    It 'gets one per input of the first stage when there are several stages' {
        $i = Start-Marked $s @((New-Stage Write-Times @{} Marks), (New-Stage Write-Times @{} Marks)); try { $i.WriteInput(0); Read-Mark $i | Should -Be InputProcessed; $i.WriteInput(1); Read-Mark $i | Should -Be 1.0.0, InputProcessed } finally { $i.Dispose() }
    }
    It 'gets Completed instead when an input ends the call' {
        $i = Start-Marked $s (New-Stage Select-Two @{} Marks); try { 1, 2, 3 | ForEach-Object { $i.WriteInput($_) }; Read-Mark $i | Should -Be 1, InputProcessed; Read-Mark $i | Should -Be 2, Completed } finally { $i.Dispose() }
    }
    It 'gets it while another call waits for its reader' {
        $a = Start-Stage $s (New-Stage Write-Times @{ Value = 3000 } Marks); Start-Sleep -Milliseconds 300; $i = Start-Marked $s (New-Stage Write-Times @{} Marks)
        try { foreach ($n in 1..5) { $i.WriteInput(1); Read-Mark $i | Should -Be 1.0, InputProcessed }; @(Read-All $a).Count | Should -Be 3002 } finally { $i.Dispose(); $a.Dispose() }
    }
    It 'gets it only after a slow call that began before has ended or paused' {
        $a = Start-Stage $s (New-Stage Get-Slow @{ Count = 10; Milliseconds = 200 } Marks); $i = Start-Marked $s (New-Stage Write-Times @{} Marks); $clock = [Diagnostics.Stopwatch]::StartNew()
        try { $i.WriteInput(1); Read-Mark $i | Should -Be 1.0, InputProcessed; $clock.ElapsedMilliseconds | Should -BeGreaterThan 1000 } finally { $i.Dispose(); $a.Dispose() }
    }
    It 'gets none unless it asks' { $i = Start-Marked $s (New-Stage Write-Times @{} Marks) $false; try { $i.WriteInput(1); $i.WriteInput(0); $i.CompleteInput(); Read-Mark $i | Should -Be 1.0, end, Completed } finally { $i.Dispose() } }
}

Describe 'A container that marks <Name>' -ForEach @{ Name = 'what nobody asked for'; Mark = $false; Count = 1 }, @{ Name = 'more inputs than there were'; Mark = $true; Count = 2 } {
    It 'is ended' {
        $s = New-TestSession -Module $hostile; $i = Start-Marked $s (New-Stage Send-Marks @{ Count = $Count } Hostile) $Mark; $id = $s.ProcessId
        try { $i.CompleteInput(); (Read-All $i 20)[-1].Data.ErrorId | Should -Be MxcProtocolError; Wait-Gone $id | Should -BeTrue; $s.State | Should -Be Broken } finally { $i.Dispose(); $s.Dispose() }
    }
}
