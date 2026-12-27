# Nothing the cmdlets run may change, add or trip over a variable in the caller's scope (design D38).
BeforeAll {
    . $PSScriptRoot/ProxyTest.ps1
    # With a type and a format view, so that the import also asks the host about types.
    $folder = New-TestModule Widgets
    $Sessions.Metadata['Widgets'] = New-Metadata
    Set-Content (Join-Path $folder Widgets.format.ps1xml) '<Configuration><ViewDefinitions><View><Name>W</Name><ViewSelectedBy><TypeName>Widgets.Widget</TypeName></ViewSelectedBy><TableControl><TableRowEntries><TableRowEntry><TableColumnItems><TableColumnItem><PropertyName>Name</PropertyName></TableColumnItem></TableColumnItems></TableRowEntry></TableRowEntries></TableControl></View></ViewDefinitions></Configuration>'
    $psd1 = Join-Path $folder Widgets.psd1
    Set-Content $psd1 ((Get-Content $psd1 -Raw).TrimEnd().TrimEnd('}') + "`nFormatsToProcess = 'Widgets.format.ps1xml' }")
    $policy = New-TestPolicy

    # Every name used by a script in the component's sources, now or before, and those of the cmdlets' parameters.
    $names = 'command', 'arguments', 'module', 'mxc', 'name', 'prefix', 'force', 'global', 'passThru', 'typeName', 'moduleInfo', 'noClobber', 'proxy', 'm', 'a', 'c', 'n', 'v'
    $assign = ($names | ForEach-Object { "`$$_ = 'mine-$_'" }) -join '; '
    $read = ($names | ForEach-Object { "`"`$$_`"" }) -join ', '
    $calls = [ordered]@{
        'the first import'      = 'Import-MxcModule $folder -MxcPolicy $policy'
        'a cached import'       = 'Import-MxcModule $folder -MxcPolicy $policy'
        'an import that is already there' = 'Import-MxcModule $folder -MxcPolicy $policy'
        'a forced import'       = 'Import-MxcModule $folder -MxcPolicy $policy -Force'
        'an import with every option' = 'Import-MxcModule $folder -MxcPolicy $policy -Prefix My -Global -DisableNameChecking -NoClobber -PassThru'
        'Remove-Module'         = 'Remove-Module Widgets'
        'New-MxcProxyModule'    = 'New-MxcProxyModule $folder -MxcPolicy $policy'
        'Get-MxcProxyCache'     = 'Get-MxcProxyCache Widgets'
        'Clear-MxcProxyCache'   = 'Clear-MxcProxyCache Widgets -Confirm:$false'
    }
    # Runs a call in the state it needs, and reports what the caller's scope holds afterwards.
    function Test-Scope([string] $Case, [string] $Kind) {
        Get-Module Widgets | Remove-Module; Clear-MxcProxyCache Widgets -Confirm:$false
        if ($Case -ne 'the first import') { Import-MxcModule $folder -MxcPolicy $policy; if ($Case -eq 'a cached import') { Remove-Module Widgets } }
        $body = "$assign; `$before = `$after = `$out = `$null; `$before = (Get-Variable -Scope Local).Name; `$out = @($($calls[$Case])); `$after = (Get-Variable -Scope Local).Name; [pscustomobject]@{ Values = @($read); Added = @(`$after | Where-Object { `$_ -notin `$before }) -join ','; Args = `"`$args`"; Loaded = [bool](Get-Module Widgets) }"
        # In a function PowerShell optimizes the variables, and writing one from outside is an error. A dot-sourced file
        # has ordinary variables, which would be overwritten without a word.
        if ($Kind -eq 'function') { & ([scriptblock]::Create($body)) one two }
        else { $file = Join-Path $TestRoot "s$([guid]::NewGuid().ToString('n')).ps1"; Set-Content $file $body; & { . $file one two } }
    }
}
AfterAll { Remove-TestRoot }

Describe 'The caller''s variables' {
    It 'are left alone in a <Kind> by <Case>' -ForEach @(
        foreach ($kind in 'function', 'script') {
            foreach ($case in 'the first import', 'a cached import', 'an import that is already there', 'a forced import', 'an import with every option', 'Remove-Module', 'New-MxcProxyModule', 'Get-MxcProxyCache', 'Clear-MxcProxyCache') { @{ Kind = $kind; Case = $case } }
        }
    ) {
        $r = Test-Scope $Case $Kind
        $r.Values | Should -Be ($names | ForEach-Object { "mine-$_" })
        $r.Added | Should -BeNullOrEmpty
        $r.Args | Should -Be 'one two'
        $r.Loaded | Should -Be ($Case -ne 'Remove-Module')
    }
    It 'called $command and $arguments don''t stop an import in a function' {
        Get-Module Widgets | Remove-Module
        function Use-Module { $command = 'mine'; $arguments = 'mine'; Import-MxcModule $folder -MxcPolicy $policy; Remove-Module Widgets; "$command $arguments" }
        Use-Module | Should -Be 'mine mine'
    }
}
