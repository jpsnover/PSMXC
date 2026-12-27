BeforeAll {
    . "$PSScriptRoot/Helpers.ps1"; $hostile = Join-Path $PSScriptRoot Modules Hostile Hostile.psm1
    function Invoke-Hostile([string] $Command, [hashtable] $Parameters = @{}) {
        $script:s = New-TestSession -Module $hostile; $i = Start-Stage $s (New-Stage $Command $Parameters Hostile); $script:id = $s.ProcessId
        Read-All $i 25; $i.Dispose()
    }
}

Describe 'A container that breaks the protocol' {
    AfterEach { if ($s) { $s.Dispose() } }
    It 'is ended when it sends <Name>' -ForEach @(
        @{ Name = 'a header that is not JSON'; Json = '{"k":' }, @{ Name = 'a header that is no object'; Json = '[1]' }, @{ Name = 'a header without a kind'; Json = '{"i":1}' }
        @{ Name = 'an unknown message'; Json = '{"k":"run","i":1}' }, @{ Name = 'too many parts'; Json = '{"k":"to","i":1,"c":99999999}' }, @{ Name = 'deep JSON'; Json = '{"k":' + '[' * 200 }
        @{ Name = 'text for an unknown stream'; Json = '{"k":"text","i":1,"t":"X"}' }, @{ Name = 'another language mode'; Json = '{"k":"ready","mode":"NoLanguage"}' }
    ) {
        $e = (Invoke-Hostile Send-Header @{ Json = $Json })[-1].Data
        $e.ErrorId | Should -Be MxcProtocolError; Wait-Gone $id | Should -BeTrue; $s.State | Should -Be Broken
    }
    It 'is ended when it <Name>' -ForEach @{ Name = 'writes more than it may'; Command = 'Send-Flood' }, @{ Name = 'asks for room without end'; Command = 'Send-Extensions' }, @{ Name = 'asks without end whether there is room'; Command = 'Send-Rooms' } {
        # Nobody reads here, or reading would give it room.
        $s = New-TestSession -Module $hostile; $before = [GC]::GetTotalMemory($true); $i = Start-Stage $s (New-Stage $Command @{} Hostile); $id = $s.ProcessId
        Wait-Gone $id 25 | Should -BeTrue; [GC]::GetTotalMemory($true) - $before | Should -BeLessThan 50MB
        (Read-All $i 10)[-1].Data.ErrorId | Should -Be MxcProtocolError
    }
    It 'can still be stopped after it closed its output' {
        # Other processes of the container hold the same pipe, so its end may never be seen; only silence.
        $limit = $sessions.GetType().Assembly.GetType('Microsoft.PowerShell.Mxc.Runtime.MxcSession').GetProperty('StopLimit', [Reflection.BindingFlags]'Static,NonPublic')
        $old = $limit.GetValue($null); $limit.SetValue($null, [timespan]::FromSeconds(2))
        try {
            $s = New-TestSession -Module $hostile; $i = Start-Stage $s (New-Stage Close-Pipe @{} Hostile); $id = $s.ProcessId; Start-Sleep 1
            $i.Stop(); (Read-All $i 15)[-1].Data | Should -BeOfType Microsoft.PowerShell.Mxc.MxcException; Wait-Gone $id | Should -BeTrue
        }
        finally { $limit.SetValue($null, $old) }
    }
}

Describe 'Odd output that is only data' {
    AfterEach { if ($s) { $s.Dispose() } }
    It 'ignores messages for commands that do not exist' { (Invoke-Hostile Send-Header @{ Json = '{"k":"done","i":77}' } | Where-Object Kind -eq Output).Data | Should -Be survived }
    It 'skips text that a program prints between packets' { (Invoke-Hostile Write-Pipe @{ Text = "noise`n<Bogus />`n" } | Where-Object Kind -eq Output).Data | Should -Be survived }
    It 'never becomes a live type' {
        $o = @(Invoke-Hostile Get-Typed | Where-Object Kind -eq Output).Data
        $o.Count | Should -Be 2; $o.Run | Should -Be '$(throw)', '$(throw)'; $o[0].PSObject.BaseObject.GetType().Name | Should -Be PSCustomObject
        $o[0].PSObject.TypeNames[0] | Should -Be Deserialized.System.Diagnostics.Process
    }
    It 'fails only its command when an object inside another contradicts its type name' {
        (Invoke-Hostile Get-NestedTyped)[-1].Data | Should -BeOfType Microsoft.PowerShell.Mxc.MxcTerminatingException
        $s.State | Should -Be Open; Get-Output $s (New-Stage Get-Date @{ Date = [datetime]'2020-01-01'; Format = 'yyyy' } '') | Should -Be 2020
    }
    It 'fails only its command when it is nested too deeply to send' {
        (Invoke-Hostile Get-Deep)[-1].Data | Should -BeOfType Microsoft.PowerShell.Mxc.MxcTerminatingException
        $s.State | Should -Be Open; Get-Output $s (New-Stage Get-Date @{ Date = [datetime]'2020-01-01'; Format = 'yyyy' } '') | Should -Be 2020
    }
}
