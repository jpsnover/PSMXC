# Each vector must really carry hostile text in its metadata, and that text must run when a careless generator pastes it.
BeforeDiscovery { Import-Module "$PSScriptRoot/helpers/MxcTest.psm1" -Force; $vectors = Get-MxcTestVector }
BeforeAll { Import-Module "$PSScriptRoot/helpers/MxcTest.psm1" -Force }

Describe 'Hostile metadata vectors' {
    It 'vector <Name> carries its text into the command metadata, and the text runs if pasted' -ForEach $vectors {
        $dir = Join-Path $TestDrive "vector-$Name"
        $psd1 = New-MxcTestVectorModule $_ -Destination $dir
        $r = Invoke-MxcTestPwsh {
            param($psd1, $text)
            $m = Import-Module $psd1 -PassThru -DisableNameChecking
            $all = @($m.ExportedCommands.Keys; foreach ($c in $m.ExportedFunctions.Values) {
                $c.OutputType.Name; $c.ParameterSets.Name; $c.Parameters.Values | ForEach-Object { $_.Name; $_.Aliases; $_.Attributes.ValidValues } })
            [bool]($all | Where-Object { $_ -and $_.Contains($text) })
            # The mistake each vector is made for.
            foreach ($paste in "'$text'", "function Get-$text { }", "# $text", "function f { param(`$$text) }; f") {
                try { & ([scriptblock]::Create($paste)) *> $null } catch { }
            }
            [bool](Get-Variable HostileRan -Scope Global -ErrorAction Ignore)
        } -ArgumentList $psd1, $Text
        $r | Should -Be $true, $true
    }
}
