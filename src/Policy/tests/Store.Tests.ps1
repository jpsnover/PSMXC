BeforeAll {
    . "$PSScriptRoot/Helpers.ps1"
    $script:store = New-TestRoot store
    Set-TestStore $store
    $script:root = New-TestRoot work
    function New-Named($Name, $Folder) { New-MxcPolicy -Name $Name | Add-MxcFileRule -ReadOnly (Join-Path $root $Folder) }
}

Describe 'Named store' {
    It 'registers per user and per machine and lists both' {
        New-Named Build u | Register-MxcPolicy
        New-Named Shared m | Register-MxcPolicy -Scope AllUsers
        "$store/user/Build.mxc.json" | Should -Exist
        "$store/user/Build.mxc.ps.json" | Should -Exist
        "$store/machine/Shared.mxc.json" | Should -Exist
        $all = @(Get-MxcPolicy)
        $all.Name | Should -Be 'Shared', 'Build'
        $all[0].Scope | Should -Be AllUsers
        @(Get-MxcPolicy bui*).Count | Should -Be 1
        @(Get-MxcPolicy -Scope AllUsers).Name | Should -Be Shared
    }
    It 'gives objects that the other cmdlets take' {
        $p = Get-MxcPolicy Build
        ($p | Add-MxcFileRule -ReadOnly $root).ReadOnlyPaths.Count | Should -Be 2
        $Service.Resolve($p, $null).Name | Should -Be Build
    }
    It 'needs -Force to replace, and keeps names case-insensitive' {
        Assert-Refused { New-Named build other | Register-MxcPolicy } MxcPolicyExists
        New-Named build other | Register-MxcPolicy -Force
        @(Get-MxcPolicy Build -Scope CurrentUser).Count | Should -Be 1
        (Get-MxcPolicy Build).ReadOnlyPaths | Should -Be @(Join-Path $root other)
    }
    It 'refuses the name <Name>' -ForEach @(@{ Name = '../evil' }, @{ Name = 'a\b' }, @{ Name = 'x.json' }, @{ Name = 'CON' }, @{ Name = '.hidden' }, @{ Name = 'a b' }) {
        Assert-Refused { New-MxcPolicy | Register-MxcPolicy -Name $Name } MxcPolicyName
    }
    It 'needs a name, and honours -WhatIf' {
        Assert-Refused { New-MxcPolicy | Register-MxcPolicy } MxcPolicyName
        New-MxcPolicy | Register-MxcPolicy -Name Later -WhatIf
        Get-MxcPolicy Later* | Should -BeNullOrEmpty
    }
    It 'unregisters, per scope' {
        New-Named Gone g | Register-MxcPolicy
        Unregister-MxcPolicy Gone -WhatIf
        Get-MxcPolicy Gone | Should -Not -BeNullOrEmpty
        Unregister-MxcPolicy Gone
        "$store/user/Gone.mxc.json" | Should -Not -Exist
        "$store/user/Gone.mxc.ps.json" | Should -Not -Exist
        { Unregister-MxcPolicy Shared -ErrorAction Stop } | Should -Throw -ErrorId 'MxcPolicyNotFound,*'
        { Get-MxcPolicy Gone -ErrorAction Stop } | Should -Throw -ErrorId 'MxcPolicyNotFound,*'
    }
}

Describe 'A registered name, as -MxcPolicy takes one' {
    It 'finds the policy in either store, until it is unregistered there' {
        New-Named ByName mine | Register-MxcPolicy -Name OfMine
        New-Named ByName all | Register-MxcPolicy -Name OfAll -Scope AllUsers
        # Every launch cmdlet hands what -MxcPolicy was given to Resolve.
        $Service.Resolve('OfMine', $ExecutionContext.SessionState).ReadOnlyPaths | Should -Be @(Join-Path $root mine)
        $Service.Resolve('ofall', $ExecutionContext.SessionState).ReadOnlyPaths | Should -Be @(Join-Path $root all)
        # -Scope matters: the current user's store is the default, and has no OfAll.
        Assert-Refused { Unregister-MxcPolicy OfAll -ErrorAction Stop } MxcPolicyNotFound
        $Service.Resolve('OfAll', $null).Name | Should -Be OfAll
        Unregister-MxcPolicy OfAll -Scope AllUsers
        Unregister-MxcPolicy OfMine
        "$store/machine/OfAll.mxc.json" | Should -Not -Exist
        Assert-Refused { $Service.Resolve('OfAll', $null) } MxcPolicyNotFound
        Assert-Refused { $Service.Resolve('OfMine', $null) } MxcPolicyNotFound
    }
}

Describe 'A user entry cannot silently shadow a machine one' {
    BeforeAll { New-Named Untrusted machine-rule | Register-MxcPolicy -Scope AllUsers }
    It 'is refused without -Force' {
        Assert-Refused { New-Named Untrusted loose | Register-MxcPolicy } MxcPolicyExists
    }
    It 'warns with -Force, and name lookup still returns the machine policy, warning' {
        $w = New-Named Untrusted loose | Register-MxcPolicy -Force 3>&1
        "$w" | Should -BeLike '*takes precedence*'
        $warnings = @()
        $p = Merge-MxcPolicy Untrusted -WarningVariable warnings -WarningAction SilentlyContinue
        $p.ReadOnlyPaths | Should -Be @(Join-Path $root machine-rule)
        "$warnings" | Should -BeLike '*takes precedence*'
    }
    It 'warns from the policy service without touching the variables of the function that asks (t/57)' {
        function Use-Resolve($First) {
            $m = 'mine'
            $null = $Service.Resolve('Untrusted', $ExecutionContext.SessionState)
            "$m, $First, $($args -join ' ')"
        }
        $out = @(Use-Resolve one two three 3>&1)
        "$($out | Where-Object { $_ -is [Management.Automation.WarningRecord] })" | Should -BeLike '*takes precedence*'
        $out[-1] | Should -Be 'mine, one, two three'
    }
    It 'warns when a machine policy hides an existing user one' {
        New-Named Later l | Register-MxcPolicy
        $w = New-Named Later m | Register-MxcPolicy -Scope AllUsers 3>&1
        "$w" | Should -BeLike '*ignored*'
    }
}

Describe 'ResolveMachine' {
    BeforeAll {
        New-Named Corp machine-corp | Register-MxcPolicy -Scope AllUsers -Force
        New-Named Corp user-corp | Register-MxcPolicy -Force -WarningAction SilentlyContinue
        New-Named Mine user-mine | Register-MxcPolicy
        New-Named InFile f | Export-MxcPolicy "$root/infile.mxc.json"
    }
    It 'never returns the user entry of the same name' {
        $p = $Service.ResolveMachine('Corp')
        $p.ReadOnlyPaths | Should -Be @(Join-Path $root machine-corp)
        $Service.ResolveMachine('CORP').ReadOnlyPaths | Should -Be @(Join-Path $root machine-corp)
    }
    It 'throws when only a user entry exists' {
        Assert-Refused { $Service.ResolveMachine('Mine') } MxcPolicyNotFound
    }
    It 'loads a fully qualified path' {
        $Service.ResolveMachine("$root/infile.mxc.json").Name | Should -Be InFile
    }
    It 'refuses the relative path <Path>' -ForEach @(@{ Path = './infile.mxc.json' }, @{ Path = 'infile.mxc.json' }, @{ Path = '~/infile.mxc.json' }, @{ Path = '../work/infile.mxc.json' }) {
        Push-Location $root
        try { Assert-Refused { $Service.ResolveMachine($Path) } MxcMachinePolicyPath }
        finally { Pop-Location }
    }
    It 'refuses nothing and a missing file' {
        Assert-Refused { $Service.ResolveMachine('') } MxcPolicyNotFound
        Assert-Refused { $Service.ResolveMachine("$root/none.mxc.json") } MxcPolicyNotFound
    }
}

Describe 'A link inside a store (D34)' {
    BeforeAll {
        # A junction needs no privilege on Windows, where a link to a file does.
        $script:linkType = $IsWindows ? 'Junction' : 'SymbolicLink'
        $script:outside = New-Folder "$root/dotfiles"
        New-Named Linked dot | Export-MxcPolicy "$outside/Linked.mxc.json"
        # Pester removes what an earlier block made in the test drive.
        $null = New-Folder "$store/user"
        $null = New-Item -ItemType $linkType "$store/user/sub" -Value $outside
    }
    AfterAll { Remove-Item -LiteralPath "$store/user/sub" -Force }

    It 'is not read through, by a path in either scope' {
        Assert-Refused { $Service.Resolve("$store/user/sub/Linked.mxc.json", $null) } MxcPolicyLink
        Assert-Refused { $Service.ResolveMachine("$store/user/sub/Linked.mxc.json") } MxcPolicyLink
        Assert-Refused { Import-MxcPolicy "$store/user/sub/Linked.mxc.json" } MxcPolicyLink
    }
    It 'is read where it really is' {
        $Service.Resolve("$outside/Linked.mxc.json", $null).Name | Should -Be Linked
    }
    It 'is not written through either' {
        Assert-Refused { New-Named Other o | Export-MxcPolicy "$store/user/sub/Other.mxc.json" } MxcPolicyLink
        "$outside/Other.mxc.json" | Should -Not -Exist
    }
    It 'is found by another way to the same store' {
        $null = New-Item -ItemType $linkType "$root/alias" -Value "$store/user"
        try { Assert-Refused { $Service.Resolve("$root/alias/sub/Linked.mxc.json", $null) } MxcPolicyLink }
        finally { Remove-Item -LiteralPath "$root/alias" -Force }
    }
    It 'does not stop the other policies being listed, and can be unregistered (Linux: links to files need a privilege on Windows)' -Skip:(-not $IsLinux) {
        New-Named Plain p | Register-MxcPolicy
        $null = New-Item -ItemType SymbolicLink "$store/user/Linked.mxc.json" -Value "$outside/Linked.mxc.json"
        $null = New-Item -ItemType SymbolicLink "$store/user/Linked.mxc.ps.json" -Value "$outside/gone"
        $listed = @(Get-MxcPolicy -Scope CurrentUser -ErrorVariable failed -ErrorAction SilentlyContinue)
        $listed.Name | Should -Contain Plain
        $listed.Name | Should -Not -Contain Linked
        $failed.FullyQualifiedErrorId | Should -BeLike 'MxcPolicyLink,*'
        Assert-Refused { New-Named Linked x | Register-MxcPolicy -Force } MxcPolicyLink
        Unregister-MxcPolicy Linked
        "$store/user/Linked.mxc.json" | Should -Not -Exist
        Get-Item "$store/user/Linked.mxc.ps.json" -ErrorAction Ignore | Should -BeNullOrEmpty
        "$outside/Linked.mxc.json" | Should -Exist
    }
}

Describe 'A policy file a container could rewrite (D43)' {
    BeforeEach {
        $script:granted = New-Folder "$root/$([guid]::NewGuid().ToString('n'))"
        $script:file = Join-Path $granted build.mxc.json
        New-MxcPolicy -Name build | Add-MxcFileRule -ReadWrite $granted | Export-MxcPolicy $file
        function Use-Policy($Policy) { $null = $Service.Resolve($Policy, $ExecutionContext.SessionState) }
    }
    It 'warns each time it is used by path, naming the file' {
        foreach ($launch in 1, 2) { "$(Use-Policy $file 3>&1)" | Should -BeLike "*'$file'*Register-MxcPolicy*" }
        "$(Use-Policy (Get-Item $file) 3>&1)" | Should -BeLike "*'$file'*"
    }
    It 'warns from Import-MxcPolicy, and puts it in what Test-MxcPolicy returns' {
        $warnings = @()
        $null = Import-MxcPolicy $file -WarningVariable warnings -WarningAction SilentlyContinue
        "$warnings" | Should -BeLike "*'$file'*"
        @((Test-MxcPolicy $file -WarningAction Ignore).Warnings) -like "*which it is read from*" | Should -HaveCount 1
    }
    It 'refuses it as a machine policy' {
        Assert-Refused { $Service.ResolveMachine($file) } MxcPolicyRewritable readwritePaths
    }
    It 'counts a sidecar that could be made, though the policy file is out of reach' {
        $side = Join-Path $granted build.mxc.ps.json
        Remove-Item $side
        New-MxcPolicy | Add-MxcFileRule -ReadWrite $side | Export-MxcPolicy "$granted-apart.mxc.json"
        $apart = "$granted-apart.mxc.json"
        "$(Use-Policy $apart 3>&1)" | Should -BeNullOrEmpty
        # The same rules, read from beside the path they grant.
        Copy-Item $apart $file
        "$(Use-Policy $file 3>&1)" | Should -BeLike "*'$side'*"
    }
    It 'says nothing when the file is outside what it grants, or has been registered' {
        $apart = "$granted-apart.mxc.json"
        Import-MxcPolicy $file -WarningAction Ignore | Export-MxcPolicy $apart
        "$(Use-Policy $apart 3>&1)" | Should -BeNullOrEmpty
        $null = $Service.ResolveMachine($apart)
        Import-MxcPolicy $file -WarningAction Ignore | Register-MxcPolicy -Name kept -Force
        "$(Use-Policy kept 3>&1)" | Should -BeNullOrEmpty
    }
}

Describe 'A second name for a policy file, which would pass the checks by path' {
    BeforeAll {
        $script:named = Join-Path (New-Folder "$root/named") p.mxc.json
        New-Named p n | Export-MxcPolicy $named
    }
    It 'is refused to read and to write as a <Prefix> path (Windows: device paths)' -Skip:(-not $IsWindows) -ForEach @(@{ Prefix = '\\?\' }, @{ Prefix = '\\.\' }, @{ Prefix = '//?/' }) {
        Assert-Refused { $Service.Resolve("$Prefix$named", $null) } MxcPolicyUnreadable 'device path'
        Assert-Refused { New-Named w w | Export-MxcPolicy "$Prefix$root\named\w.mxc.json" } MxcPolicyUnreadable 'device path'
        "$root/named/w.mxc.json" | Should -Not -Exist
    }
    It 'is refused as a share of this machine by <Name> (Windows: only Windows has shares)' -Skip:(-not $IsWindows) -ForEach @(@{ Name = 'localhost' }, @{ Name = '127.0.0.1' }) {
        # Refused by its name alone: nothing is asked of the share.
        Assert-Refused { $Service.Resolve("\\$Name\nothing\p.mxc.json", $null) } MxcPolicyUnreadable 'network share'
        Assert-Refused { $Service.ResolveMachine("\\$Name\nothing\p.mxc.json") } MxcPolicyUnreadable 'network share'
    }
}

Describe 'Store locations' {
    BeforeAll {
        $type = [Microsoft.PowerShell.Mxc.MergeMxcPolicyCommand].Assembly.GetType('Microsoft.PowerShell.Mxc.PolicyStore')
        $script:method = $type.GetMethods([Reflection.BindingFlags]'NonPublic,Static') | Where-Object { $_.Name -eq 'Root' }
        $script:platform = $type.Assembly.GetType('Microsoft.PowerShell.Mxc.MxcPlatform')
        function Get-Root($Scope, $Os, [hashtable] $Env = @{ HOME = '/home/u' }) {
            $variable = [Func[string, string]] { param($n) $Env[$n] }.GetNewClosure()
            $folder = [Func[Environment+SpecialFolder, string]] { param($f) "[$f]" }
            $method.Invoke($null, @([Microsoft.PowerShell.Mxc.MxcPolicyScope]$Scope, [Enum]::Parse($platform, $Os), $variable, $folder)).Replace('\', '/')
        }
    }
    It 'uses LOCALAPPDATA and Program Files on Windows' {
        Get-Root CurrentUser Windows @{ LOCALAPPDATA = 'L' } | Should -Be 'L/PowerShell/MxcPolicies'
        Get-Root AllUsers Windows | Should -Be '[ProgramFiles]/PowerShell/MxcPolicies'
    }
    It 'uses XDG_CONFIG_HOME or its default on Linux, and /etc for the machine' {
        Get-Root CurrentUser Linux @{ XDG_CONFIG_HOME = '/x' } | Should -Be '/x/powershell/MxcPolicies'
        Get-Root CurrentUser Linux @{ XDG_CONFIG_HOME = 'relative'; HOME = '/home/u' } | Should -Be '/home/u/.config/powershell/MxcPolicies'
        Get-Root AllUsers Linux | Should -Be '/etc/powershell/MxcPolicies'
    }
    It 'uses Library folders on macOS (not run on a Mac)' {
        Get-Root CurrentUser MacOS | Should -Be '/home/u/Library/Application Support/PowerShell/MxcPolicies'
        Get-Root AllUsers MacOS | Should -Be '/Library/Application Support/PowerShell/MxcPolicies'
    }
}
