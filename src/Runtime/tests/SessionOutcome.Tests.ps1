BeforeAll {
    . "$PSScriptRoot/Helpers.ps1"; $path = Join-Path $PSScriptRoot Modules Outcomes Outcomes.psm1; Import-Module $path; $s = New-TestSession -Module $path
    $builtIn = @{ 'Select-Object' = 'Microsoft.PowerShell.Utility'; 'Get-Item' = 'Microsoft.PowerShell.Management' }
    function Start-Pipeline([string[]] $Names, [switch] $ExpectsInput) {
        Start-Stage $s @(foreach ($n in $Names) { if ($n -eq 'Select-Object') { New-Stage $n @{ First = 1 } $builtIn[$n] } elseif ($n -eq 'Get-Item') { New-Stage $n @{ Path = '/no/such/item' } $builtIn[$n] } else { New-Stage $n @{} Outcomes } }) -ExpectsInput:$ExpectsInput
    }
}
AfterAll { $s.Dispose(); Remove-Module Outcomes }

Describe 'Succeeded' {
    It 'is what $? is in process, after <_>' -ForEach 'Write-Own', 'Write-OwnInBegin', 'Write-OwnInEnd', 'Write-OwnIgnored', 'Write-Other', 'Write-Simple', 'Get-Missing', 'Get-Fine', 'Get-Caught', 'Stop-Statement', 'Invoke-Native', 'Get-Item',
        'Get-Fine | Write-Own', 'Write-Own | Get-Fine', 'Write-Other | Get-Fine', 'Get-Fine | Write-OwnInEnd', 'Get-Fine | Get-Fine', 'Get-Fine | Select-Object', 'Write-OwnInBegin | Select-Object', 'Write-Text | Get-Number', 'Get-Fine | Get-Number' {
        $line = $_.Replace('Select-Object', 'Select-Object -First 1').Replace('Get-Item', 'Get-Item /no/such/item')
        $expected = & ([scriptblock]::Create("try { `$null = $line 2>`$null; `$? } catch { `$false }"))
        $i = Start-Pipeline ($_ -split ' \| '); $null = Read-All $i; $i.Succeeded | Should -Be $expected; $i.Dispose()
    }
    It 'covers both answers in the comparison above' { (& { $null = Write-Own 2>$null; $? }) | Should -BeFalse; (& { $null = Write-Other 2>$null; $? }) | Should -BeTrue }
    It 'is not known for a stopped call' { $i = Start-Pipeline Write-Own -ExpectsInput; $i.Stop(); $null = Read-All $i; $i.Succeeded | Should -BeNullOrEmpty; $i.Dispose() }
    It 'does not mix with a call that runs while another waits' {
        # The first fills its output and waits inside its own command; the second fails on top of it.
        $s2 = New-TestSession -Module $path, $Gadgets
        try {
            $a = Start-Stage $s2 (New-Stage Write-Many @{ Count = 3000 }); $r = $null; $null = $a.TryRead([ref] $r, 20000)
            $b = Start-Stage $s2 (New-Stage Write-Own @{} Outcomes); $null = Read-All $b; $b.Succeeded | Should -BeFalse
            $c = Start-Stage $s2 (New-Stage Get-Fine @{} Outcomes); $null = Read-All $c; $c.Succeeded | Should -BeTrue
            $null = Read-All $a; $a.Succeeded | Should -BeTrue; $a, $b, $c | ForEach-Object Dispose
        }
        finally { $s2.Dispose() }
    }
    It 'is known in a module of restricted language too' {
        $s2 = New-TestSession @{ LanguageMode = 'ConstrainedLanguage' }
        try { $i = Start-Stage $s2 (New-Stage Get-Item @{ Path = '/no/such/item' } 'Microsoft.PowerShell.Management'); $null = Read-All $i; $i.Succeeded | Should -BeFalse; $i.Dispose() } finally { $s2.Dispose() }
    }
}
