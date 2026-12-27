BeforeDiscovery {
    $rows = foreach ($line in Get-Content "$PSScriptRoot/traceability.md") {
        if ($line -match '^\| ([A-Z0-9]{3}-\d\d) \|') {
            $c = @($line.Trim('|', ' ') -split '(?<!\\)\|' | ForEach-Object Trim)
            @{ Id = $c[0]; Statement = $c[1]; Status = $c[2]; Test = $c[3]; Cells = $c.Count }
        }
    }
}

Describe 'Traceability' {
    BeforeAll {
        $root = Split-Path $PSScriptRoot
        $text = Get-Content "$PSScriptRoot/traceability.md" -Raw
        $ids = [regex]::Matches($text, '(?m)^\| ([A-Z0-9]{3}-\d\d) \|').ForEach({ $_.Groups[1].Value })
    }
    It 'has rows, and no id twice' {
        $ids.Count | Should -BeGreaterThan 100
        $ids | Group-Object | Where-Object Count -GT 1 | ForEach-Object Name | Should -BeNullOrEmpty
    }
    It 'names every cmdlet the module exports' {
        $missing = (Import-PowerShellDataFile $env:MXC_TEST_MODULE).CmdletsToExport | Where-Object { $_ -and -not $text.Contains($_) }
        $missing | Should -BeNullOrEmpty
    }
    It '<Id> has a valid status and a test or a reason' -ForEach $rows {
        $Cells | Should -Be 4
        $Status | Should -BeIn 'covered', 'planned', 'none'
        $Test | Should -Not -BeNullOrEmpty
        if ($Status -eq 'planned') { $Test | Should -Match '^`(src/\w+/tests|tests/[\w.]+)`$' }
        if ($Status -eq 'covered') {
            $Test | Should -Match '^`[^`]+` :: `[^`]+`(; `[^`]+` :: `[^`]+`)*$'
            foreach ($pair in [regex]::Matches($Test, '`([^`]+)` :: `([^`]+)`')) {
                $file, $name = $pair.Groups[1, 2].Value
                Join-Path $root $file | Should -Exist
                Get-Content (Join-Path $root $file) -Raw | Should -Match ([regex]::Escape($name)) -Because "$file must hold every test the row names"
            }
        }
    }
}
