# A command that begins while another one is paused in the middle of a function must run as if it were alone. The engine
# would make its scope a child of the paused function's, and leave it with no parent once that function had ended.
BeforeAll {
    . "$PSScriptRoot/Helpers.ps1"
    $scopes = Join-Path $PSScriptRoot Modules Scopes Scopes.psm1; $r = $null
    function Read-Output($Invocation) { $r = $null; $Invocation.TryRead([ref] $r, 20000) | Should -BeTrue; if ($r.Kind -eq 'Completed' -and $r.Data) { throw $r.Data }; $r.Kind | Should -Be Output; $r.Data }
    # Pauses the one that is given, begins another, ends the first, and goes on with the other.
    function Test-Pause($Session, $Paused, [scriptblock] $End) {
        $alone.Substring(1) | Should -BeLike '|begin=?*|leak=|mine|private module|inner|2020|Scopes'; $sight = $alone.Substring(2)
        Start-Sleep -Milliseconds 300
        $b = Start-Stage $Session (New-Stage Test-Sight @{} Scopes) -ExpectsInput
        $b.WriteInput(1); Read-Output $b | Should -Be "1|$sight" -Because 'the first is paused'
        & $End
        $b.WriteInput(2); Read-Output $b | Should -Be "2|$sight" -Because 'the first is over'
        $b.CompleteInput(); (Read-All $b)[-1].Data | Should -BeNullOrEmpty; $b.Dispose()
    }
}

Describe 'A command that begins while another is paused, in <_>' -ForEach 'FullLanguage', 'ConstrainedLanguage' {
    BeforeAll { $s = New-TestSession @{ LanguageMode = $_ } -Module $scopes, $Gadgets; $alone = Get-Output $s (New-Stage Test-Sight @{} Scopes) -In 0 }
    AfterAll { $s.Dispose() }
    It 'sees neither its variables nor its end, when it waits for its reader in <_>' -ForEach 'Write-Paused', 'Write-Inner' {
        $a = Start-Stage $s (New-Stage $_ @{} Scopes); Test-Pause $s $a { @(Read-All $a | Where-Object Kind -eq Output).Count | Should -Be 2500; $a.Dispose() }
    }
    It 'nor when it is stopped' { $a = Start-Stage $s (New-Stage Write-Paused @{} Scopes); Test-Pause $s $a { $a.Stop(); $null = Read-All $a; $a.Dispose() } }
    It 'nor when three are paused on top of each other, and end from the bottom up' {
        $all = foreach ($n in 1..3) { Start-Stage $s (New-Stage Write-Paused @{ Count = 1500 } Scopes); Start-Sleep -Milliseconds 200 }
        Test-Pause $s $all { foreach ($a in $all) { @(Read-All $a | Where-Object Kind -eq Output).Count | Should -Be 1500; $a.Dispose() } }
    }
    It 'and it reads and writes the module''s own variables' {
        $a = Start-Stage $s (New-Stage Write-Paused @{} Scopes); Start-Sleep -Milliseconds 200; $null = Get-Output $s (New-Stage Set-Own @{ Value = 'changed' } Scopes)
        $null = Read-All $a; $a.Dispose(); Get-Output $s (New-Stage Test-Sight @{} Scopes) | Should -BeLike '*private changed*'; $null = Get-Output $s (New-Stage Set-Own @{ Value = 'module' } Scopes)
    }
    It 'also after everything was interrupted' {
        $a = Start-Stage $s (New-Stage Wait-Long); Start-Sleep -Milliseconds 300; $a.Stop(); $null = Read-All $a; $a.Dispose()
        $a = Start-Stage $s (New-Stage Write-Paused @{} Scopes); Test-Pause $s $a { $null = Read-All $a; $a.Dispose() }
    }
}

Describe 'A module that is added while a command is paused' {
    It 'can be used at once, and its commands can be paused as well' {
        $s = New-TestSession -Module $Gadgets
        try {
            $a = Start-Stage $s (New-Stage Write-Many @{ Count = 2500 }); Start-Sleep -Milliseconds 300; $s.AddModule($scopes)
            $t = New-TestSession -Module $scopes; try { $alone = Get-Output $t (New-Stage Test-Sight @{} Scopes) -In 0 } finally { $t.Dispose() }
            $c = Start-Stage $s (New-Stage Write-Paused @{} Scopes); Test-Pause $s $c { $null = Read-All $c; $null = Read-All $a; $a.Dispose(); $c.Dispose() }
        }
        finally { $s.Dispose() }
    }
}
