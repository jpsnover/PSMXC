BeforeAll {
    . "$PSScriptRoot/Helpers.ps1"
    function New-Block([string] $Text, [hashtable] $Variables = @{}) {
        $d = [Collections.Generic.Dictionary[string, object]]::new(); foreach ($k in $Variables.Keys) { $d[$k] = $Variables[$k] }
        [Microsoft.PowerShell.Mxc.MxcScriptBlock]::new($Text, $d)
    }
}

Describe 'Module language mode' {
    It 'is in force before the module''s first line, and in its functions' {
        $s = New-TestSession @{ LanguageMode = 'ConstrainedLanguage' }
        try {
            $info = Get-Output $s (New-Stage Get-LoadInfo)
            $info.LoadMode | Should -Be ConstrainedLanguage; $info.LoadCall | Should -Be blocked; $info.Mode | Should -Be ConstrainedLanguage
            Get-Output $s (New-Stage Use-Item) -In 1 | Should -Be 'i:begin', 'i:1', 'i:end'
        }
        finally { $s.Dispose() }
    }
}

Describe 'A NoLanguage endpoint' {
    BeforeAll { $s = New-TestSession }
    AfterAll { $s.Dispose() }
    It 'refuses a script block' {
        $e = Get-MxcError { Start-Stage $s (New-Stage Invoke-Block @{ Block = (New-Block '1') }) }
        $e.ErrorId | Should -Be MxcScriptNotAllowed; $e.Field | Should -Be powershell.endpointLanguageMode
    }
    It 'refuses a raw script block anywhere in the arguments' {
        foreach ($v in { 1 }, @(1, { 1 }), @{ a = { 1 } }) {
            (Get-MxcError { Start-Stage $s (New-Stage Get-TypeOf @{ Value = $v }) }).ErrorId | Should -Be MxcRawScriptBlock
        }
    }
    It 'passes an object that imitates a script block as plain data' {
        $fake = Get-Output $s (New-Stage Get-Fake @{ Text = 'evil' })
        $fake.Text | Should -Be evil
        Get-Output $s (New-Stage Get-TypeOf @{ Value = $fake }) | Should -Not -Be SCRIPT
    }
}

Describe 'A <Endpoint> endpoint in front of a FullLanguage module' -ForEach @(@{ Endpoint = 'ConstrainedLanguage'; Net = 'blocked' }, @{ Endpoint = 'FullLanguage'; Net = 'ran' }) {
    BeforeAll { $s = New-TestSession @{ EndpointLanguageMode = $Endpoint } }
    AfterAll { $s.Dispose() }
    It 'runs script blocks in its own mode' {
        Get-Output $s (New-Stage Invoke-Block @{ Block = (New-Block '"$($ExecutionContext.SessionState.LanguageMode)"') }) | Should -Be $Endpoint
        Get-Output $s (New-Stage Invoke-Block @{ Block = (New-Block 'try { $null = [IO.Path]::GetTempPath(); "ran" } catch { "blocked" }') }) | Should -Be $Net
        (Get-Output $s (New-Stage Get-LoadInfo)).Mode | Should -Be FullLanguage
    }
    It 'gives the block its variables, and nobody else' {
        $block = New-Block 'param($a) "$mxcCarried $a"' @{ mxcCarried = 'value' }
        Get-Output $s (New-Stage Invoke-Block @{ Block = $block; Argument = 'arg' }) | Should -Be 'value arg'
        Get-Output $s (New-Stage Test-Variable @{ Name = 'mxcCarried' }) | Should -Be $false, $false
    }
    It 'works as a filter in a fused pipeline' {
        $stages = (New-Stage Write-Many @{ Count = 4 }), (New-Stage Where-Object @{ FilterScript = (New-Block '$_ -in $keep' @{ keep = 'm2', 'm3' }) } '')
        Get-Output $s $stages | Should -Be m2, m3
    }
    It 'still does not rebuild an imitation from a container' {
        $fake = Get-Output $s (New-Stage Get-Fake @{ Text = '"evil"' })
        Get-Output $s (New-Stage Get-TypeOf @{ Value = $fake }) | Should -Not -Be SCRIPT
        Get-Output $s (New-Stage Get-TypeOf @{ Value = (New-Block '1') }) | Should -Be SCRIPT
    }
}
