BeforeAll {
    . $PSScriptRoot/ProxyTest.ps1
    $Sessions.Metadata['Widgets'] = New-Metadata
    function New-MxcKeyModule([string] $Key, [hashtable] $Files = @{ 'own.mxc.json' = 'own' }) { New-TestModule -Manifest "PrivateData = @{ PSData = @{ Mxc = $Key } }" -Files $Files }
}
AfterAll { Remove-TestRoot }

Describe 'The Mxc manifest key' {
    BeforeEach { Get-Module Widgets | Remove-Module; $Policies.Gaps.Clear(); $script:policy = New-TestPolicy }
    It 'is enough on its own' {
        $m = Import-MxcModule (New-MxcKeyModule "@{ Policy = 'own.mxc.json'; LanguageMode = 'ConstrainedLanguage'; Required = `$true }") -PassThru
        $m.MxcPolicy.ReadOnlyPaths | Should -Be 'file:own'
        $m.MxcPolicy.Sidecar.LanguageMode | Should -Be ConstrainedLanguage
    }
    It 'intersects with the caller''s policy' {
        $m = Import-MxcModule (New-MxcKeyModule "@{ Policy = 'own.mxc.json' }") -MxcPolicy $policy -PassThru
        $m.MxcPolicy.Name | Should -Be 'BuildTools&own.mxc'
    }
    It 'keeps the stricter language mode and says so' {
        $f = New-MxcKeyModule "@{ LanguageMode = 'ConstrainedLanguage' }"
        $m = Import-MxcModule $f -MxcPolicy $policy -LanguageMode FullLanguage -PassThru -WarningVariable w -WarningAction SilentlyContinue
        $m.MxcPolicy.Sidecar.LanguageMode | Should -Be ConstrainedLanguage
        "$w" | Should -Match 'not FullLanguage'
        (Import-MxcModule $f -MxcPolicy $policy -LanguageMode NoLanguage -PassThru).MxcPolicy.Sidecar.LanguageMode | Should -Be NoLanguage
    }
    It 'fails closed on <Key>' -ForEach @(
        @{ Key = "@{ Policy = '../outside.json' }" }, @{ Key = "@{ Policy = 'missing.json' }" }, @{ Key = "@{ Policy = 5 }" }, @{ Key = "@{ LanguageMode = 'Loose' }" }
        @{ Key = "@{ Required = 'no' }" }, @{ Key = "@{ Polcy = 'own.mxc.json' }" }, @{ Key = "'yes'" }, @{ Key = '$(Get-Date)' }
    ) {
        Set-Content (Join-Path $TestRoot modules/outside.json) x -Force -ErrorAction Ignore
        Get-MxcErrorId { Import-MxcModule (New-MxcKeyModule $Key) -MxcPolicy $policy } | Should -Be MxcManifestKeyInvalid
    }
    It 'fails closed when PrivateData can''t be read' {
        Get-MxcErrorId { Import-MxcModule (New-TestModule -Manifest 'PrivateData = $(Get-Date)') -MxcPolicy $policy } | Should -Be MxcManifestKeyInvalid
    }
}

Describe 'Refused policies' {
    BeforeEach { Get-Module Widgets | Remove-Module; $Policies.Gaps.Clear(); $script:policy = New-TestPolicy }
    BeforeAll { $script:folder = New-TestModule }

    It 'refuses rules that are not enforced, with the policy as target and the field named' {
        $Policies.Gaps.Add([Microsoft.PowerShell.Mxc.MxcEnforcementGap]::new('bubblewrap', 'ui.clipboard', 'not described'))
        $e = try { Import-MxcModule $folder -MxcPolicy $policy } catch { $_ }
        $e.FullyQualifiedErrorId | Should -Match '^MxcUnenforcedPolicy'
        $e.TargetObject | Should -BeOfType ([Microsoft.PowerShell.Mxc.MxcPolicy])
        "$e" | Should -Match 'ui.clipboard'
        Get-Module Widgets | Should -BeNullOrEmpty
        Import-MxcModule $folder -MxcPolicy $policy -AllowUnenforced -WarningVariable w -WarningAction SilentlyContinue
        "$w" | Should -Match 'ui.clipboard'
        (Get-Module Widgets).MxcSession.Options.AllowUnenforced | Should -BeTrue
    }
    It 'refuses a permissive policy hidden in <Section>, even with -AllowUnenforced' -ForEach @(
        @{ Section = 'captureDenials'; Json = '{"captureDenials":{"mode":"allow"}}' }, @{ Section = 'a new mode'; Json = '{"captureDenials":{"mode":"other"}}' }
        @{ Section = 'capabilities'; Json = '{"capabilities":["permissiveLearningMode"]}' }, @{ Section = 'a flag'; Json = '{"x":{"permissive":true}}' }
    ) {
        $policy.ExtensionJson['processContainer'] = $Json
        Get-MxcErrorId { Import-MxcModule $folder -MxcPolicy $policy -AllowUnenforced } | Should -Be MxcPermissivePolicy
    }
    It 'refuses a permissive capability, and accepts deny-and-record' {
        $policy.ExtensionJson['processContainer'] = '{"captureDenials":{"mode":"block"},"learningMode":true}'
        { Import-MxcModule $folder -MxcPolicy $policy } | Should -Not -Throw
        $policy.Capabilities.Add('permissiveLearningMode')
        Get-MxcErrorId { Import-MxcModule $folder -MxcPolicy $policy } | Should -Be MxcPermissivePolicy
    }
    It 'refuses a policy that lets the container write to the proxy cache' {
        $policy.ReadWritePaths.Add($TestRoot)
        Get-MxcErrorId { Import-MxcModule $folder -MxcPolicy $policy } | Should -Be MxcHostFolderWritable
    }
    It 'warns when the module folder is not granted' {
        $p = [Microsoft.PowerShell.Mxc.MxcPolicy]::new(); $p.Name = 'None'
        Import-MxcModule $folder -MxcPolicy $p -WarningVariable w -WarningAction SilentlyContinue
        "$w" | Should -Match 'does not grant read access'
    }
    It 'refuses a session whose policy is looser than what applies to the module' {
        $f = New-MxcKeyModule "@{ Policy = 'own.mxc.json' }"
        $s = $Sessions.GetOrCreate($policy, [Microsoft.PowerShell.Mxc.MxcSessionOptions]@{ Dedicated = $true })
        Get-MxcErrorId { Import-MxcModule $f -MxcSession $s } | Should -Be MxcSessionMismatch
        $s.State | Should -Not -Be Closed
        Get-MxcErrorId { Import-MxcModule (New-TestModule) -MxcSession $s -LanguageMode ConstrainedLanguage } | Should -Be MxcSessionMismatch
    }
}

Describe '$PSModuleMxcPolicy' {
    BeforeEach { Get-Module Widgets | Remove-Module; $Policies.Gaps.Clear(); $script:policy = New-TestPolicy }
    BeforeAll { $script:folder = New-TestModule; $Policies.User['Loose'] = New-TestPolicy Loose; $Policies.User['Tight'] = New-TestPolicy Tight }
    AfterEach { Remove-Variable PSModuleMxcPolicy -Scope Global -ErrorAction Ignore }

    It 'supplies a policy by the first rule that matches' {
        $global:PSModuleMxcPolicy = @(@{ Match = @{ Name = 'Other*' }; MxcPolicy = 'Loose' }, @{ Match = @{ Name = 'Wid*'; Path = "$TestRoot*" }; MxcPolicy = 'Tight'; LanguageMode = 'ConstrainedLanguage' })
        $m = Import-MxcModule $folder -PassThru
        "$($m.MxcPolicy)" | Should -Be Tight
        $m.MxcPolicy.Sidecar.LanguageMode | Should -Be ConstrainedLanguage
        "$((Import-MxcModule $folder -MxcPolicy $policy -PassThru).MxcPolicy)" | Should -Be BuildTools
    }
    It 'fails on a rule it does not understand' {
        $global:PSModuleMxcPolicy = @{ Match = @{ Nme = 'x' }; MxcPolicy = 'Tight' }
        Get-MxcErrorId { Import-MxcModule $folder } | Should -Be MxcDefaultPolicyInvalid
    }
}

Describe 'Machine policy file' {
    BeforeAll {
        function Read-Config([string] $Json) { $f = Join-Path $TestRoot "c$([guid]::NewGuid().ToString('n')).json"; Set-Content $f $Json; Invoke-Internal ProxyGeneration.MachineContainment Load @($f) }
        function Test-Rule([string] $Json, [string] $Folder) {
            $c = Read-Config "{`"ModuleContainment`":{`"Rules`":[$Json]}}"
            $flags = [Reflection.BindingFlags]'Instance,Public,NonPublic'
            $rules = $c.GetType().GetProperty('Rules', $flags).GetValue($c)
            $m = [Microsoft.PowerShell.Mxc.ProxyGeneration.ModuleSource]::Resolve($Folder, $Folder, '', $null, $null, $null)
            $sig = [Func[ValueTuple[bool, string]]] { [ValueTuple[bool, string]]::new($script:signed, $script:publisher) }
            $rules[0].GetType().GetMethod('Matches', $flags).Invoke($rules[0], @($m, $sig))
        }
        $script:folder = New-TestModule
        # The policy of the rule that decides, "exempt", "none", or the refusal with the rule it names.
        function Get-Decision([string] $Rules, [switch] $CannotVerify, [switch] $Loose) {
            $c = Read-Config "{`"ModuleContainment`":{`"Rules`":[$Rules]}}"
            $list = $c.GetType().GetProperty('Rules', [Reflection.BindingFlags]'Instance,Public,NonPublic').GetValue($c)
            $m = [Microsoft.PowerShell.Mxc.ProxyGeneration.ModuleSource]::Resolve($folder, $folder, '', $null, $null, $null)
            $sig = [Func[ValueTuple[bool, string]]] { if ($CannotVerify) { throw 'asked for a signature' }; [ValueTuple[bool, string]]::new($script:signed, $script:publisher) }
            $decide = $m.GetType().Assembly.GetType('Microsoft.PowerShell.Mxc.ProxyGeneration.ContainmentRule').GetMethod('Decide', [Reflection.BindingFlags]'Static,NonPublic')
            try { $r = $decide.Invoke($null, [object[]]@($list, $m, $sig, (-not $CannotVerify), (-not $Loose))) }
            catch {
                $e = $_.Exception; while ($e -isnot [Microsoft.PowerShell.Mxc.MxcException]) { if (-not $e.InnerException) { throw }; $e = $e.InnerException }
                $e.ErrorId | Should -Be MxcMachinePolicyUnverifiable
                return $e.Message -match 'rule \d+ \(.*?\)' ? "refused: $($Matches[0])" : "refused: $($e.Message)"
            }
            if ($null -eq $r) { return 'none' }
            $r.GetType().GetField('Policy', [Reflection.BindingFlags]'Instance,Public').GetValue($r) ?? 'exempt'
        }
    }
    It 'is optional' {
        Invoke-Internal ProxyGeneration.MachineContainment Load @((Join-Path $TestRoot none.json)) | Should -BeNullOrEmpty
        Read-Config '{ "ExecutionPolicy": "RemoteSigned", /* comment */ }' | Should -BeNullOrEmpty
    }
    It 'fails closed on <Json>' -ForEach @(
        @{ Json = 'nope' }, @{ Json = '[]' }, @{ Json = '{"ModuleContainment":5}' }, @{ Json = '{"ModuleContainment":{"Rulez":[]}}' }, @{ Json = '{"ModuleContainment":{"AllowUserOverride":"no"}}' }
        @{ Json = '{"ModuleContainment":{"Rules":{"a":1}}}' }, @{ Json = '{"ModuleContainment":{"Rules":[{"Match":{"Name":"a"}}]}}' }, @{ Json = '{"ModuleContainment":{"Rules":[{"Match":{"Sgned":false},"MxcPolicy":"U"}]}}' }
        @{ Json = '{"ModuleContainment":{"Rules":[{"MxcPolicy":""}]}}' }, @{ Json = '{"ModuleContainment":{"Rules":[{"MxcPolicy":"U","LanguageMode":"Loose"}]}}' }, @{ Json = '{"ModuleContainment":{},"modulecontainment":{}}' }
    ) { { Read-Config $Json } | Should -Throw '*no module is imported*' }

    It 'matches by name, path, signature and publisher, all together' {
        $script:signed = $true; $script:publisher = 'CN=Contoso, O=Contoso'
        $p = (ConvertTo-Json (Join-Path $TestRoot '*'))
        Test-Rule '{"Match":{"Name":"wid*"},"MxcPolicy":"U"}' $folder | Should -BeTrue
        Test-Rule '{"Match":{"Name":"gad*"},"MxcPolicy":"U"}' $folder | Should -BeFalse
        Test-Rule "{`"Match`":{`"Path`":$p},`"MxcPolicy`":`"U`"}" $folder | Should -BeTrue
        Test-Rule '{"Match":{"Signed":false},"MxcPolicy":"U"}' $folder | Should -BeFalse
        Test-Rule '{"Match":{"Publisher":"CN=Contoso*"},"MxcPolicy":"U"}' $folder | Should -BeTrue
        Test-Rule '{"Match":{"Publisher":"CN=Fabrikam*"},"MxcPolicy":"U"}' $folder | Should -BeFalse
        Test-Rule "{`"Match`":{`"Path`":$p,`"Signed`":false},`"MxcPolicy`":`"U`"}" $folder | Should -BeFalse
        $script:signed = $false
        Test-Rule '{"Match":{"Publisher":"*"},"MxcPolicy":"U"}' $folder | Should -BeFalse
        Test-Rule '{"MxcPolicy":"U"}' $folder | Should -BeTrue
    }
    # Design D35. The switch that says signatures can't be checked is a parameter, so both systems run these.
    It 'where signatures can''t be checked: <Case>' -ForEach @(
        @{ Case = 'a later rule that contains decides'; Rules = '{"Match":{"Signed":true},"MxcPolicy":"First"},{"MxcPolicy":"Later"}'; Expect = 'Later' }
        @{ Case = 'the same for a publisher'; Rules = '{"Match":{"Publisher":"CN=X"},"MxcPolicy":"First"},{"Match":{"Signed":false},"MxcPolicy":"Later"}'; Expect = 'Later' }
        @{ Case = 'a rule that contains unsigned modules matches'; Rules = '{"Match":{"Signed":false},"MxcPolicy":"First"},{"MxcPolicy":null}'; Expect = 'First' }
        @{ Case = 'no other rule refuses, naming the rule'; Rules = '{"Match":{"Name":"Other"},"MxcPolicy":"Zero"},{"Match":{"Signed":true,"Publisher":"CN=X"},"MxcPolicy":"First"}'; Expect = 'refused: rule 2 (Signed: true, Publisher: CN=X, MxcPolicy: First)' }
        @{ Case = 'a later rule that exempts refuses'; Rules = '{"Match":{"Publisher":"CN=X"},"MxcPolicy":"First"},{"MxcPolicy":null}'; Expect = 'refused: rule 1 (Publisher: CN=X, MxcPolicy: First)' }
        @{ Case = 'an earlier rule that exempts by name still does'; Rules = '{"Match":{"Name":"Widgets"},"MxcPolicy":null},{"Match":{"Signed":true},"MxcPolicy":"First"}'; Expect = 'exempt' }
        @{ Case = 'a rule for other modules doesn''t refuse this one'; Rules = '{"Match":{"Name":"Other","Signed":true},"MxcPolicy":"First"}'; Expect = 'none' }
        @{ Case = 'signed false with a publisher matches nothing'; Rules = '{"Match":{"Signed":false,"Publisher":"*"},"MxcPolicy":"First"}'; Expect = 'none' }
        @{ Case = 'users may override: no refusal without a later rule'; Rules = '{"Match":{"Signed":true},"MxcPolicy":"First"}'; Loose = $true; Expect = 'none' }
        @{ Case = 'users may override: a later rule that exempts does so'; Rules = '{"Match":{"Signed":true},"MxcPolicy":"First"},{"MxcPolicy":null}'; Loose = $true; Expect = 'exempt' }
        foreach ($loose in $false, $true) {
            foreach ($match in '"Signed":true', '"Signed":false', '"Publisher":"CN=X"') {
                @{ Case = "a rule that exempts by $match is passed over (users may override: $loose)"; Rules = "{`"Match`":{$match},`"MxcPolicy`":null},{`"MxcPolicy`":`"Later`"}"; Loose = $loose; Expect = 'Later' }
            }
        }
    ) { Get-Decision $Rules -CannotVerify -Loose:([bool]$Loose) | Should -Be $Expect }

    It 'where signatures can be checked, they decide' {
        $script:signed = $true; $script:publisher = 'CN=X'
        Get-Decision '{"Match":{"Signed":true},"MxcPolicy":"First"},{"MxcPolicy":"Later"}' | Should -Be First
        Get-Decision '{"Match":{"Publisher":"CN=X"},"MxcPolicy":null},{"MxcPolicy":"Later"}' | Should -Be exempt
        $script:signed = $false; $script:publisher = $null
        Get-Decision '{"Match":{"Signed":true},"MxcPolicy":"First"}' | Should -Be none
        Get-Decision '{"Match":{"Signed":true},"MxcPolicy":"First"},{"MxcPolicy":null}' | Should -Be exempt
        Get-Decision '{"Match":{"Signed":false},"MxcPolicy":null},{"MxcPolicy":"Later"}' | Should -Be exempt
    }

    It 'sees through a link: a rule that contains matches either path, one that exempts needs both' {
        $link = Join-Path $TestRoot trusted; $null = New-Item -ItemType Directory $link
        # A junction needs no privilege on Windows.
        $null = New-Item -ItemType ($IsWindows ? 'Junction' : 'SymbolicLink') (Join-Path $link Widgets) -Target $folder
        $real = ConvertTo-Json (Join-Path $TestRoot modules '*'); $via = ConvertTo-Json (Join-Path $link '*')
        Test-Rule "{`"Match`":{`"Path`":$real},`"MxcPolicy`":`"U`"}" (Join-Path $link Widgets) | Should -BeTrue
        Test-Rule "{`"Match`":{`"Path`":$via},`"MxcPolicy`":null}" (Join-Path $link Widgets) | Should -BeFalse
    }
    It 'reports an unsigned module as unsigned' {
        $m = [Microsoft.PowerShell.Mxc.ProxyGeneration.ModuleSource]::Resolve($folder, $folder, '', $null, $null, $null)
        (Invoke-Internal ProxyGeneration.ModuleSignature Check @($m)).Item1 | Should -BeFalse
    }
    It 'recognises a signed module (Windows only: PowerShell checks signatures nowhere else)' -Skip:(-not $IsWindows) {
        $b = Join-Path $PSHOME Modules/Microsoft.PowerShell.Archive
        if (-not (Test-Path $b)) { $b = (Get-ChildItem $PSHOME/Modules -Directory | Where-Object { Test-Path "$_/$($_.Name).psd1" } | Select-Object -First 1).FullName }
        $psd1 = (Get-ChildItem $b -Recurse -Filter "$(Split-Path $b -Leaf).psd1" | Select-Object -First 1).FullName
        $m = [Microsoft.PowerShell.Mxc.ProxyGeneration.ModuleSource]::Resolve($psd1, $psd1, '', $null, $null, $null)
        $r = Invoke-Internal ProxyGeneration.ModuleSignature Check @($m)
        $r.Item1 | Should -BeTrue
        $r.Item2 | Should -Match 'Microsoft'
    }
}
