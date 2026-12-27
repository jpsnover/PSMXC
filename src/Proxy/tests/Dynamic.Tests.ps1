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

Describe 'Dynamic parameters' {
    BeforeAll {
        $Sessions.Metadata['Dyn'] = New-Metadata -Name Dyn -Commands @{
            name = 'Get-Dyn'; kind = 'Cmdlet'; hasDynamicParameters = $true
            parameters = @((New-Parameter Kind 'System.String' @{ sets = @(@{ name = '__AllParameterSets'; position = 0 }) }), (New-Parameter Host), (New-Parameter Base 'System.String' @{ isDynamic = $true }), (New-Parameter Live 'System.String' @{ hasCompleter = $true }))
        }
        $script:s = (Import-MxcModule (New-TestModule Dyn) -MxcPolicy (New-TestPolicy Dyn) -PassThru).MxcSession
        $s.DynamicJson = ConvertTo-Json @((New-Parameter Extra 'System.Int32')) -Depth 9 -AsArray:$false
        if ($s.DynamicJson[0] -ne '[') { $s.DynamicJson = "[$($s.DynamicJson)]" }
    }
    It 'come from the metadata while nothing is bound' {
        (Get-Command Get-Dyn).Parameters.Keys | Should -Contain Base
        (Get-Command Get-Dyn).Parameters.Keys | Should -Contain Host
        $s.DynamicQueries | Should -Be 0
    }
    It 'are asked for once per set of bound values' {
        $q = $s.DynamicQueries
        $p = (Get-Command Get-Dyn -ArgumentList one).Parameters
        $p.Extra.ParameterType | Should -Be ([int])
        $p.Keys | Should -Contain Host
        $p.Keys | Should -Not -Contain Base
        $null = (Get-Command Get-Dyn -ArgumentList one).Parameters
        $s.DynamicQueries | Should -Be ($q + 1)
        $s.LastBound[0].Name, $s.LastBound[0].Value | Should -Be Kind, one
        $null = (Get-Command Get-Dyn -ArgumentList two).Parameters
        $s.DynamicQueries | Should -Be ($q + 2)
    }
    It 'fail the call when the module does not answer or answers with an attack' {
        $s.QueryError = [Microsoft.PowerShell.Mxc.MxcException]::new('MxcQueryTimeout', 'too slow', $null, $null, $null)
        { Get-Dyn three -ErrorAction Stop } | Should -Throw '*too slow*'
        $s.QueryError = $null
        $s.DynamicJson = '[{"name":"a''; calc"}]'
        { Get-Dyn four -ErrorAction Stop } | Should -Throw '*refused*'
    }
    It 'complete live values once, quoted, and give none on a timeout' {
        $s.CompletionJson = '[{"text":"a b"},{"text":"; calc"}]'
        $q = $s.CompletionQueries
        (TabExpansion2 'Get-Dyn -Live ' 14).CompletionMatches.CompletionText | Should -Be "'a b'", "'; calc'"
        $null = TabExpansion2 'Get-Dyn -Live ' 14
        $s.CompletionQueries | Should -Be ($q + 1)
        $s.QueryError = [Microsoft.PowerShell.Mxc.MxcException]::new('MxcQueryTimeout', 'too slow', $null, $null, $null)
        { TabExpansion2 'Get-Dyn -Live zz' 16 } | Should -Not -Throw
        $s.QueryError = $null
    }
}

