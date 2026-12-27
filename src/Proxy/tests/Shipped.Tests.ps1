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

Describe 'Proxy data shipped by the author' {
    BeforeEach {
        Get-Module Shipped | Remove-Module
        Clear-MxcProxyCache
        $Sessions.Metadata['Shipped'] = New-Metadata -Name Shipped -Commands @{ name = 'Get-Shipped'; kind = 'Function' }
        $script:f = New-TestModule Shipped
        $script:out = Join-Path $f MxcProxy
        $null = New-MxcProxyModule -Path $f -OutputPath $out
        $Sessions.Metadata.Remove('Shipped')   # asking a container now would fail
    }
    It 'makes the first import need no container' {
        Import-MxcModule $f -MxcPolicy $policy
        (Get-Command Get-Shipped).Module.Name | Should -Be Shipped
    }
    It 'contributes data only: its script is never loaded' {
        Set-Content (Join-Path $out Shipped.proxy.psm1) "Set-Content '$TestRoot/pwned' x; function Get-Shipped {}"
        Set-Content (Join-Path $out Shipped.psd1) "@{ RootModule = 'Shipped.proxy.psm1'; ModuleVersion = '1.2.3'; ScriptsToProcess = 'Shipped.proxy.psm1' }"
        # With matching hashes, so that it is not the damage that keeps them out.
        $info = Join-Path $out mxc.json; $i = Get-Content $info -Raw | ConvertFrom-Json -AsHashtable
        foreach ($n in 'Shipped.proxy.psm1', 'Shipped.psd1') { $i.files.ContainsKey($n) | Should -BeTrue; $i.files[$n] = (Get-FileHash (Join-Path $out $n)).Hash }
        $i | ConvertTo-Json -Depth 9 | Set-Content $info
        Import-MxcModule $f -MxcPolicy $policy
        Join-Path $TestRoot pwned | Should -Not -Exist
        (Get-Command Get-Shipped).Definition | Should -Match MxcProxyInvoker
        (Get-Module Shipped).ModuleBase | Should -Not -BeLike "$f*"
    }
    It 'is validated like any other metadata' {
        $json = Join-Path $out metadata.json; $info = Join-Path $out mxc.json
        (Get-Content $json -Raw).Replace('Get-Shipped', "Get-A'; calc; '") | Set-Content $json -NoNewline
        $i = Get-Content $info -Raw | ConvertFrom-Json -AsHashtable
        $i.files['metadata.json'] = (Get-FileHash $json).Hash
        $i | ConvertTo-Json -Depth 9 | Set-Content $info
        # Refused, so the container is asked, which has no answer here.
        { Import-MxcModule $f -MxcPolicy $policy } | Should -Throw
        Get-Module Shipped | Should -BeNullOrEmpty
    }
    It 'is ignored after the module changed' {
        Add-Content (Join-Path $f Shipped.psm1) '# changed'
        { Import-MxcModule $f -MxcPolicy $policy } | Should -Throw
    }
    It 'is written only to a folder that is empty or its own' {
        $Sessions.Metadata['Shipped'] = New-Metadata -Name Shipped -Commands @{ name = 'Get-Shipped'; kind = 'Function' }
        $other = New-Item -ItemType Directory (Join-Path $TestRoot documents) -Force; Set-Content (Join-Path $other thesis.txt) x
        Get-MxcErrorId { New-MxcProxyModule $f $other.FullName } | Should -Be MxcProxyOutputPath
        Join-Path $other thesis.txt | Should -Exist
        { New-MxcProxyModule $f $out } | Should -Not -Throw
    }
    It 'fills the cache without -OutputPath and does nothing with -WhatIf' {
        $Sessions.Metadata['Shipped'] = New-Metadata -Name Shipped -Commands @{ name = 'Get-Shipped'; kind = 'Function' }
        New-MxcProxyModule $f -MxcPolicy $policy -WhatIf
        Get-MxcProxyCache Shipped | Should -BeNullOrEmpty
        (New-MxcProxyModule $f -MxcPolicy $policy).Path | Should -Be (Get-MxcProxyCache Shipped).Path
        @($Sessions.All | Where-Object { $_.Modules -contains (Join-Path $f Shipped.psd1) }).Count | Should -Be 0
    }
}
