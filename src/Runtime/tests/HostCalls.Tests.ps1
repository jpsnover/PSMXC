# What a module asks of the user goes through the engine's own cmdlets here: Read-Host, Get-Credential, ShouldProcess.
BeforeAll {
    . "$PSScriptRoot/Helpers.ps1"; . "$PSScriptRoot/ScreenHost.ps1"
    $module = Join-Path $PSScriptRoot Modules Events Events.psm1; $screen = [ScreenHost]::new()
    function Invoke-Asking($Session, $Stage, [object[]] $In) {
        $screen.Screen.Log.Clear(); $i = Start-Stage $Session $Stage -TestHost $screen -Label Events -ExpectsInput:($null -ne $In)
        try { foreach ($x in $In) { $i.WriteInput($x) }; if ($null -ne $In) { $i.CompleteInput() }; $r = @(Read-All $i 20); if ($r[-1].Data) { throw $r[-1].Data }; ($r | Where-Object Kind -eq Output).Data } finally { $i.Dispose() }
    }
}
Describe 'A module that asks the user' {
    BeforeAll { $s = New-TestSession -Module $module; $quiet = New-TestSession @{ NoHostPrompt = $true } -Module $module }
    AfterAll { $s.Dispose(); $quiet.Dispose() }

    It 'gets the answer, and the question names the module: <Command> <Set.Keys>' -ForEach @(
        @{ Command = 'Remove-Thing'; Set = @{ Name = 'it' }; Want = 'removed it' }, @{ Command = 'Test-Continue'; Set = @{}; Want = 'continue True' }, @{ Command = 'Read-Something'; Set = @{}; Want = 'read typed' }
        @{ Command = 'Read-Something'; Set = @{ Secret = $true }; Want = 'SecureString' }, @{ Command = 'Get-Login'; Set = @{}; Want = 'login u' }) {
        Invoke-Asking $s (New-Stage $Command $Set Events) | Should -Be $Want
        @($screen.Screen.Log -like '*`[MXC Test: Events`]*').Count | Should -BeGreaterThan 0; $screen.Screen.Log | Should -Contain '(read)'
    }
    It 'fails under NoHostPrompt, and the user sees no question: <Command> <Set.Keys>' -ForEach @(
        @{ Command = 'Remove-Thing'; Set = @{ Name = 'it' } }, @{ Command = 'Test-Continue'; Set = @{} }, @{ Command = 'Read-Something'; Set = @{} }, @{ Command = 'Read-Something'; Set = @{ Secret = $true } }, @{ Command = 'Get-Login'; Set = @{} }) {
        # As without a container, a failed prompt ends the statement that asked, not the command.
        $screen.Screen.Log.Clear(); $r = @(Invoke-Stage $quiet (New-Stage $Command $Set Events) -TestHost $screen)
        @(@(($r | Where-Object Kind -eq Output).Data) -match ' \S').Count | Should -Be 0 -Because 'there is no answer'; "$(($r | Where-Object Kind -eq Error).Data) $($r[-1].Data)" | Should -BeLike '*NoHostPrompt*'; $screen.Screen.Log.Count | Should -Be 0
        Get-Output $quiet (New-Stage Get-One @{} Events) | Should -Be 1
    }
    It 'asks nothing when -Confirm:$false is given, with prompts allowed or not' {
        foreach ($t in $s, $quiet) { Invoke-Asking $t (New-Stage Remove-Thing @{ Name = 'it'; Confirm = $false } Events) | Should -Be 'removed it'; $screen.Screen.Log.Count | Should -Be 0 }
    }
    It 'does nothing and says so with -WhatIf' { Invoke-Asking $s (New-Stage Remove-Thing @{ Name = 'it'; WhatIf = $true } Events) | Should -Be 'kept it'; "$($screen.Screen.Log)" | Should -BeLike '*What if:*"Remove"*"it"*'; $screen.Screen.Log | Should -Not -Contain '(read)' }
    It 'asks for each object of the pipeline' { Invoke-Asking $s (New-Stage Remove-Thing @{} Events) -In a, b | Should -Be 'removed a', 'removed b'; @($screen.Screen.Log -eq '(read)').Count | Should -Be 2 }
}
Describe 'Progress of a contained command' {
    It 'arrives in order with everything it carries' {
        $s = New-TestSession -Module $module
        try {
            $r = @(Invoke-Stage $s (New-Stage Write-Steps @{} Events)); "$($r.Kind)" | Should -Be 'Progress Output Progress Output Progress Output Progress Completed'
            $p = $r[2].Data; $p.Activity, $p.StatusDescription, $p.ActivityId, $p.ParentActivityId, $p.PercentComplete, $p.SecondsRemaining, "$($p.RecordType)" | Should -Be Work, 'step 2', 7, 2, 60, 9, Processing
            "$($r[-2].Data.RecordType)" | Should -Be Completed
        } finally { $s.Dispose() }
    }
}
