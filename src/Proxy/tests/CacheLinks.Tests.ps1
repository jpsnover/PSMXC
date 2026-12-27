# Design D34: the host never reads, writes or deletes the proxy cache through a link inside it.
BeforeDiscovery {
    # A Windows user may make junctions, but file links need an extra right there.
    $script:folderLink = $IsWindows ? 'Junction' : 'SymbolicLink'
}
BeforeAll {
    . $PSScriptRoot/ProxyTest.ps1
    $Sessions.Metadata['Widgets'] = New-Metadata
    $folderLink = $IsWindows ? 'Junction' : 'SymbolicLink'
    $root = [Microsoft.PowerShell.Mxc.ProxyGeneration.ProxyCache]::Root
    $outside = Join-Path $TestRoot outside; $pwned = Join-Path $TestRoot pwned
    function Get-Queries { ($Sessions.Ever | Measure-Object MetadataQueries -Sum).Sum ?? 0 }
    function Import-Test { Import-MxcModule (Join-Path $TestRoot modules/Widgets) -MxcPolicy $policy -PassThru -WarningAction SilentlyContinue -WarningVariable +script:warned }
    # What a container could do with an entry it may write: change the script and record the new hash.
    function Edit-Entry([string] $Entry) {
        Add-Content (Join-Path $Entry Widgets.proxy.psm1) "`nSet-Content '$pwned' x"
        $info = Join-Path $Entry mxc.json; $j = Get-Content $info -Raw | ConvertFrom-Json -AsHashtable
        $j.files['Widgets.proxy.psm1'] = (Get-FileHash (Join-Path $Entry Widgets.proxy.psm1)).Hash
        [IO.File]::WriteAllText($info, ($j | ConvertTo-Json -Depth 9))
    }
    # Moves part of the cache out and leaves a link to it.
    function Move-Out([string] $Path, [string] $LinkType) {
        $null = New-Item -ItemType Directory $outside -Force
        $target = Join-Path $outside (Split-Path $Path -Leaf)
        Move-Item -LiteralPath $Path $target
        $null = New-Item -ItemType $LinkType -Path $Path -Target $target
    }
    function Get-Outside { Get-ChildItem $outside -Recurse -File | Sort-Object FullName | ForEach-Object { "$($_.FullName) $((Get-FileHash $_).Hash)" } }
    function Test-Link([string] $Path) { [bool]([IO.File]::GetAttributes($Path) -band [IO.FileAttributes]::ReparsePoint) }
}
AfterAll { Remove-TestRoot }

Describe 'A link inside the proxy cache' {
    BeforeEach {
        Remove-Module Widgets -ErrorAction Ignore
        # Links first, so that this clean-up can't follow one even if the code under test would.
        Get-ChildItem $root -Recurse -Attributes ReparsePoint -ErrorAction Ignore | ForEach-Object { $_.Delete() }
        foreach ($p in $root, $outside, $pwned) { if (Test-Path $p) { Remove-Item $p -Recurse -Force } }
        $null = New-TestModule
        $script:policy = New-TestPolicy
        $null = Import-Test
        Remove-Module Widgets
        $script:entry = (Get-MxcProxyCache Widgets).Path
        $script:queries = Get-Queries; $script:warned = @()
    }

    It 'control: a changed entry whose hashes fit would run, so only the link check protects these' {
        Edit-Entry $entry
        $null = Import-Test
        $pwned | Should -Exist
    }

    It 'at the entry: is replaced, and what it leads to is neither run nor changed' {
        Edit-Entry $entry
        Move-Out $entry $folderLink
        $before = Get-Outside
        (Import-Test).Name | Should -Be Widgets
        $pwned | Should -Not -Exist
        Get-Outside | Should -Be $before
        Test-Link $entry | Should -BeFalse
        Get-Queries | Should -Be ($queries + 1) -Because 'metadata behind the link is not used either'
        "$warned" | Should -BeLike "*$entry is a link*"
        Remove-Module Widgets
        $null = Import-Test
        Get-Queries | Should -Be ($queries + 1) -Because 'the new entry is used'
    }

    It 'at the entry, leading nowhere: is replaced' {
        Move-Out $entry $folderLink
        Remove-Item $outside -Recurse -Force
        (Import-Test).Name | Should -Be Widgets
        Test-Link $entry | Should -BeFalse
        $outside | Should -Not -Exist
    }

    It 'at the <Level> folder: refuses the import and names the link' -ForEach @(@{ Level = 'version'; Up = 1 }, @{ Level = 'module'; Up = 2 }) {
        Edit-Entry $entry
        $link = $entry; foreach ($i in 1..$Up) { $link = Split-Path $link }
        Move-Out $link $folderLink
        $before = Get-Outside
        $e = { Import-Test } | Should -Throw -PassThru
        $e.FullyQualifiedErrorId | Should -BeLike 'MxcProxyCacheLink,*'
        $e.Exception.Message | Should -BeLike "$link is a link*"
        $pwned | Should -Not -Exist
        Get-Module Widgets | Should -BeNullOrEmpty
        Get-Queries | Should -Be $queries -Because 'it is refused before a container is asked'
        Get-Outside | Should -Be $before
        # Nor does a key that has no entry yet write there.
        $policy.ReadOnlyPaths.Add((Join-Path $TestRoot more))
        Get-MxcErrorId { Import-Test } | Should -Be MxcProxyCacheLink
        Get-Outside | Should -Be $before
        Test-Link $link | Should -BeTrue
        $count = $Sessions.Ever.Count
        Get-MxcErrorId { New-MxcProxyModule (Join-Path $TestRoot modules/Widgets) -MxcPolicy $policy -Confirm:$false } | Should -Be MxcProxyCacheLink
        $Sessions.Ever.Count | Should -Be $count
        Get-Outside | Should -Be $before
    }

    It 'at a folder in the entry that mxc.json does not list: the entry is made again without it' {
        $null = New-Item -ItemType Directory (Join-Path $outside de-DE) -Force
        Set-Content (Join-Path $outside de-DE/Widgets-help.xml) kept
        $null = New-Item -ItemType $folderLink (Join-Path $entry de-DE) -Target (Join-Path $outside de-DE)
        $before = Get-Outside
        (Import-Test).Name | Should -Be Widgets
        "$warned" | Should -BeLike "*de-DE is a link*"
        Join-Path $entry de-DE | Should -Not -Exist
        Get-Outside | Should -Be $before
    }

    It 'at the file <_>: the entry is made again without it (needs an extra right on Windows)' -Skip:$IsWindows -ForEach 'mxc.json', 'Widgets.proxy.psm1', 'metadata.json' {
        Edit-Entry $entry
        Move-Out (Join-Path $entry $_) SymbolicLink
        $before = Get-Outside
        (Import-Test).Name | Should -Be Widgets
        $pwned | Should -Not -Exist
        Test-Link (Join-Path $entry $_) | Should -BeFalse
        Get-Outside | Should -Be $before
        Get-Queries | Should -Be ($queries + 1)
    }

    It 'made after the import is not followed for help or completion data' {
        $module = Import-Test
        Move-Out $entry $folderLink
        Invoke-Internal ProxyGeneration.ProxyCache TryReadMetadata @($entry, $null, $null) | Should -BeNullOrEmpty
        $module | Remove-Module
    }

    It 'is not deleted through by Clear-MxcProxyCache: <Level>' -ForEach @(@{ Level = 'entry'; Up = 0 }, @{ Level = 'version folder'; Up = 1 }, @{ Level = 'module folder'; Up = 2 }) {
        $item = Get-MxcProxyCache Widgets
        $link = $entry; for ($i = 0; $i -lt $Up; $i++) { $link = Split-Path $link }
        Move-Out $link $folderLink
        $before = Get-Outside
        $before.Count | Should -BeGreaterThan 3
        Clear-MxcProxyCache
        Get-Outside | Should -Be $before
        # An entry that was listed before the link was made.
        $item | Clear-MxcProxyCache -ErrorAction SilentlyContinue -ErrorVariable failed
        Get-Outside | Should -Be $before
        if ($Up) { $failed[0].FullyQualifiedErrorId | Should -BeLike 'MxcProxyCacheLink,*' }
    }

    It 'in an entry is not deleted through by Clear-MxcProxyCache' {
        $null = New-Item -ItemType Directory (Join-Path $outside de-DE) -Force
        Set-Content (Join-Path $outside de-DE/keep.txt) kept
        $null = New-Item -ItemType $folderLink (Join-Path $entry de-DE) -Target (Join-Path $outside de-DE)
        Clear-MxcProxyCache
        $entry | Should -Not -Exist
        Get-Content (Join-Path $outside de-DE/keep.txt) | Should -Be kept
    }

    It 'is found when the cache folder is given with ..' {
        $name = $IsWindows ? 'LOCALAPPDATA' : 'XDG_CACHE_HOME'; $old = [Environment]::GetEnvironmentVariable($name)
        Edit-Entry $entry
        Move-Out $entry $folderLink
        try {
            [Environment]::SetEnvironmentVariable($name, (Join-Path $old x ..))
            $null = Import-Test
        }
        finally { [Environment]::SetEnvironmentVariable($name, $old) }
        $pwned | Should -Not -Exist
    }

    It 'may be the cache folder itself' {
        Move-Out $root $folderLink
        (Import-Test).Name | Should -Be Widgets
        Get-Queries | Should -Be $queries
        $warned | Should -BeNullOrEmpty
        Clear-MxcProxyCache
        Get-MxcProxyCache | Should -BeNullOrEmpty
        Test-Link $root | Should -BeTrue
    }
}
