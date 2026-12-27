BeforeAll {
    . "$PSScriptRoot/Helpers.ps1"
    $Widgets = Join-Path $PSScriptRoot Modules Widgets Widgets.psm1; $Parts = Join-Path $PSScriptRoot Modules Parts Parts.psm1
    # Name = script pairs for one type.
    function New-Members([Collections.IDictionary] $Scripts, [string] $Type = 'Widget') {
        , [Microsoft.PowerShell.Mxc.MxcComputedMember[]]@(foreach ($k in $Scripts.Keys) { [Microsoft.PowerShell.Mxc.MxcComputedMember]::new($Type, $k, $Scripts[$k]) })
    }
    function New-ComputedSession([Collections.IDictionary] $Scripts, [string] $Path = $Widgets, [string] $Type = 'Widget', [hashtable] $Set = @{}) {
        $s = New-TestSession $Set -Module @(); $s.AddModule($Path, (New-Members $Scripts $Type)); $s
    }
}

Describe 'Computed members in a <Mode> module' -ForEach @(@{ Mode = 'FullLanguage'; Net = $true }, @{ Mode = 'ConstrainedLanguage'; Net = $null }) {
    BeforeAll {
        $s = New-ComputedSession ([ordered]@{
                Upper = '"$($_.Name)!"'; Mode = '"$($ExecutionContext.SessionState.LanguageMode)"'; Net = '[IO.Path]::GetTempPath().Length -gt 0'
                Many = '1, 2, 3'; None = ''; Number = '40 + 2'; Throws = 'throw "no"'; Broken = 'if ('; Complains = 'Write-Error "no"; Get-Item /no/such/file; "fine"'
                Exported = 'Get-Title $_'; Private = 'Get-Secret' }) -Set @{ LanguageMode = $Mode }
        $records = @(Invoke-Stage $s (New-Stage Get-Widget @{} Widgets)); $w = $records[0].Data
    }
    AfterAll { $s.Dispose() }
    It 'adds the result of each script, with $_ as the object' {
        $w.Name | Should -Be w1; $w.Upper | Should -Be 'w1!'; $w.Number | Should -Be 42; $w.Number | Should -BeOfType int; $w.Many | Should -Be 1, 2, 3
        $w.PSObject.TypeNames[0] | Should -Be Deserialized.Widget; $w.PSObject.Properties['Upper'].MemberType | Should -Be NoteProperty
    }
    It 'runs them in the LanguageMode of the module' { $w.Mode | Should -Be $Mode; $w.Net | Should -Be $Net }
    It 'gives null for a script that throws, does not parse or writes nothing' {
        foreach ($name in 'Throws', 'Broken', 'None') { $w.PSObject.Properties[$name] | Should -Not -BeNullOrEmpty; $w.$name | Should -BeNullOrEmpty }
    }
    It 'keeps the errors of a script out of the output of the command' { $w.Complains | Should -Be fine; $records.Kind | Should -Be Output, Completed }
    It 'sees exported commands but not private ones, as a format script does' { $w.Exported | Should -Be '<w1>'; $w.Private | Should -BeNullOrEmpty }
    It 'leaves other types alone' { (Get-Output $s (New-Stage Get-Other @{} Widgets)).PSObject.Properties.Name | Should -Be Name }
    It 'does not change the object the module holds' {
        $o = @(Get-Output $s (New-Stage Test-Untouched @{} Widgets)); $o[1].Upper | Should -Be 'w!'; $o[2] | Should -Be 'members: 1'
    }
    It 'adds them behind a filter too' {
        $o = @(Get-Output $s @((New-Stage Get-Widget @{ Count = 3 } Widgets), (New-Stage Select-Object @{ Last = 1 } Microsoft.PowerShell.Utility))); $o.Upper | Should -Be 'w3!'
    }
}

Describe 'Computed members' {
    AfterEach { if ($s) { $s.Dispose() } }
    It 'work on an instance of a class, which stays unchanged' {
        $s = New-ComputedSession @{ Text = '$_.Describe()' } $Parts Part
        $o = @(Get-Output $s (New-Stage Get-Part @{} Parts)); $o[0].Name | Should -Be p; $o[0].Text | Should -Be 'part p'; $o[1] | Should -Be 'members: 1'
    }
    It 'work on an enum value' {
        $s = New-ComputedSession @{ Number = '[int]$_' } $Parts Shade
        $o = Get-Output $s (New-Stage Get-Shade @{} Parts); $o.ToString() | Should -Be Dark; $o.Number | Should -Be 3
    }
    It 'or script properties leave a live object with its own members, in their order' {
        $s = New-ComputedSession @{} $Parts
        $o = @(Get-Output $s (New-Stage Get-Stamped @{} Parts)); $o[0].Next | Should -Be 1; $o[1] | Should -Be 'First Next Last ScriptProperty 2'
        (Get-Output $s (New-Stage Get-Ordered @{} Parts)).PSObject.Properties.Name | Should -Be First, Next, Last
    }
    It 'are replaced when the module is declared again, before or after the start' {
        $s = New-ComputedSession @{ A = '1' }; $s.AddModule($Widgets, (New-Members @{ B = '2' }))
        $o = Get-Output $s (New-Stage Get-Widget @{} Widgets); $o.B | Should -Be 2; $o.PSObject.Properties['A'] | Should -BeNullOrEmpty
        $s.AddModule($Widgets, (New-Members @{ C = '3' }))
        $o = Get-Output $s (New-Stage Get-Widget @{} Widgets); $o.C | Should -Be 3; $o.PSObject.Properties['B'] | Should -BeNullOrEmpty
        $s.AddModule($Widgets); (Get-Output $s (New-Stage Get-Widget @{} Widgets)).PSObject.Properties.Name | Should -Be Name
    }
    It 'keep their value when the object comes back from the host' {
        $s = New-ComputedSession @{ Live = '"$($_.PSObject.TypeNames[0])"' }
        $o = Get-Output $s (New-Stage Get-Widget @{} Widgets); $o.Live | Should -Be Widget
        (Get-Output $s (New-Stage Send-Back @{} Widgets) -In $o).Live | Should -Be Widget
    }
    It 'do not hold up a stop when a script never ends' {
        $s = New-ComputedSession @{ Hang = 'while ($true) { }' }
        $i = Start-Stage $s (New-Stage Get-Widget @{} Widgets); $r = $null
        $i.TryRead([ref] $r, 1500) | Should -BeFalse
        $watch = [Diagnostics.Stopwatch]::StartNew(); $i.Stop(); $null = Read-All $i 20; $watch.Elapsed.TotalSeconds | Should -BeLessThan 5
        $i.Dispose(); $s.State | Should -Be Open; (Get-Output $s (New-Stage Get-Other @{} Widgets)).Name | Should -Be other
    }
}
