BeforeAll {
    . $PSScriptRoot/Common.ps1
    $PSMxcFusionPreference = 'ProxiesAndPureFilters'
    $s = [TestSession]::new('BuildTools', $WidgetsPath); $s.Options.EndpointLanguageMode = 'FullLanguage'
    $null = Import-TestProxy $s
    $other = [TestSession]::new('Other', $WidgetsPath); $null = Import-TestProxy $other -Module OtherWidgets -Prefix Other
    # The decision on the middle element. Nothing in it is run.
    function Get-Decision([string] $Filter) { (Trace-MxcFusion ([scriptblock]::Create("Get-Widget | $Filter | Set-Widget")))[1].Decision }
}
AfterAll { Remove-Module Widgets, OtherWidgets -Force -ErrorAction Ignore; $s, $other | ForEach-Object Dispose }

Describe 'Blocks that are pure' {
    It 'moves <_>' -ForEach @(
        'Where-Object { $_.Size -gt 5 }'
        'Where-Object { $PSItem.Size -gt 5 -and -not $_.Color }'
        'Where-Object { $_.Name -like "w*" -or $_.Name -in "a", "b" }'
        'Where-Object { [int]$_.Size -ge [int]::MinValue }'
        'Where-Object { $_.Name -is [string] }'
        'Where-Object { return $_.Size }'
        'ForEach-Object { if ($_.Size) { $_ } else { $null } }'
        'ForEach-Object { $local1 = $_.Size * 2; $local1 }'
        'ForEach-Object { foreach ($i1 in 1..2) { $i1 } }'
        'ForEach-Object { "$($_.Name)-{0:d2}" -f $_.Size }'
        'ForEach-Object { [pscustomobject]@{ A = $_.Size; B = @(1, 2)[0] } }'
        'ForEach-Object { $_ | Where-Object Size -gt 1 | Select-Object Name }'
        'ForEach-Object { Set-Widget -InputObject $_ -Color Blue }'
        'Sort-Object @{ Expression = { $_.Size }; Descending = $true }, Name'
        'Select-Object Name, @{ n = "x"; e = { $_.Size + 1 } }'
        'Group-Object Color -NoElement'
        'Get-Unique'
    ) { Get-Decision $_ | Should -Be 'Fused (run 1)' }
}

Describe 'Evasions stay in the host' {
    It 'keeps <_>' -ForEach @(
        # Calls
        'ForEach-Object { Remove-Item x }', 'ForEach-Object { & "Remove-Item" x }', 'ForEach-Object { . Set-Widget }', 'ForEach-Object { git status }'
        'ForEach-Object { & $_ }', 'ForEach-Object { "Get-Widget" | Invoke-Expression }', 'ForEach-Object { ? Size }', 'ForEach-Object { % Delete }'
        'ForEach-Object { Invoke-Command { 1 } }', 'ForEach-Object { Start-Job { 1 } }', 'ForEach-Object { Get-OtherWidget }', 'ForEach-Object { $_ & }'
        'ForEach-Object { Microsoft.PowerShell.Core\Where-Object Size }', 'ForEach-Object { Write-Host x }', 'ForEach-Object { Get-Variable Host }'
        'ForEach-Object { Resolve-Widget -Path .\x }'
        # Methods and reflection
        'ForEach-Object { $_.Delete() }', 'ForEach-Object { [IO.File]::Delete("x") }', 'ForEach-Object { $_.GetType() }', 'ForEach-Object { [int].Assembly }'
        'ForEach-Object { "x"."ToUpper"() }', 'ForEach-Object { { 1 }.Invoke() }', 'ForEach-Object { [scriptblock]::Create("1") }', 'ForEach-Object { $_.PSObject.Methods }'
        'ForEach-Object { $_.PSBase }', 'ForEach-Object { $_.$name }', 'ForEach-Object { $_.("Na" + "me") }', 'ForEach-Object { $_::MaxValue }', 'ForEach-Object { $_?.Delete() }'
        # Types
        'ForEach-Object { [Environment]::MachineName }', 'ForEach-Object { [scriptblock]"rm x" }', 'ForEach-Object { [xml]"<a/>" }', 'ForEach-Object { [type]"IO.File" }'
        'ForEach-Object { "x" -as "IO.FileInfo" }', 'ForEach-Object { "x" -as [IO.FileInfo] }', 'ForEach-Object { [IO.FileInfo]"x" }', 'ForEach-Object { [wmi]"x" }'
        'ForEach-Object { [ref]$_ }', 'ForEach-Object { [int[]]$_ }', 'ForEach-Object { [Collections.Generic.List[int]]@() }', 'ForEach-Object { [void]$_ }'
        # Variables
        'ForEach-Object { $Host }', 'ForEach-Object { $PSCmdlet }', 'ForEach-Object { $MyInvocation }', 'ForEach-Object { $ExecutionContext }', 'ForEach-Object { $pwd }'
        'ForEach-Object { $Error }', 'ForEach-Object { $args }', 'ForEach-Object { $input }', 'ForEach-Object { $this }', 'ForEach-Object { $PID }', 'ForEach-Object { $? }'
        'ForEach-Object { $env:PATH }', 'ForEach-Object { $global:x }', 'ForEach-Object { $script:x }', 'ForEach-Object { $variable:Host }', 'ForEach-Object { ${function:prompt} }'
        'ForEach-Object { ${C:\secret.txt} }', 'ForEach-Object { "$Host" }', 'ForEach-Object { "$($env:PATH)" }', 'ForEach-Object { $LASTEXITCODE }', 'ForEach-Object { $Matches }'
        'ForEach-Object { $ErrorActionPreference }', 'ForEach-Object { $neverSet }', 'ForEach-Object { Set-Widget @_ }'
        # Assignments
        'ForEach-Object { $global:x = 1 }', 'ForEach-Object { $script:x = 1 }', 'ForEach-Object { $env:X = 1 }', 'ForEach-Object { $_.Size = 1 }', 'ForEach-Object { $_ = 1 }'
        'ForEach-Object { $a1, $global:b = 1, 2 }', 'ForEach-Object { $global:x++ }', 'ForEach-Object { --$_.Size }', 'ForEach-Object { ${function:prompt} = "x" }'
        'ForEach-Object { $Host = 1 }', 'ForEach-Object { $ErrorActionPreference = "Stop" }', 'ForEach-Object { [int]$z1 = 1 }', 'ForEach-Object { foreach ($global:i in 1) { } }'
        'ForEach-Object { Set-Widget -InputObject $_ -OutVariable leak }', 'ForEach-Object { Set-Widget -InputObject $_ -ov leak }', 'ForEach-Object { $_ | Select-Object Name -OutVariable leak }'
        # Statements
        'ForEach-Object { while ($true) { } }', 'ForEach-Object { exit }', 'ForEach-Object { break }', 'ForEach-Object { continue }', 'ForEach-Object { throw 1 }'
        'ForEach-Object { try { 1 } catch { } }', 'ForEach-Object { trap { } 1 }', 'ForEach-Object { function f { } }', 'ForEach-Object { switch (1) { 1 { 1 } } }'
        'ForEach-Object { $_ > out.txt }', 'ForEach-Object { $_ 2>&1 }', 'ForEach-Object { 1 && 2 }', 'ForEach-Object { param($x) $x }', 'ForEach-Object { begin { 1 } process { 2 } }'
        'ForEach-Object { class C { } }', 'ForEach-Object { using namespace System; 1 }', 'ForEach-Object { data { 1 } }'
        # Hidden script blocks
        'ForEach-Object { "a" -replace "a", { Remove-Item x } }', 'ForEach-Object { "a" -split { $true } }', 'ForEach-Object { { Remove-Item x } }', 'ForEach-Object { $b1 = { 1 } }'
        'ForEach-Object { @{ a = { 1 } } }', 'ForEach-Object { $_ | Select-Object @{ n = "x"; e = { Remove-Item x } } }', 'Select-Object @{ n = "x"; e = { Remove-Item x } }'
        # Parameters of the filters themselves
        'ForEach-Object Delete', 'ForEach-Object -MemberName Delete', 'ForEach-Object { 1 } { 2 }', 'ForEach-Object -Begin { 1 } -Process { 2 }', 'ForEach-Object -End { 1 }'
        'ForEach-Object -Parallel { 1 }', 'ForEach-Object -Process { 1 } -OutVariable x', 'Where-Object Size -gt 1 -OutVariable x', 'Where-Object -InputObject 1 { 1 }'
        'Where-Object Name -Is string', 'Where-Object Name -IsNot IO.FileInfo', 'Where-Object $block', 'Where-Object @splat', 'Where-Object Size -gt $env:X', 'Where-Object Size -gt (Get-Date)', 'Where-Object Size -gt "$x"', 'Where-Object Size -gt 1 2>&1'
        'Sort-Object @{ e = "Size" + (Remove-Item x) }', 'Tee-Object -Variable x', 'Out-Null', 'Where-Object Size -gt 1 > out.txt'
    ) {
        $block = { 1 }; $splat = @{}; $x = 1; $name = 'Name'
        $d = try { Get-Decision $_ } catch { if ($_.Exception.InnerException -isnot [Management.Automation.ParseException]) { throw }; 'Not fused: does not parse' }
        $d | Should -BeLike 'Not fused: ?*'
    }
    It 'refuses the caller''s own class with the name of an allowed type' {
        $d = Trace-MxcFusion ([scriptblock]::Create('class version { static $x = 1 }; Get-Widget | ForEach-Object { [version]::x } | Set-Widget'))
        ($d | Where-Object Command -eq ForEach-Object).Decision | Should -BeLike '*[[]version]*'
    }
}

Describe 'Captured variables' {
    BeforeEach { $s.Reset() }

    It 'sends only what the block reads' {
        $min = 1; $other1 = 'x'; $secret = 'hunter2'
        $null = Get-Widget | Where-Object { $_.Size -gt $min } | Set-Widget
        $s.Sent.Count | Should -Be 1
        $s.Stages[0][1].Parameters[0].Value.Variables.Keys | Should -Be min
    }
    It 'sends values, so a change in the container is not seen here' {
        $table = @{ n = 1 }; $null = Get-Widget | Where-Object { $_.Size -gt $table.n } | Set-Widget
        $s.Sent.Count | Should -Be 1; $table.n | Should -Be 1
    }
    It 'keeps the filter here when $<Name> would not travel by value' -ForEach @(
        @{ Name = 'process'; Value = (Get-Process -Id $PID) }, @{ Name = 'block'; Value = { 1 } }, @{ Name = 'nested'; Value = @{ a = @(1, { 2 }) } }
        @{ Name = 'stream'; Value = [IO.MemoryStream]::new() }, @{ Name = 'typed'; Value = [Collections.Generic.HashSet[int]]::new() }, @{ Name = 'day'; Value = [DayOfWeek]::Monday }
    ) {
        $v1 = $Value; $null = Get-Widget | Where-Object { $_.Size -ne $v1 } | Set-Widget
        $s.Sent.Count | Should -Be 2
    }
    It 'keeps the filter here when <Name>' -ForEach @(
        @{ Name = 'it changes a variable the caller has'; Pipe = { $n1 = 0; Get-Widget | ForEach-Object { $n1 = $n1 + 1; $_ } | Set-Widget | Out-Null; $n1 }; Is = 3 }
        @{ Name = 'the script reads its variable later'; Pipe = { Get-Widget | ForEach-Object { $n2 = $_.Size; $_ } | Set-Widget | Out-Null; $n2 }; Is = 3 }
        @{ Name = 'the script reads $Matches later'; Pipe = { Get-Widget -Count 1 | Where-Object { $_.Name -match '(\d)' } | Set-Widget | Out-Null; $Matches[1] }; Is = '1' }
        @{ Name = 'a later command changes what it reads'; Pipe = { $n3 = 0; Get-Widget | Where-Object { $_.Size -gt $n3 } | Set-Widget | ForEach-Object { $n3 = 99 }; $n3 }; Is = 99 }
    ) { . $Pipe | Should -Be $Is; $s.Sent.Count | Should -Be 2 }
}
