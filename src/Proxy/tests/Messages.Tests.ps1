# What errors and warnings tell the user (docs/error-messages.md): what was attempted, what went wrong with the actual values, and what to do.
BeforeAll {
    . $PSScriptRoot/ProxyTest.ps1
    $script:policy = New-TestPolicy
    $Sessions.Metadata['Widgets'] = New-Metadata
    $script:folder = New-TestModule Widgets
    function Get-Failure([scriptblock] $Do) { try { $null = & $Do } catch { return $_ }; throw 'Nothing was refused.' }
    function Import-Quiet([string] $Path) { $null = Import-MxcModule $Path -MxcPolicy $policy -Force -WarningVariable w -WarningAction SilentlyContinue; "$w" }
}
AfterAll { Remove-TestRoot }

Describe 'An error' {
    It 'about a missing module names the version, the place and how to look: <Case>' -ForEach @(
        @{ Case = 'by name'; Do = { Import-MxcModule NoSuchModule -MinimumVersion 2.0 -MxcPolicy $policy }; Says = "*'NoSuchModule' with version 2.0 or later*PSModulePath*Get-Module -ListAvailable*" }
        @{ Case = 'by path'; Do = { Import-MxcModule (Join-Path $TestRoot nowhere) -MxcPolicy $policy }; Says = '*found at *nowhere. Give the path*' }
        @{ Case = 'Import-Module'; Do = { Import-Module NoSuchModule -RequiredVersion 3.0 -MxcPolicy $policy }; Says = "*'NoSuchModule' with version 3.0 was found*" }
        @{ Case = 'another version'; Do = { Import-MxcModule $folder -RequiredVersion 9.0 -MxcPolicy $policy }; Says = '*has version 1.2.3, and version 9.0 was asked for*' }
    ) {
        $e = Get-Failure $Do
        $e.FullyQualifiedErrorId | Should -BeLike 'MxcModuleNotFound,*'
        "$e" | Should -BeLike $Says
    }
    It 'about a file keeps the system''s own error as its cause' {
        $blocked = Join-Path $TestRoot blocked; Set-Content $blocked x
        # The folder of the output would be below a file.
        $e = Get-Failure { New-MxcProxyModule $folder (Join-Path $blocked below) -MxcPolicy $policy }
        $e.FullyQualifiedErrorId | Should -BeLike 'MxcProxyFileError,*'
        "$e" | Should -BeLike "New-MxcProxyModule $folder stopped*blocked*Check that*"
        $e.Exception.InnerException | Should -BeOfType IO.IOException
    }
    It 'about $PSModuleMxcPolicy names the rule and the value: <Says>' -ForEach @(
        @{ Rule = { @{ MxcPolicy = 'a' }, @{ Match = @{ Nam = 'x' }; MxcPolicy = 'a' } }; Says = "*rule 2: the condition 'Nam' with the value 'x'*" }
        @{ Rule = { @{ Match = 5; MxcPolicy = 'a' } }; Says = "*rule 1: Match is '5', not an object*" }
        @{ Rule = { @{ LanguageMode = 'Loose'; MxcPolicy = 'a' } }; Says = "*rule 1: LanguageMode is 'Loose', not one of FullLanguage*" }
        @{ Rule = { @{ Match = @{ Name = 'x' } } }; Says = '*rule 1: it has no MxcPolicy*' }
    ) {
        $PSModuleMxcPolicy = @(& $Rule)
        $e = Get-Failure { Import-MxcModule $folder }
        $e.FullyQualifiedErrorId | Should -BeLike 'MxcDefaultPolicyInvalid,*'
        "$e" | Should -BeLike $Says
        "$e" | Should -BeLike '*Correct the variable*'
    }
    It 'about a session says what differs' {
        $session = $Sessions.GetOrCreate($policy, [Microsoft.PowerShell.Mxc.MxcSessionOptions]@{ LanguageMode = 'ConstrainedLanguage'; Dedicated = $true })
        try { $e = Get-Failure { Import-MxcModule $folder -MxcSession $session -LanguageMode FullLanguage } } finally { $session.Dispose() }
        $e.FullyQualifiedErrorId | Should -BeLike 'MxcSessionMismatch,*'
        "$e" | Should -BeLike '*LanguageMode is FullLanguage for the module and ConstrainedLanguage in the session*without -MxcSession*'
    }
    It 'about metadata names the module, the item and its value, and shows none of a broken document' {
        $Sessions.Metadata['Bad'] = New-Metadata -Name Bad -Commands @{ name = 'Get-Bad'; kind = 'Workflow' }
        $path = New-TestModule Bad
        $e = Get-Failure { Import-MxcModule $path -MxcPolicy $policy }
        "$e" | Should -BeLike "No proxy was made for Bad 1.2.3 (*Bad.psd1)*'Get-Bad' has the kind 'Workflow', not Cmdlet*"
        $e.Exception.InnerException | Should -BeOfType Microsoft.PowerShell.Mxc.MxcException
        $Sessions.Metadata['Bad'] = "{`n`"SECRET`": SECRET"
        $e = Get-Failure { Import-MxcModule $path -MxcPolicy $policy }
        "$e" | Should -BeLike '*not valid JSON (line 2, byte *'
        "$e" | Should -Not -BeLike '*SECRET*'
    }
    It 'about a manifest names the setting and its value' {
        $path = New-TestModule Computed
        Set-Content (Join-Path $path Computed.psd1) "@{ ModuleVersion = (Get-Date).Year; RootModule = 'Computed.psm1' }"
        "$(Get-Failure { Import-MxcModule $path -MxcPolicy $policy })" | Should -BeLike '*ModuleVersion in *Computed.psd1 is a computed value*Write it as*'
        Set-Content (Join-Path $path Computed.psd1) "@{ ModuleVersion = '1.0'; RootModule = 'Computed.psm1'; PrivateData = @{ PSData = @{ Mxc = @{ Required = 'yes' } } } }"
        "$(Get-Failure { Import-MxcModule $path -MxcPolicy $policy })" | Should -BeLike "*Computed.psd1 can't be used: Required is 'yes', not `$true or `$false*"
    }
}

Describe 'A fallback warns which one it is, and why' {
    BeforeEach { Get-Module Widgets | Remove-Module; Clear-MxcProxyCache; $null = Import-Quiet $folder; $script:entry = (Get-MxcProxyCache Widgets).Path }
    It 'a cached proxy that is generated again: <Case>' -ForEach @(
        @{ Case = 'a changed file'; Do = { Add-Content (Join-Path $entry Widgets.psd1) '#' }; Why = "'Widgets.psd1' was changed" }
        @{ Case = 'a missing file'; Do = { Remove-Item (Join-Path $entry Widgets.psd1) }; Why = "a file can't be read (*" }
        @{ Case = 'a broken mxc.json'; Do = { Set-Content (Join-Path $entry mxc.json) x }; Why = "mxc.json can't be read (*" }
    ) {
        & $Do
        Import-Quiet $folder | Should -BeLike "Widgets: the cached proxy in $entry is not used, because $Why*generated again."
        Import-Quiet $folder | Should -BeNullOrEmpty
    }
    It 'a shipped proxy that no longer fits the module' {
        $Sessions.Metadata['Old'] = New-Metadata -Name Old
        $path = New-TestModule Old; $out = Join-Path $path MxcProxy
        $null = New-MxcProxyModule $path $out -MxcPolicy $policy
        Import-Quiet $path | Should -BeNullOrEmpty
        Add-Content (Join-Path $path Old.psm1) '# changed'
        Import-Quiet $path | Should -BeLike "Old: the proxy shipped in $out is not used, because the module's files are not the ones it was made from*in its container instead."
    }
}

Describe 'Clear-MxcProxyCache' {
    It 'goes on after an entry it can''t delete, and sums up at the end' {
        $null = Import-Quiet $folder
        $good = @(Get-MxcProxyCache Widgets)[0]
        $strange = [Microsoft.PowerShell.Mxc.ProxyGeneration.ProxyCacheEntry]::new()
        [Microsoft.PowerShell.Mxc.ProxyGeneration.ProxyCacheEntry].GetProperty('Path').SetValue($strange, $TestRoot)
        $strange, $good | Clear-MxcProxyCache -ErrorVariable e -ErrorAction SilentlyContinue -WarningVariable w -WarningAction SilentlyContinue
        $good.Path | Should -Not -Exist
        $TestRoot | Should -Exist
        $e.Count | Should -Be 1
        "$w" | Should -BeLike "1 of 2 cached proxies were not deleted: $TestRoot (MxcProxyCachePath)*"
    }
}
