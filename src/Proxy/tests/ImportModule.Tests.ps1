# Import-Module with containment (design D51), with doubles for the policy and session services.
BeforeAll { . $PSScriptRoot/ProxyTest.ps1; . $PSScriptRoot/ContainedAsk.ps1 }
AfterAll { Remove-Ask }

Describe 'Import-Module -MxcPolicy' {
    BeforeEach { Reset-Ask }
    It 'imports a proxy, and runs nothing of the module here' {
        $m = Import-Module AskPlain -MxcPolicy Mine -PassThru
        $m.MxcPolicy.Name | Should -Be Mine
        $m.Name | Should -Be AskPlain
        Get-Command Get-AskPlain | Should -Not -BeNullOrEmpty
        $MxcRanInHost | Should -BeNullOrEmpty
    }
    It 'passes its options on' {
        $m = Import-Module AskPlain -MxcPolicy Mine -LanguageMode ConstrainedLanguage -EndpointLanguageMode ConstrainedLanguage -StateSync None -NoHostPrompt -ShareVariable x -Prefix Zz -PassThru
        $m.MxcSession.Options.LanguageMode | Should -Be ConstrainedLanguage
        $m.MxcSession.Options.EndpointLanguageMode | Should -Be ConstrainedLanguage
        $m.MxcSession.Options.NoHostPrompt | Should -BeTrue
        $m.MxcSession.Options.ShareVariable | Should -Be x
        $m.MxcPolicy.Sidecar.StateSync | Should -Be None
        Get-Command Get-ZzAskPlain | Should -Not -BeNullOrEmpty
    }
    It 'takes a session' {
        $first = Import-Module AskPlain -MxcPolicy Mine -PassThru
        (Import-Module AskOther -MxcSession $first.MxcSession -PassThru).MxcSession | Should -Be $first.MxcSession
        Get-MxcErrorId { Import-Module AskOther -MxcSession $first.MxcSession -MxcPolicy Mine } | Should -Be MxcUnsupportedParameter
    }
    It 'takes names, specifications, module objects and pipeline input' {
        ('AskPlain', 'AskOther' | Import-Module -MxcPolicy Mine -PassThru).MxcPolicy.Name | Should -Be Mine, Mine
        Reset-Ask
        (Import-Module -FullyQualifiedName @{ ModuleName = 'AskPlain'; RequiredVersion = '1.0' } -MxcPolicy Mine -PassThru).MxcPolicy.Name | Should -Be Mine
        Get-MxcErrorId { Import-Module -FullyQualifiedName @{ ModuleName = 'AskPlain'; ModuleVersion = '2.0' } -MxcPolicy Mine } | Should -Be MxcModuleNotFound
        Get-MxcErrorId { Import-Module -FullyQualifiedName @{ ModuleName = 'AskPlain'; ModuleVersion = '1.0'; Guid = [guid]::NewGuid() } -MxcPolicy Mine } | Should -Be MxcModuleNotFound
        Reset-Ask
        (Get-Module AskPlain -ListAvailable | Import-Module -MxcPolicy Mine -PassThru).MxcPolicy.Name | Should -Be Mine
        $MxcRanInHost | Should -BeNullOrEmpty
    }
    It 'imports into the caller''s scope, or the one asked for' {
        # Fresh modules stand for callers with a scope of their own.
        $inner = New-Module { function Test-Default { Import-Module AskPlain -MxcPolicy Mine; [bool](Test-Path function:Get-AskPlain) }; function Test-Global { Import-Module AskOther -MxcPolicy Mine -Scope Global }; function Test-Local { Import-Module AskOther -MxcPolicy Mine -Scope Local; [bool](Test-Path function:Get-AskOther) } }
        & $inner { Test-Default } | Should -BeTrue
        Test-Path function:global:Get-AskPlain | Should -BeFalse
        & $inner { Test-Local } | Should -BeTrue
        Test-Path function:global:Get-AskOther | Should -BeFalse
        & $inner { Get-Module AskOther | Remove-Module }
        & $inner { Test-Global }
        Test-Path function:global:Get-AskOther | Should -BeTrue
    }
    It 'imports a proxy that is already loaded into the scope asked for, with <_>' -ForEach 'Import-Module', 'Import-MxcModule' {
        $caller = New-Module { function Load($Command, $With) { & $Command AskPlain -MxcPolicy Mine @With; [bool](Test-Path function:Get-AskPlain) } }
        & $caller { param($c) Load $c @{} } $_ | Should -BeTrue
        Test-Path function:global:Get-AskPlain | Should -BeFalse
        $proxy = & $caller { Get-Module AskPlain }
        $null = & $caller { param($c) Load $c @{ Global = $true } } $_
        Test-Path function:global:Get-AskPlain | Should -BeTrue
        # Loaded for everyone now, and imported into a scope of its own by another caller.
        $other = New-Module { function Load($Command) { & $Command AskPlain -MxcPolicy Mine -Scope Local; [bool](Get-Module AskPlain) } }
        & $other { param($c) Load $c } $_ | Should -BeTrue
        Get-Module AskPlain | Should -Be $proxy -Because 'it is the same proxy, not a second one'
        $MxcRanInHost | Should -BeNullOrEmpty
    }
    It 'refuses -<Name>, which containment can''t honour, by name' -ForEach @(
        @{ Name = 'ArgumentList'; With = @{ ArgumentList = 1 } }, @{ Name = 'Function'; With = @{ Function = 'x' } }, @{ Name = 'Cmdlet'; With = @{ Cmdlet = 'x' } }
        @{ Name = 'Variable'; With = @{ Variable = 'x' } }, @{ Name = 'Alias'; With = @{ Alias = 'x' } }, @{ Name = 'AsCustomObject'; With = @{ AsCustomObject = $true } }
        @{ Name = 'SkipEditionCheck'; With = @{ SkipEditionCheck = $true } }, @{ Name = 'UseWindowsPowerShell'; With = @{ UseWindowsPowerShell = $true } }) {
        $e = try { Import-Module AskPlain -MxcPolicy Mine @With; $null } catch { $_ }
        $e.FullyQualifiedErrorId | Should -BeLike 'MxcUnsupportedParameter,*'
        "$e" | Should -BeLike "*-$Name *"
        $e.Exception.Field | Should -Be $Name
        Get-Module AskPlain | Should -BeNullOrEmpty
        # A module that must be contained is refused the same way, without -MxcPolicy.
        Get-MxcErrorId { Import-Module AskYes @With } | Should -Be MxcUnsupportedParameter
        $MxcRanInHost | Should -BeNullOrEmpty
    }
    It 'refuses -Assembly, and a module without a file' {
        Get-MxcErrorId { Import-Module -Assembly ([psobject].Assembly) -MxcPolicy Mine } | Should -Be MxcUnsupportedParameter
        Get-MxcErrorId { New-Module -Name InMemory { } | Import-Module -MxcPolicy Mine } | Should -Be MxcUnsupportedParameter
    }
    It 'never falls back: <Case>' -ForEach @(@{ Case = 'unknown module'; Do = { Import-Module NoSuchModule -MxcPolicy Mine }; Id = 'MxcModuleNotFound' }, @{ Case = 'unknown policy'; Do = { Import-Module AskPlain -MxcPolicy NoSuchPolicy }; Id = 'MxcPolicyNotFound' }
        @{ Case = 'an option without a policy'; Do = { Import-Module AskPlain -LanguageMode ConstrainedLanguage }; Id = 'MxcPolicyRequired' }) {
        Get-MxcErrorId $Do | Should -Be $Id
        $MxcRanInHost | Should -BeNullOrEmpty
    }
}

Describe 'Import-Module of a module that asks for containment' {
    BeforeEach { Reset-Ask }
    It 'uses the module''s own policy, however the module is named' {
        foreach ($do in { Import-Module AskYes -PassThru }, { Import-Module "$mods/AskYes" -PassThru }, { Import-Module "$mods/AskYes/AskYes.psd1" -PassThru }, { Import-Module "$mods/AskYes/AskYes.psm1" -PassThru }, { Import-Module AskY* -PassThru },
            { Get-Module AskYes -ListAvailable | Import-Module -PassThru }, { Import-Module -FullyQualifiedName AskYes -PassThru }, { 'AskYes' | Import-Module -PassThru }) {
            Reset-Ask
            (& $do).MxcPolicy.Name | Should -Be own -Because "$do"
            $MxcRanInHost | Should -BeNullOrEmpty -Because "$do"
        }
    }
    It 'refuses it without a policy, and takes one from the caller' {
        Get-MxcErrorId { Import-Module AskNoPolicy } | Should -Be MxcPolicyRequired
        (Import-Module AskNoPolicy -MxcPolicy Mine -PassThru).MxcPolicy.Name | Should -Be Mine
        $MxcRanInHost | Should -BeNullOrEmpty
    }
    It 'refuses a key it can''t read' {
        Get-MxcErrorId { Import-Module AskBroken } | Should -Be MxcManifestKeyInvalid
        $MxcRanInHost | Should -BeNullOrEmpty
    }
    It 'loads a module that names a policy but does not require it, as before' {
        (Import-Module AskOptional -PassThru).MxcPolicy | Should -BeNullOrEmpty
        $MxcRanInHost | Should -Be AskOptional
    }
    It 'contains it in a list, and loads the others here' {
        (Import-Module AskPlain, AskYes, AskOther -PassThru | ForEach-Object { "$($_.Name)=$($_.MxcPolicy.Name)" }) | Should -Be 'AskPlain=', 'AskYes=own', 'AskOther='
        $MxcRanInHost | Should -Be AskPlain, AskOther
    }
    It 'refuses a pattern that matches it and others' {
        Get-MxcErrorId { Import-Module Ask[PY]* } | Should -Be MxcContainmentUndecided
        $MxcRanInHost | Should -BeNullOrEmpty
    }
    It 'refuses a module that would load it here (<_>)' -ForEach 'AskNeeds', 'AskNests', 'AskDeep' {
        $e = try { Import-Module $_ } catch { $_ }
        $e.FullyQualifiedErrorId | Should -BeLike 'MxcRequiredModuleContained,*'
        $e.Exception.Message | Should -BeLike '*AskYes*'
        $MxcRanInHost | Should -BeNullOrEmpty
    }
    It 'loads such a module when the contained one is there first' {
        Import-Module AskYes, AskNeeds
        (Get-Module AskYes).MxcPolicy.Name | Should -Be own
        $MxcRanInHost | Should -Be AskNeeds
    }
    It 'contains only the version that asks, and loads exactly the version it decided on' {
        New-AskModule AskVer '' AskVer/1.0 1.0; New-AskModule AskVer $asks AskVer/2.0 2.0
        (Import-Module AskVer -PassThru).MxcPolicy.Name | Should -Be own
        $MxcRanInHost | Should -BeNullOrEmpty
        Reset-Ask
        $m = Import-Module AskVer -MaximumVersion 1.* -PassThru
        $m.Version | Should -Be ([version]'1.0')
        $m.MxcPolicy | Should -BeNullOrEmpty
    }
}

Describe 'Import-Module with $PSModuleMxcPolicy' {
    BeforeEach { Reset-Ask }
    It 'contains what a rule matches, and nothing else' {
        $global:PSModuleMxcPolicy = @{ Match = @{ Name = 'AskPl*' }; MxcPolicy = 'Untrusted'; LanguageMode = 'ConstrainedLanguage' }
        $m = Import-Module AskPlain -PassThru
        $m.MxcPolicy.Name | Should -Be Untrusted
        $m.MxcPolicy.Sidecar.LanguageMode | Should -Be ConstrainedLanguage
        (Import-Module AskOther -PassThru).MxcPolicy | Should -BeNullOrEmpty
        $MxcRanInHost | Should -Be AskOther
    }
    It 'contains unsigned modules from outside $PSHOME, the example in the specification' {
        $global:PSModuleMxcPolicy = @{ Match = @{ Path = "$PSHOME/*" }; MxcPolicy = $null }, @{ Match = @{ Signed = $false }; MxcPolicy = 'Untrusted' }
        (Import-Module AskPlain -PassThru).MxcPolicy.Name | Should -Be Untrusted
        (Import-Module Microsoft.PowerShell.Utility -PassThru -Force).MxcPolicy | Should -BeNullOrEmpty
        $MxcRanInHost | Should -BeNullOrEmpty
    }
    It 'gives way to -MxcPolicy' {
        $global:PSModuleMxcPolicy = @{ MxcPolicy = 'Untrusted' }
        (Import-Module AskPlain -MxcPolicy Mine -PassThru).MxcPolicy.Name | Should -Be Mine
    }
    It 'refuses every import when it can''t be used' {
        foreach ($bad in @{ Match = @{ Nam = 'x' }; MxcPolicy = 'Untrusted' }, 'Untrusted', @{ Match = @{ Name = 'x' } }) {
            $global:PSModuleMxcPolicy = $bad
            Get-MxcErrorId { Import-Module AskPlain } | Should -Be MxcDefaultPolicyInvalid
        }
        $global:PSModuleMxcPolicy = @{ MxcPolicy = 'NoSuchPolicy' }
        Get-MxcErrorId { Import-Module AskPlain } | Should -Be MxcPolicyNotFound
        $MxcRanInHost | Should -BeNullOrEmpty
    }
    It 'refuses a module whose manifest computes what it loads, but only when there are rules' {
        New-AskModule AskOther 'RequiredModules = $env:NOTHING'
        try {
            $global:PSModuleMxcPolicy = @{ Match = @{ Name = 'AskPlain' }; MxcPolicy = 'Untrusted' }
            Get-MxcErrorId { Import-Module AskOther } | Should -Be MxcContainmentUndecided
        }
        finally { New-AskModule AskOther }
    }
    It 'still reports a module that does not exist as the built-in does' {
        $global:PSModuleMxcPolicy = @{ MxcPolicy = 'Untrusted' }
        Import-Module NoSuchModule -ErrorAction SilentlyContinue -ErrorVariable e
        $e[0].FullyQualifiedErrorId | Should -Be 'Modules_ModuleNotFound,Microsoft.PowerShell.Commands.ImportModuleCommand'
    }
    It 'refuses an assembly that a rule matches, because it is loaded already' {
        $global:PSModuleMxcPolicy = @{ MxcPolicy = 'Untrusted' }
        $dll = Join-Path $TestRoot AskAssembly.dll
        Add-Type 'public class AskAssembly { }' -OutputAssembly $dll
        $assembly = [Reflection.Assembly]::LoadFrom($dll)
        Get-MxcErrorId { Import-Module -Assembly $assembly } | Should -Be MxcUnsupportedParameter
    }
}

Describe 'PowerShell''s own modules (design D52)' {
    BeforeEach { Reset-Ask }
    It 'load here under a rule <Case>, and other modules are contained' -ForEach @(@{ Case = 'without conditions'; Rule = @{ MxcPolicy = 'Untrusted' } }, @{ Case = 'for unsigned modules'; Rule = @{ Match = @{ Signed = $false }; MxcPolicy = 'Untrusted' } }
        @{ Case = 'that names them'; Rule = @{ Match = @{ Name = 'Microsoft.PowerShell.*' }; MxcPolicy = 'Untrusted' }, @{ Match = @{ Name = 'Ask*' }; MxcPolicy = 'Untrusted' } }) {
        $global:PSModuleMxcPolicy = $Rule
        foreach ($name in Get-ChildItem (Join-Path $PSHOME Modules) -Directory -Name | Where-Object { $_ -in 'Microsoft.PowerShell.Utility', 'Microsoft.PowerShell.Management', 'Microsoft.PowerShell.Security', 'Microsoft.PowerShell.Archive', 'ThreadJob', 'Microsoft.PowerShell.ThreadJob' }) {
            $m = Import-Module $name -PassThru
            $m.MxcPolicy | Should -BeNullOrEmpty -Because $name
            $m.ModuleBase | Should -BeLike "$PSHOME*"
        }
        (Import-Module AskPlain -PassThru).MxcPolicy.Name | Should -Be Untrusted
        $MxcRanInHost | Should -BeNullOrEmpty
    }
    It 'are still refused with -MxcPolicy, because of their command names (D18)' {
        $version = (Get-Module Microsoft.PowerShell.Utility -ListAvailable)[0].Version
        $Sessions.Metadata['Microsoft.PowerShell.Utility'] = New-Metadata -Name Microsoft.PowerShell.Utility -Version $version -Commands @(@{ name = 'ConvertTo-Json'; kind = 'Cmdlet'; parameters = @() })
        foreach ($rule in $null, @{ MxcPolicy = 'Untrusted' }) {
            $global:PSModuleMxcPolicy = $rule
            $e = try { Import-Module Microsoft.PowerShell.Utility -MxcPolicy Mine } catch { $_ }
            $e.FullyQualifiedErrorId | Should -BeLike 'MxcReservedCommandName,*'
            "$e" | Should -BeLike '*would replace commands of PowerShell itself: ConvertTo-Json*'
        }
    }
    It 'are not what a link <Case> makes of another module' -ForEach @(@{ Case = 'to the module' }, @{ Case = 'through a second link' }) {
        $target = Join-Path $mods AskPlain
        $type = $IsWindows ? 'Junction' : 'SymbolicLink'
        $links = New-Item -ItemType Directory (Join-Path $TestRoot "links$([guid]::NewGuid().ToString('n'))")
        if ($Case -like '*second*') { $target = (New-Item -ItemType $type (Join-Path $links middle) -Target (Split-Path $target)).FullName | Join-Path -ChildPath AskPlain }
        $link = (New-Item -ItemType $type (Join-Path $links AskPlain) -Target $target).FullName
        try {
            $real = Invoke-Internal ProxyGeneration.ContainmentRule RealPath @("$link")
            $real | Should -Be (Invoke-Internal ProxyGeneration.ContainmentRule RealPath @("$mods/AskPlain".Replace('/', [IO.Path]::DirectorySeparatorChar)))
            $global:PSModuleMxcPolicy = @{ MxcPolicy = 'Untrusted' }
            (Import-Module "$link" -PassThru).MxcPolicy.Name | Should -Be Untrusted
        }
        finally { Get-ChildItem $links | ForEach-Object { $_.Delete() } }
    }
    It 'are recognised by the folder itself, not by how its path begins or by $PSHOME' {
        $inBox = { param($file) Invoke-Internal ProxyGeneration.ImportDecision IsInBox @($file) }
        & $inBox (Join-Path $PSHOME Modules x x.psd1) | Should -BeTrue
        & $inBox (Join-Path "${PSHOME}-other" Modules x x.psd1) | Should -BeFalse
        & $inBox (Join-Path $PSHOME .. x x.psd1) | Should -BeFalse
        # The case rule of the system.
        & $inBox (Join-Path $PSHOME.ToUpperInvariant() Modules x x.psd1) | Should -Be (-not $IsLinux)
    }
    It 'load through a link to $PSHOME too' {
        $link = New-Item -ItemType ($IsWindows ? 'Junction' : 'SymbolicLink') (Join-Path $TestRoot engine-link) -Target (Join-Path $PSHOME Modules Microsoft.PowerShell.Security)
        try { Invoke-Internal ProxyGeneration.ImportDecision IsInBox @((Join-Path $link.FullName Microsoft.PowerShell.Security.psd1)) | Should -BeTrue }
        finally { $link.Delete() }
    }
}
