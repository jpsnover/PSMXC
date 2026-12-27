# t/59: the MXC executor is a trusted folder like any other (docs/design.md D34), and Test-MxcPolicy warns about code
# the user's next PowerShell would run.
BeforeAll {
    . "$PSScriptRoot/Helpers.ps1"
    Set-TestStore (New-TestRoot store)
    $script:root = New-TestRoot trusted
    $script:linkType = $IsWindows ? 'Junction' : 'SymbolicLink'
    $script:saved = @{ MXC_EXEC_PATH = $env:MXC_EXEC_PATH; PATH = $env:PATH; PSModulePath = $env:PSModulePath; XDG_CONFIG_HOME = $env:XDG_CONFIG_HOME }
    $script:name = $IsWindows ? 'wxc-exec.exe' : $IsMacOS ? 'mxc-exec-mac' : 'lxc-exec'
    $script:tools = New-Folder "$root/tools/bin"
    $script:executor = "$tools/$name"
    Set-Content $executor x
    Set-Content "$tools/library" x
    $null = New-Folder "$tools/sub"
    $script:other = New-Folder "$root/other"

    function Find-Exposed([hashtable] $Rules) { $Service.FindWritableHostFolder((New-MxcPolicy | Add-MxcFileRule @Rules)) }
    function Get-ExecutorFolders { [Microsoft.PowerShell.Mxc.MxcHostFolders]::All | Where-Object Name -Like '*MXC executor*' }
    function Restore-Environment { foreach ($v in $saved.Keys) { Set-Item "env:$v" $saved[$v] } }
}

Describe 'The MXC executor' {
    BeforeAll { $env:MXC_EXEC_PATH = $executor }
    AfterEach { Restore-Environment; $env:MXC_EXEC_PATH = $executor }
    AfterAll { Restore-Environment }

    It 'is out of reach of a read-write grant on <Name>' -ForEach @(
        @{ Name = 'its folder'; Path = 'tools/bin' }
        @{ Name = 'a folder above it'; Path = 'tools' }
        @{ Name = 'a file beside it'; Path = 'tools/bin/library' }
        @{ Name = 'a folder beside it'; Path = 'tools/bin/sub' }
        @{ Name = 'the file itself'; Path = 'tools/bin/EXECUTOR' }
    ) {
        $found = Find-Exposed @{ ReadWrite = "$root/$($Path -replace 'EXECUTOR', $script:name)" }
        $found.Name | Should -BeLike '*MXC executor*'
        $found.Path | Should -BeLike "$tools*"
    }
    It 'passes <Name>' -ForEach @(
        @{ Name = 'a read-only grant above it'; Rules = { @{ ReadOnly = $root } } }
        @{ Name = 'a read-write grant beside its folders'; Rules = { @{ ReadWrite = $other } } }
    ) {
        $splat = & $Rules
        Find-Exposed $splat | Should -BeNullOrEmpty
    }
    It 'is warned about by Test-MxcPolicy' {
        $result = New-MxcPolicy | Add-MxcFileRule -ReadWrite $tools | Test-MxcPolicy -WarningAction Ignore
        "$($result.Warnings)" | Should -Match 'the MXC executor.*MxcHostFolderWritable'
    }
    It 'is protected where it is configured, before it is there' {
        $env:MXC_EXEC_PATH = "$root/later/bin/$name"
        (Find-Exposed @{ ReadWrite = (New-Folder "$root/later") }).Name | Should -BeLike '*MXC executor*'
    }
    It 'is not looked for on PATH, where a container could have left one' {
        $env:MXC_EXEC_PATH = $null
        $env:PATH = $tools
        Get-ExecutorFolders | Should -BeNullOrEmpty
        $missing = New-MxcPolicy | Test-MxcPolicy -WarningAction Ignore
        $missing.CheckedByMxc | Should -BeFalse
        $missing.MxcCheck | Should -Match 'MXC_EXEC_PATH'
    }
    It 'registers nothing when there is nothing to run: <Name>' -ForEach @(
        @{ Name = 'none configured or found'; Configured = $null }
        @{ Name = 'a relative path configured'; Configured = 'bin/executor' }
    ) {
        $env:MXC_EXEC_PATH = $Configured
        $env:PATH = $other
        Get-ExecutorFolders | Should -BeNullOrEmpty
    }
    It 'is protected behind a link on the way to it, and so is the link' {
        $holder = New-Folder "$root/holder"
        $null = New-Item -ItemType $linkType "$holder/shortcut" -Value "$root/tools"
        $env:MXC_EXEC_PATH = "$holder/shortcut/bin/$name"
        foreach ($grant in $holder, $tools, "$tools/library") {
            (Find-Exposed @{ ReadWrite = $grant }).Name | Should -BeLike '*MXC executor*' -Because "$grant is granted"
        }
    }
    It 'is protected when its path is a link, at both ends and between (Linux: a file link needs administrator rights on Windows)' -Skip:$IsWindows {
        $links = New-Folder "$root/links"
        $middle = New-Folder "$root/middle"
        $null = New-Item -ItemType SymbolicLink "$middle/hop" -Value $executor
        $null = New-Item -ItemType SymbolicLink "$links/$name" -Value "$middle/hop"
        $env:MXC_EXEC_PATH = "$links/$name"
        foreach ($grant in $links, $middle, $tools, "$tools/library") {
            (Find-Exposed @{ ReadWrite = $grant }).Name | Should -BeLike '*MXC executor*' -Because "$grant is granted"
        }
    }
}

Describe 'What the next PowerShell would run' {
    BeforeAll {
        $script:user = New-Folder "$root/user"
        $script:modules = New-Folder "$user/Modules"
        $null = New-Folder "$modules/Widgets"
        $script:real = New-Folder "$root/real"
        $null = New-Folder "$real/Modules"
        $null = New-Item -ItemType $linkType "$root/linked" -Value $real
        $env:PSModulePath = @("$root/user/Modules", "$root/later/Modules","$root/linked/Modules", $saved.PSModulePath) -join [IO.Path]::PathSeparator
        Set-Content "$(New-Folder "$root/ps")/profile.ps1" '#'
        $script:hostProfile = $global:PROFILE
        $global:PROFILE = 'x' | Add-Member -PassThru -NotePropertyMembers @{
            AllUsersAllHosts = "$root/all/profile.ps1"; AllUsersCurrentHost = "$root/all/host_profile.ps1"
            CurrentUserAllHosts = "$root/ps/profile.ps1"; CurrentUserCurrentHost = "$root/notyet/host_profile.ps1"
        }
        function Get-CodeWarnings([hashtable] $Rules) {
            @((New-MxcPolicy | Add-MxcFileRule @Rules | Test-MxcPolicy -WarningAction Ignore).Warnings) -like '*next shell*'
        }
    }
    AfterAll { $global:PROFILE = $hostProfile; Restore-Environment }

    It 'warns when the grant is <Name>' -ForEach @(
        @{ Name = 'a module folder'; Grant = 'user/Modules'; Kind = 'module folder'; Code = 'user/Modules' }
        @{ Name = 'a folder above one'; Grant = 'user'; Kind = 'module folder'; Code = 'user/Modules' }
        @{ Name = 'a module in one'; Grant = 'user/Modules/Widgets'; Kind = 'module folder'; Code = 'user/Modules' }
        @{ Name = 'above one that is not there yet'; Grant = 'later'; Kind = 'module folder'; Code = 'later/Modules' }
        @{ Name = 'behind a link on PSModulePath'; Grant = 'real'; Kind = 'module folder'; Code = 'linked/Modules' }
        @{ Name = 'a profile file'; Grant = 'ps/profile.ps1'; Kind = 'profile file'; Code = 'ps/profile.ps1' }
        @{ Name = 'the folder of a profile not there yet'; Grant = 'notyet'; Kind = 'profile file'; Code = 'notyet/host_profile.ps1' }
        @{ Name = 'above the profiles of all users'; Grant = 'all'; Kind = 'profile file'; Code = 'all/host_profile.ps1' }
    ) {
        if ($Grant -in 'later', 'notyet', 'all') { $null = New-Folder "$root/$Grant" }
        $warnings = Get-CodeWarnings @{ ReadWrite = "$root/$Grant" }
        @($warnings) -like "*the $Kind '$root/$Code'*" | Should -HaveCount 1
    }
    It 'does not warn about read access or a folder beside them' {
        Get-CodeWarnings @{ ReadOnly = $root; ReadWrite = $other } | Should -BeNullOrEmpty
    }
    It 'is a warning only: the launch checks do not refuse it' {
        $p = New-MxcPolicy | Add-MxcFileRule -ReadWrite $user
        (Test-MxcPolicy $p -WarningAction Ignore).IsValid | Should -BeTrue
        $Service.FindWritableHostFolder($p) | Should -BeNullOrEmpty
    }
    It "knows the console host's profile of <Whose> without `$PROFILE" -ForEach @(
        @{ Whose = 'the user' }
        @{ Whose = 'all users' }
    ) {
        $named = $global:PROFILE
        $global:PROFILE = $null
        try {
            if ($Whose -eq 'all users') { $folder = $PSHOME }
            elseif ($IsWindows) { $folder = Join-Path ([Environment]::GetFolderPath('MyDocuments')) PowerShell }
            else { $env:XDG_CONFIG_HOME = New-Folder "$root/config"; $folder = Join-Path $env:XDG_CONFIG_HOME powershell }
            # Only a policy object names the real folder: nothing is started or written there.
            $file = Join-Path $folder Microsoft.PowerShell_profile.ps1
            @(Get-CodeWarnings @{ ReadWrite = $file }) -like "*profile file '$file'*" | Should -HaveCount 1
        }
        finally { $global:PROFILE = $named; $env:XDG_CONFIG_HOME = $saved.XDG_CONFIG_HOME }
    }
}

Describe 'A policy for PowerShell' {
    BeforeAll {
        . "$PSScriptRoot/ContainerHelpers.ps1"
        Register-TestLauncher (Join-Path $PSHOME ($IsWindows ? 'pwsh.exe' : 'pwsh'))
    }
    It 'gives no refusal and no warning about them' {
        $p = New-MxcPolicy -ForPowerShell
        $Service.FindWritableHostFolder($p) | Should -BeNullOrEmpty
        @((Test-MxcPolicy $p -WarningAction Ignore).Warnings) -match 'MxcHostFolderWritable|next shell' | Should -BeNullOrEmpty
    }
}

Describe 'A folder on PATH, or a settings file' {
    AfterEach { Restore-Environment }
    It 'is warned about: <Kind>' -ForEach @(
        @{ Kind = 'a folder on PATH' }
        @{ Kind = 'the settings file of the user' }
    ) {
        if ($Kind -like 'a folder*') {
            $folder = New-Folder "$root/on-path"
            # Last, so that MXC finds its programs before it gets here.
            $env:PATH = "$env:PATH$([IO.Path]::PathSeparator)$folder"
            $grant = $folder; $expected = "*folder on PATH '$folder'*"
        }
        else {
            if ($IsWindows) { $folder = Join-Path ([Environment]::GetFolderPath('MyDocuments')) PowerShell }
            else { $env:XDG_CONFIG_HOME = New-Folder "$root/settings"; $folder = Join-Path $env:XDG_CONFIG_HOME powershell }
            # Only a policy object names the real folder: nothing is started or written there.
            $grant = Join-Path $folder powershell.config.json; $expected = "*settings file '$grant'*"
        }
        $result = New-MxcPolicy | Add-MxcFileRule -ReadWrite $grant | Test-MxcPolicy -WarningAction Ignore
        @($result.Warnings) -like $expected | Should -HaveCount 1
    }
}

Describe 'A trusted folder named a way no rule can be, which cannot be compared (Windows: device paths and shares)' {
    BeforeAll {
        if (-not $IsWindows) { return }
        $script:appData = $env:LOCALAPPDATA
        $script:store = [Microsoft.PowerShell.Mxc.MergeMxcPolicyCommand].Assembly.GetType('Microsoft.PowerShell.Mxc.PolicyStore', $true).GetProperty('UserRootOverride', [Reflection.BindingFlags]'NonPublic,Static')
        $script:userRoot = $store.GetValue($null)
        $script:held = New-Folder "$root/held"
        Set-Content "$held/$name" x
        Set-Content "$held/pwsh.exe" x
    }
    AfterEach {
        if (-not $IsWindows) { return }
        Restore-Environment
        $env:LOCALAPPDATA = $appData
        $store.SetValue($null, $userRoot)
    }
    It 'counts as writable: <Name>, written as <Prefix> (Windows: device paths and shares)' -Skip:(-not $IsWindows) -ForEach @(
        foreach ($prefix in '\\?\', '\\.\', '//?/', '\\localhost\C$') {
            @{ Prefix = $prefix; Name = 'the MXC executor'; Expected = '*MXC executor*'; Set = { param($f) $env:MXC_EXEC_PATH = "$f\$script:name" } }
            # Runtime says where it is, from MXC_PWSH_PATH; the test double says it here.
            @{ Prefix = $prefix; Name = 'the contained pwsh'; Expected = '*PowerShell that containers start*'; Set = { param($f) Register-TestLauncher "$f\pwsh.exe" } }
            @{ Prefix = $prefix; Name = 'the user store'; Expected = '*per-user policy store*'; Set = { param($f) $store.SetValue($null, $null); $env:LOCALAPPDATA = $f } }
        }
    ) {
        $written = $Prefix.EndsWith('$') ? "$Prefix$($held.Substring(2))" : "$Prefix$held"
        & $Set $written
        $found = @([Microsoft.PowerShell.Mxc.MxcHostFolders]::All | Where-Object Name -Like $Expected | Where-Object Path -Like '*held*')
        $found | Should -Not -BeNullOrEmpty -Because 'the setting must reach the list of trusted folders'
        # A grant nowhere near it: what cannot be compared cannot be shown to be out of reach.
        Find-Exposed @{ ReadWrite = $other } | Should -Not -BeNullOrEmpty
        Find-Exposed @{ ReadWrite = $held } | Should -Not -BeNullOrEmpty
    }
}

Describe 'A program MXC runs from PATH (Linux:it looks none up elsewhere, as far as is known)' {
    BeforeAll {
        if (-not $IsLinux) { return }
        $script:programs = 'bwrap', 'slirp4netns', 'iptables', 'ip6tables', 'iptables-restore', 'ip6tables-restore', 'ip', 'nsenter', 'unshare', 'sh', 'sleep'
        foreach ($d in 'early', 'holding', 'late', 'elsewhere') { $null = New-Folder "$root/path/$d" }
        function New-Programs([string] $Folder, [string[]] $Names) {
            foreach ($n in $Names) { Set-Content "$root/path/$Folder/$n" "#!/bin/sh"; & /bin/chmod +x "$root/path/$Folder/$n" }
        }
        New-Programs holding $programs
        $script:path = @("$root/path/early", "$root/path/holding", "$root/path/late") -join ':'
    }
    BeforeEach { if ($IsLinux) { $env:PATH = $path } }
    AfterEach { Restore-Environment }

    It 'makes the folders searched up to it, and itself, out of reach (Linux)' -Skip:(-not $IsLinux) {
        foreach ($grant in 'early', 'holding', 'holding/bwrap', 'early/later-made') {
            (Find-Exposed @{ ReadWrite = "$root/path/$grant" }).Name | Should -Be 'the search path of the programs MXC runs' -Because "$grant is granted"
        }
    }
    It 'leaves a folder searched after it alone, and warns about it instead (Linux)' -Skip:(-not $IsLinux) {
        Find-Exposed @{ ReadWrite = "$root/path/late" } | Should -BeNullOrEmpty
        $warnings = (New-MxcPolicy | Add-MxcFileRule -ReadWrite "$root/path/late" | Test-MxcPolicy -WarningAction Ignore).Warnings
        @($warnings) -like "*folder on PATH '$root/path/late'*" | Should -HaveCount 1
    }
    It 'takes every folder when <Name> (Linux)' -Skip:(-not $IsLinux) -ForEach @(
        @{ Name = 'one program is in none of them'; Break = { Remove-Item "$root/path/holding/sleep" } }
        @{ Name = 'one cannot be executed'; Break = { & /bin/chmod -x "$root/path/holding/sleep" } }
    ) {
        & $Break
        try {
            # The system's folders are not on this PATH, so the missing one is found, if at all, only after it.
            # The refusal names the program, or nobody could tell why this folder is one of them.
            (Find-Exposed @{ ReadWrite = "$root/path/late" }).Name | Should -BeLike '*while sleep is not on PATH*'        }
        finally { New-Programs holding sleep }
    }
    It 'is protected at the far end when it is a link (Linux)' -Skip:(-not $IsLinux) {
        New-Programs elsewhere sleep
        Remove-Item "$root/path/holding/sleep"
        $null = New-Item -ItemType SymbolicLink "$root/path/holding/sleep" -Value "$root/path/elsewhere/sleep"
        try { (Find-Exposed @{ ReadWrite = "$root/path/elsewhere" }).Name | Should -Be 'the search path of the programs MXC runs' }
        finally { Remove-Item "$root/path/holding/sleep"; New-Programs holding sleep }
    }
    It 'takes no notice of an entry that is not a full path, as MXC does not (Linux)' -Skip:(-not $IsLinux) {
        $env:PATH = "relative:.:$path"
        Find-Exposed @{ ReadWrite = "$root/path/late" } | Should -BeNullOrEmpty
    }
    It 'is one of those this module knows, whatever MXC looks up in a launch with network rules (Linux)' -Skip:(-not $IsLinux) {
        # Every system program is shadowed by one that notes its name and runs the real one.
        $all = New-Folder "$root/path/all"
        $log = "$root/path/log"
        Set-Content "$all/.note" "#!/bin/dash`nn=`${0##*/}`necho `"`$n`" >> '$log'`nfor f in /usr/sbin /usr/bin /sbin /bin; do [ -x `"`$f/`$n`" ] && exec `"`$f/`$n`" `"`$@`"; done`nexit 127"
        & /bin/chmod +x "$all/.note"
        foreach ($f in Get-ChildItem /usr/sbin, /usr/bin) { if (-not (Test-Path "$all/$($f.Name)")) { $null = New-Item -ItemType SymbolicLink "$all/$($f.Name)" -Value "$all/.note" } }
        $policy = New-MxcPolicy | Add-MxcNetworkRule -Egress -Allow -Cidr 10.1.2.0/24 -Port 443
        $json = $Service.ToMxcJson($policy, [Microsoft.PowerShell.Mxc.MxcProcessSpec]::new('/bin/true', $null, [Collections.Generic.Dictionary[string, string]]::new(), 30000))
        Set-Content "$root/path/request.json" $json
        $env:PATH = $all
        & $saved.MXC_EXEC_PATH --config "$root/path/request.json" 2>&1 | Out-Null
        $LASTEXITCODE | Should -Be 0
        $env:PATH = $saved.PATH
        $seen = Get-Content $log | Sort-Object -Unique
        $seen | Should -Contain bwrap
        $seen | Where-Object { $_ -notin $programs } | Should -BeNullOrEmpty
    }
}