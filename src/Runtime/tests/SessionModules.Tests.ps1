BeforeAll { . "$PSScriptRoot/Helpers.ps1" }

Describe 'Session service' {
    It 'does not start a container for GetOrCreate or AddModule when Start is Lazy' {
        $before = $sessions.Sessions.Count
        $s = New-TestSession @{ LanguageMode = 'ConstrainedLanguage' } 'Untrusted'
        $s.State | Should -Be NotStarted; $s.ProcessId | Should -BeNullOrEmpty
        $backend = $IsWindows ? 'ProcessContainer' : $IsMacOS ? 'Seatbelt' : 'Bubblewrap'
        "$s" | Should -Be "Untrusted ($backend, ConstrainedLanguage, not started)"
        $sessions.Sessions.Count | Should -Be ($before + 1)
        $s.Dispose(); $s.State | Should -Be Closed; $sessions.Sessions.Count | Should -Be $before
    }
    It 'shares a session per policy and modes' {
        $p = New-SessionPolicy
        function Get-One([hashtable] $Set = @{}) { $o = [Microsoft.PowerShell.Mxc.MxcSessionOptions]::new(); foreach ($k in $Set.Keys) { $o.$k = $Set[$k] }; $sessions.GetOrCreate($p, $o) }
        $a = Get-One
        [object]::ReferenceEquals($a, (Get-One)) | Should -BeTrue
        [object]::ReferenceEquals($a, (Get-One @{ LanguageMode = 'ConstrainedLanguage' })) | Should -BeFalse
        [object]::ReferenceEquals($a, (Get-One @{ EndpointLanguageMode = 'ConstrainedLanguage' })) | Should -BeFalse
        [object]::ReferenceEquals($a, (Get-One @{ Dedicated = $true })) | Should -BeFalse
        $a.Dispose(); $b = Get-One; [object]::ReferenceEquals($a, $b) | Should -BeFalse
        foreach ($s in $sessions.Sessions) { $s.Dispose() }
        (Get-MxcError { $a.EnsureStarted() }).ErrorId | Should -Be MxcSessionClosed
    }
    It 'refuses a policy that does not grant the server folder, before launch' {
        $s = $sessions.GetOrCreate((New-TestPolicy (New-Work)), [Microsoft.PowerShell.Mxc.MxcSessionOptions]::new())
        $e = Get-MxcError { $s.EnsureStarted() }
        $e.ErrorId | Should -Be MxcServerNotGranted; $e.Field | Should -Be filesystem.readonlyPaths; $e.Message | Should -Match 'container'; $e.Policy | Should -Not -BeNullOrEmpty
        $s.ProcessId | Should -BeNullOrEmpty
    }
}

Describe 'Metadata' {
    BeforeAll {
        $session = New-TestSession -Module $Gadgets, (Join-Path $PSScriptRoot Modules Broken Broken.psm1), (Join-Path $PSScriptRoot Modules Second Second.psm1)
        $m = $session.GetModuleMetadataJson($Gadgets) | ConvertFrom-Json
        $get = $m.commands | Where-Object name -eq Get-Gadget
        function Get-P($Name) { $get.parameters | Where-Object name -eq $Name }
    }
    AfterAll { $session.Dispose() }

    It 'describes the module' {
        $m.schema | Should -Be 1; $m.module.name | Should -Be Gadgets; $m.module.version | Should -Be 1.2.3; $m.module.guid | Should -Be 7d0c6d0e-2a52-4a6d-9a4c-6f2d2f1f1a11
        $m.aliases[0].name | Should -Be gg; $m.aliases[0].target | Should -Be Get-Gadget
        $m.scriptProperties[0].typeName | Should -Be Gadget; $m.scriptProperties[0].name | Should -Be Loud
    }
    It 'describes a command' {
        $get.kind | Should -Be Function; $get.defaultParameterSet | Should -Be ByName; $get.supportsShouldProcess | Should -BeTrue; $get.confirmImpact | Should -Be Low
        $get.outputTypes | Should -Be Gadget; $get.hasDynamicParameters | Should -BeFalse; $get.isAdvanced | Should -BeTrue
        ($m.commands | Where-Object name -eq Get-Simple).isAdvanced | Should -BeFalse
        ($m.commands | Where-Object name -eq Get-Dynamic).hasDynamicParameters | Should -BeTrue
    }
    It 'describes parameters' {
        $n = Get-P Name
        $n.typeName | Should -Be 'System.String[]'; $n.validateSet | Should -Be a, b, c
        $n.sets[0].name | Should -Be ByName; $n.sets[0].mandatory | Should -BeTrue; $n.sets[0].position | Should -Be 0; $n.sets[0].valueFromPipeline | Should -BeTrue
        (Get-P Id).aliases | Should -Be Key; (Get-P Id).sets[0].valueFromPipelineByPropertyName | Should -BeTrue
        (Get-P Source).isPath | Should -BeTrue; (Get-P Day).enumNames | Should -Contain Monday; (Get-P Kind).hasCompleter | Should -BeTrue
        $get.parameters.name | Should -Not -Contain Verbose
    }
    It 'carries comment-based help' {
        $get.help.synopsis | Should -Be 'Gets a gadget.'; $get.help.examples[0].code | Should -Be 'Get-Gadget -Name a'; $get.help.examples[0].remarks | Should -Be 'Gets a.'
        ($m.commands | Where-Object name -eq Get-Simple).help | Should -BeNullOrEmpty
    }
    It 'carries defaults and wildcards of parameters in the help, and evaluates nothing' {
        $module = Join-Path $PSScriptRoot Modules Defaults Defaults.psm1; $s = New-TestSession -Module $module
        try {
            $c = ($s.GetModuleMetadataJson($module) | ConvertFrom-Json).commands; $all = @{}; foreach ($p in ($c | Where-Object name -eq Get-Default).help.parameters) { $all[$p.name] = $p }
            $all.Described.description | Should -Be 'What it is.'; $all.Described.defaultValue | Should -BeExactly "it's"; $all.Described.supportsWildcards | Should -BeOfType bool; $all.Described.supportsWildcards | Should -BeTrue
            $all.Silent.PSObject.Properties.Name | Should -Be name, defaultValue; $all.Pattern.PSObject.Properties.Name | Should -Be name, supportsWildcards; $all.Plain.PSObject.Properties.Name | Should -Be name, description
            $all.Keys | Should -Not -Contain Nothing; $all.Keys | Should -Not -Contain Empty
            $all.Silent.defaultValue, $all.Size.defaultValue, $all.On.defaultValue, $all.List.defaultValue | Should -BeExactly '5', '1048576', 'True', "@(1, 'two')"
            $all.Effect.defaultValue | Should -BeExactly '$(Set-DefaultMark; 3)'; $all.Text.defaultValue | Should -BeExactly '"x$(Set-DefaultMark)"'
            ($c | Where-Object name -eq Get-Short).help.parameters | ForEach-Object { "$($_.name)=$($_.defaultValue)" } | Should -Be 'Count=7'; ($c | Where-Object name -eq Get-Unhelped).PSObject.Properties.Name | Should -Not -Contain help
            # The same as Get-Help shows here for the same module.
            $all.SaidText.defaultValue, $all.SaidValue.defaultValue, $all.SaidBoth.defaultValue, $all.SaidNothing.defaultValue | Should -Be 'The usual', '8', 'Both', '4'
            Import-Module $module; try { foreach ($p in Get-Help Get-Default -Parameter *) { if ($all[$p.name]) { "$($all[$p.name].defaultValue)" | Should -BeExactly "$($p.defaultValue)" -Because $p.name; [bool]$all[$p.name].supportsWildcards | Should -Be ($p.globbing -eq 'true') -Because $p.name } else { "$($p.defaultValue)" | Should -BeNullOrEmpty -Because $p.name } } } finally { Remove-Module Defaults }
            Get-Output $s (New-Stage Get-DefaultMark @{} Defaults) | Should -Be 0; $null = Get-Output $s (New-Stage Get-Default @{} Defaults); Get-Output $s (New-Stage Get-DefaultMark @{} Defaults) | Should -Be 2     # the call does evaluate them
        } finally { $s.Dispose() }
    }
    It 'answers for dynamic parameters given what is bound' {
        $bound = [Microsoft.PowerShell.Mxc.MxcParameter[]]@([Microsoft.PowerShell.Mxc.MxcParameter]::new('Mode', 'extra'), [Microsoft.PowerShell.Mxc.MxcParameter]::new('Thing', '-Mode:slow'))
        $d = @($session.GetDynamicParametersJson($Gadgets, 'Get-Dynamic', $bound) | ConvertFrom-Json)
        $d.Count | Should -Be 1; $d[0].name | Should -Be Extra; $d[0].typeName | Should -Be System.Int32; $d[0].isDynamic | Should -BeTrue; $d[0].sets[0].mandatory | Should -BeTrue
        $session.GetDynamicParametersJson($Gadgets, 'Get-Dynamic', [Microsoft.PowerShell.Mxc.MxcParameter[]]@()) | Should -Be '[]'
    }
    It 'completes an argument, and gives the completer what is bound' {
        $bound = [Microsoft.PowerShell.Mxc.MxcParameter[]]@([Microsoft.PowerShell.Mxc.MxcParameter]::new('Id', 7))
        ($session.CompleteArgumentJson($Gadgets, 'Get-Gadget', 'Kind', 'o', $bound) | ConvertFrom-Json).text | Should -Be one7
        @($session.CompleteArgumentJson($Gadgets, 'Get-Gadget', 'Kind', '', $bound) | ConvertFrom-Json).Count | Should -Be 3
    }
    It 'gives up on a slow answer and stays usable' {
        $sw = [Diagnostics.Stopwatch]::StartNew()
        (Get-MxcError { $session.GetDynamicParametersJson($Gadgets, 'Get-Dynamic', [Microsoft.PowerShell.Mxc.MxcParameter[]]@([Microsoft.PowerShell.Mxc.MxcParameter]::new('Mode', 'slow'))) }).ErrorId | Should -Be MxcQueryTimeout
        $sw.Elapsed.TotalSeconds | Should -BeLessThan 8
        Get-Output $session (New-Stage Get-Simple) | Should -Be 0   # sent while the question is still being stopped
        $sw.Elapsed.TotalSeconds | Should -BeLessThan 12
    }
    It 'fails only the module that does not load' {
        $broken = Join-Path $PSScriptRoot Modules Broken Broken.psm1
        $e = Get-MxcError { $session.GetModuleMetadataJson($broken) }
        $e.ErrorId | Should -Be MxcModuleFailed; $e.Message | Should -Match 'cannot load'
        (Invoke-Stage $session (New-Stage Get-Never @{} Broken))[-1].Data.Message | Should -Match 'cannot load'
        Get-Output $session (New-Stage Get-Second @{} Second) | Should -Be second
    }
    It 'forgets a removed module' {
        $session.RemoveModule((Join-Path $PSScriptRoot Modules Second Second.psm1))
        (Invoke-Stage $session (New-Stage Get-Second @{} Second))[-1].Data | Should -Not -BeNullOrEmpty
        (Get-MxcError { $session.GetModuleMetadataJson((Join-Path $PSScriptRoot Modules Second Second.psm1)) }).ErrorId | Should -Be MxcModuleNotDeclared
    }
}
