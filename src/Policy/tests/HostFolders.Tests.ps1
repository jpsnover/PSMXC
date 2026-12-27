# docs/design.md D34: a folder whose files the host trusts must be out of a container's reach, by write or by rename.
BeforeAll {
    . "$PSScriptRoot/Helpers.ps1"
    # The stores are apart from everything the policies below grant.
    $script:stores = New-TestRoot store
    Set-TestStore $stores
    $script:root = New-TestRoot hf
    $script:above = New-Folder "$root/above"
    $script:trusted = New-Folder "$above/between/trusted"
    $script:inside = New-Folder "$trusted/inside"
    $script:beside = New-Folder "$root/beside"
    $script:linkType = $IsWindows ? 'Junction' : 'SymbolicLink'
    $null = New-Item -ItemType $linkType "$beside/shortcut" -Value $above
    # 'a' sorts before the two stores, so this folder is the one reported.
    $script:registered = $trusted
    [Microsoft.PowerShell.Mxc.MxcHostFolders]::Register('a trusted test folder', [Func[string]] { $script:registered })

    function Find-Exposed([hashtable] $Rules) {
        $policy = New-MxcPolicy
        if ($Rules.Count) { $policy = $policy | Add-MxcFileRule @Rules }
        $Service.FindWritableHostFolder($policy)
    }
}

Describe 'FindWritableHostFolder' {
    AfterEach { $script:registered = $trusted }
    It 'finds the folder <Name>' -ForEach @(
        @{ Name = 'granted directly'; Rules = { @{ ReadWrite = $trusted } } }
        @{ Name = 'below a grant'; Rules = { @{ ReadWrite = $above } } }
        @{ Name = 'two levels below a grant'; Rules = { @{ ReadWrite = $root } } }
        @{ Name = 'above a grant'; Rules = { @{ ReadWrite = $inside } } }
        @{ Name = 'above a grant in a read-only folder'; Rules = { @{ ReadOnly = $trusted; ReadWrite = $inside } } }
        @{ Name = 'granted through a link'; Rules = { @{ ReadWrite = "$beside/shortcut/between" } } }
        @{ Name = 'with a deny on it, below a grant'; Rules = { @{ ReadWrite = $above; Deny = $trusted } } }
        @{ Name = 'with a read-only rule on it, below a grant'; Rules = { @{ ReadWrite = $above; ReadOnly = $trusted } } }
        @{ Name = 'with a deny above it, below a grant'; Rules = { @{ ReadWrite = $root; Deny = $above } } }
    ) {
        $splat = & $Rules
        $found = Find-Exposed $splat
        $found.Name | Should -Be 'a trusted test folder'
        $found.Path | Should -Be $trusted
    }
    It 'passes a policy with <Name>' -ForEach @(
        @{ Name = 'no rules'; Rules = { @{} } }
        @{ Name = 'a read-only grant on it'; Rules = { @{ ReadOnly = $trusted } } }
        @{ Name = 'a read-only grant above it'; Rules = { @{ ReadOnly = $root } } }
        @{ Name = 'a deny on it'; Rules = { @{ Deny = $trusted } } }
        @{ Name = 'a read-write grant beside it'; Rules = { @{ ReadWrite = $beside } } }
        @{ Name = 'a grant below it that is denied too'; Rules = { @{ ReadWrite = $inside; Deny = $inside } } }
        @{ Name = 'a grant below it that is read-only too'; Rules = { @{ ReadWrite = $inside; ReadOnly = $inside } } }
    ) {
        $splat = & $Rules
        Find-Exposed $splat | Should -BeNullOrEmpty
    }
    It 'checks above a link on the way to a registered folder, and above a link to another link' {
        $script:registered = "$beside/shortcut/between/trusted"
        (Find-Exposed @{ ReadWrite = $beside }).Path | Should -Be $registered
        $hop = New-Folder "$root/hop"
        $null = New-Item -ItemType $linkType "$hop/second" -Value $above -Force
        $null = New-Item -ItemType $linkType "$root/first" -Value "$hop/second" -Force
        $script:registered = "$root/first/between/trusted"
        (Find-Exposed @{ ReadWrite = $hop }).Path | Should -Be $registered
        Find-Exposed @{ ReadWrite = "$root/beside" } | Should -BeNullOrEmpty
    }
    It 'counts a folder that cannot be resolved as writable' {
        # Two links to each other. New-Item will not make a junction to what is not there yet.
        if ($IsWindows) { & cmd /c "mklink /J `"$root\loop-a`" `"$root\loop-b`" & mklink /J `"$root\loop-b`" `"$root\loop-a`"" | Out-Null }
        else { & ln -s loop-b "$root/loop-a"; & ln -s loop-a "$root/loop-b" }
        foreach ($path in "$root/loop-a/x", 'not/qualified') {
            $script:registered = $path
            (Find-Exposed @{}).Path | Should -Be $path
        }
        if ($IsWindows) { & cmd /c rmdir "$root\loop-a" "$root\loop-b" }
    }
    It 'checks a folder that does not exist yet' {
        $script:registered = "$above/later/trusted"
        (Find-Exposed @{ ReadWrite = $above }).Path | Should -Be $registered
        Find-Exposed @{ ReadOnly = $above } | Should -BeNullOrEmpty
    }
    It 'knows the <Scope> policy store, where the store itself looks' -ForEach @(
        @{ Scope = 'per-user'; Folder = 'user' }
        @{ Scope = 'per-machine'; Folder = 'machine' }
    ) {
        $all = [Microsoft.PowerShell.Mxc.MxcHostFolders]::All
        ($all | Where-Object Name -EQ "the $Scope policy store").Path | Should -Be (Join-Path $stores $Folder)
        (Find-Exposed @{ ReadWrite = (New-Folder "$stores/$Folder") }).Name | Should -Be "the $Scope policy store"
    }
}

Describe 'Test-MxcPolicy' {
    BeforeAll {
        function Get-Warnings([hashtable] $Rules) {
            (New-MxcPolicy | Add-MxcFileRule @Rules | Test-MxcPolicy -WarningAction Ignore).Warnings
        }
    }
    It 'warns that a registered folder is exposed' {
        "$(Get-Warnings @{ ReadWrite = $above; Deny = $trusted })" | Should -Match 'a trusted test folder.*MxcHostFolderWritable'
    }
    It 'warns that the folder above a <Kind> can be renamed' -ForEach @(
        @{ Kind = 'deny'; Rules = { @{ ReadWrite = $above; Deny = $inside } } }
        @{ Kind = 'read-only rule'; Rules = { @{ ReadWrite = $above; ReadOnly = $inside } } }
    ) {
        $splat = & $Rules
        @(Get-Warnings $splat) -like "The $Kind on*rename '$trusted'*" | Should -HaveCount 1
    }
    It 'refuses a deny through a link in a writable folder, rather than warning (D41)' {
        $result = New-MxcPolicy | Add-MxcFileRule -ReadWrite $beside -Deny "$beside/shortcut/between" | Test-MxcPolicy -WarningAction Ignore
        $result.IsValid | Should -BeFalse
        $result.Error | Should -Match 'link.*shortcut'
    }
    It 'does not warn when nothing above can be renamed: <Name>' -ForEach @(
        @{ Name = 'a deny directly in the granted folder'; Rules = { @{ ReadWrite = $trusted; Deny = $inside } } }
        @{ Name = 'a deny with nothing writable'; Rules = { @{ ReadOnly = $above; Deny = $inside } } }
    ) {
        $splat = & $Rules
        @(Get-Warnings $splat) -like '*rename*' | Should -BeNullOrEmpty
    }
}

Describe 'Renaming in a real container' {
    BeforeAll {
        . "$PSScriptRoot/ContainerHelpers.ps1"
        Register-TestLauncher (Join-Path $PSHOME ($IsWindows ? 'pwsh.exe' : 'pwsh'))
        $script:work = New-Folder "$root/work"
        $script:box = New-Folder "$root/box"
        foreach ($d in 'a/b', 'd', 'r/s', 'w2') { Set-Content "$(New-Folder "$box/$d")/f.txt" host }
        $script:policy = New-MxcPolicy -ForPowerShell |
            Add-MxcFileRule -ReadWrite $work, $box, "$box/w2" -ReadOnly "$box/r/s" -Deny "$box/a/b", "$box/d"
        # Each folder that moves is moved back, so that the next one is tried on the same tree.
        $try = @('a/b', 'd', 'r/s', 'w2', 'a', 'r', '.' | ForEach-Object {
                $path = $_ -eq '.' ? $box : "$box/$_"
                "try { [IO.Directory]::Move('$path', '$path.moved'); [IO.Directory]::Move('$path.moved', '$path'); '$_=moved' } catch { '$_=kept' }"
            }) -join "`n"
        $script:seen = Invoke-Contained $policy $try
    }
    It '<Path> is <Result>' -ForEach @(
        @{ Path = 'a/b'; Result = 'kept' }    # denied
        @{ Path = 'd'; Result = 'kept' }      # denied, directly in the grant
        @{ Path = 'r/s'; Result = 'kept' }    # read-only
        @{ Path = 'a'; Result = 'moved' }     # above a deny
        @{ Path = 'r'; Result = 'moved' }     # above a read-only rule
        @{ Path = '.'; Result = 'kept' }      # the granted folder itself
    ) {
        $seen | Should -Match "(?m)^$([regex]::Escape($Path))=$Result"
    }
    It 'a read-write grant inside another moves too: it is not sent (D41)' {
        $seen | Should -Match '(?m)^w2=moved'
    }
    It 'lets contained code put its own file where a denied one was' {
        $plant = "[IO.Directory]::Move('$box/a', '$box/old'); `$null = New-Item -ItemType Directory '$box/a/b'; Set-Content '$box/a/b/f.txt' planted; 'DONE'"
        Invoke-Contained $policy $plant | Should -Match 'DONE'
        Get-Content "$box/a/b/f.txt" | Should -Be planted
        Get-Content "$box/old/b/f.txt" | Should -Be host
        @((Test-MxcPolicy $policy -WarningAction Ignore).Warnings) -like "The deny on*rename '$box$([IO.Path]::DirectorySeparatorChar)a'*" | Should -HaveCount 1
    }
}
