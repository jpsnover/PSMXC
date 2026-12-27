BeforeAll {
    . $PSScriptRoot/ProxyTest.ps1
    $script:format = '<Configuration><ViewDefinitions><View><Name>v</Name><ViewSelectedBy><TypeName>TYPE</TypeName></ViewSelectedBy><TableControl><TableRowEntries><TableRowEntry><TableColumnItems><TableColumnItem><ScriptBlock>$_.Size * 2</ScriptBlock></TableColumnItem></TableColumnItems></TableRowEntry></TableRowEntries></TableControl></View></ViewDefinitions></Configuration>'
    $script:policy = New-TestPolicy
    $Sessions.Metadata['Widgets'] = New-Metadata
    function Add-FormatModule([string] $Name, [string] $Type) {
        $Sessions.Metadata[$Name] = New-Metadata -Name $Name -Commands @{ name = "Get-$Name"; kind = 'Function' }
        New-TestModule $Name -Files @{ "$Name.format.ps1xml" = $format.Replace('TYPE', $Type) } -Manifest "FormatsToProcess = '$Name.format.ps1xml'"
    }
}
AfterAll { Remove-TestRoot }

Describe 'Names that belong to PowerShell' {
    BeforeAll {
        $script:n = 0
        function Import-Named([string[]] $Commands, [object[]] $Aliases = @(), [hashtable] $With = @{}) {
            $name = "Named$(($script:n++))"
            $Sessions.Metadata[$name] = New-Metadata -Name $name -Commands @($Commands | ForEach-Object { @{ name = $_; kind = 'Function' } }) -Aliases $Aliases
            Import-MxcModule (New-TestModule $name) -MxcPolicy $policy @With
        }
    }
    It 'refuses to replace <_>' -ForEach 'prompt', 'TabExpansion2', 'TabExpansion', 'PSConsoleHostReadLine', 'Out-Default', 'Get-Credential', 'read-host', 'Import-Module', 'Get-ChildItem', 'Import-MxcModule' {
        $command = $_
        $e = try { Import-Named 'Get-Fine', $command } catch { $_ }
        $e.FullyQualifiedErrorId | Should -Match '^MxcReservedCommandName'
        "$e" | Should -Match ([regex]::Escape($command))
        "$e" | Should -Match '-Prefix'
        "$e" | Should -Not -Match 'Get-Fine'
        Get-Command Get-Fine -CommandType Function -ListImported -ErrorAction Ignore | Should -BeNullOrEmpty
    }
    It 'refuses an alias such as ls or cd' {
        Get-MxcErrorId { Import-Named 'Get-Fine' @(@{ name = 'cd'; target = 'Get-Fine' }) } | Should -Be MxcReservedCommandName
    }
    It 'refuses again from the cache' {
        $Sessions.Metadata['Taken'] = New-Metadata -Name Taken -Commands @{ name = 'Get-Credential'; kind = 'Function' }
        $f = New-TestModule Taken
        Get-MxcErrorId { Import-MxcModule $f -MxcPolicy $policy } | Should -Be MxcReservedCommandName
        Get-MxcProxyCache Taken | Should -Not -BeNullOrEmpty
        $q = ($Sessions.Ever | Measure-Object MetadataQueries -Sum).Sum
        Get-MxcErrorId { Import-MxcModule $f -MxcPolicy $policy } | Should -Be MxcReservedCommandName
        ($Sessions.Ever | Measure-Object MetadataQueries -Sum).Sum | Should -Be $q
    }
    It 'accepts them with -Prefix, and checks the names the prefix makes' {
        Import-Named 'Get-Credential', 'prompt' -With @{ Prefix = 'Box' }
        Get-Command Get-BoxCredential, Boxprompt | Should -HaveCount 2
        (Get-Command Get-Credential).CommandType | Should -Be Cmdlet
        Get-MxcErrorId { Import-Named 'Get-dential' -With @{ Prefix = 'Cre' } } | Should -Be MxcReservedCommandName
    }
}

Describe 'Types that belong to someone else, at import' {
    It 'keeps the module''s own type' {
        $f = Add-FormatModule Owned Owned.Type
        Import-MxcModule $f -MxcPolicy $policy -WarningVariable w
        $w | Should -BeNullOrEmpty
        Get-FormatData Owned.Type | Should -Not -BeNullOrEmpty
    }
    It 'warns about framework types' {
        $f = Add-FormatModule Framework System.IO.FileInfo
        Import-MxcModule $f -MxcPolicy $policy -WarningVariable w -WarningAction SilentlyContinue
        "$w" | Should -Match 'System.IO.FileInfo'
    }
    It 'checks every type of the module, not just the first, for <Case>' -ForEach @(
        @{ Case = 'format data'; Name = 'SecondFormat'; Claim = { $x = Join-Path $TestRoot second.format.ps1xml; Set-Content $x $format.Replace('TYPE', 'SecondFormat.B').Replace('ScriptBlock', 'PropertyName'); Update-FormatData -AppendPath $x } }
        @{ Case = 'type data'; Name = 'SecondData'; Claim = { Update-TypeData -TypeName SecondData.B -MemberName X -MemberType NoteProperty -Value 1 } }
    ) {
        $two = $format -replace '<View>.*</View>', { $_.Value.Replace('TYPE', "$Name.A") + $_.Value.Replace('TYPE', "$Name.B") }
        $Sessions.Metadata[$Name] = New-Metadata -Name $Name -Commands @{ name = "Get-$Name"; kind = 'Function' }
        $f = New-TestModule $Name -Files @{ "$Name.format.ps1xml" = $two } -Manifest "FormatsToProcess = '$Name.format.ps1xml'"
        . $Claim
        Import-MxcModule $f -MxcPolicy $policy -WarningVariable w -WarningAction SilentlyContinue
        "$w" | Should -Match "$Name\.B"
        "$w" | Should -Not -Match "$Name\.A"
    }
    It 'drops <Case> on a cached import, without a container' -ForEach @(
        @{ Case = 'a type loaded in the host'; Name = 'HostType'; Type = 'Late.Loaded'; Claim = { Add-Type 'namespace Late { public class Loaded {} }' } }
        @{ Case = 'a type with format data'; Name = 'HostFormat'; Type = 'Late.Formatted'; Claim = { $x = Join-Path $TestRoot late.format.ps1xml; Set-Content $x $format.Replace('TYPE', 'Late.Formatted').Replace('ScriptBlock', 'PropertyName'); Update-FormatData -AppendPath $x } }
        @{ Case = 'a type with type data'; Name = 'HostData'; Type = 'Late.Typed'; Claim = { Update-TypeData -TypeName Late.Typed -MemberName X -MemberType NoteProperty -Value 1 } }
    ) {
        $f = Add-FormatModule $Name $Type
        Import-MxcModule $f -MxcPolicy $policy -WarningVariable w
        $w | Should -BeNullOrEmpty
        Remove-Module $Name
        . $Claim
        $q = ($Sessions.Ever | Measure-Object MetadataQueries -Sum).Sum
        $x = Import-MxcModule $f -MxcPolicy $policy -WarningVariable w -WarningAction SilentlyContinue -PassThru
        "$w" | Should -Match ([regex]::Escape($Type))
        $x.ExportedFormatFiles | Should -BeNullOrEmpty
        ($Sessions.Ever | Measure-Object MetadataQueries -Sum).Sum | Should -Be $q
    }
}

