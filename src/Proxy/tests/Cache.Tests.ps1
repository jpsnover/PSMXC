BeforeAll {
    . $PSScriptRoot/ProxyTest.ps1
    $Sessions.Metadata['Widgets'] = New-Metadata
    function Import-Test([hashtable] $With = @{}) { Import-MxcModule (Join-Path $TestRoot modules/Widgets) -MxcPolicy $policy -PassThru @With }
    function Get-Queries { ($Sessions.Ever | Measure-Object MetadataQueries -Sum).Sum ?? 0 }
}
AfterAll { Remove-TestRoot }

Describe 'Proxy cache' {
    BeforeEach {
        Remove-Module Widgets -ErrorAction Ignore
        Clear-MxcProxyCache
        $script:folder = New-TestModule -Files @{ 'extra.ps1' = '1'; 'Widgets.format.ps1xml' = '<Configuration/>'; 'Widgets.types.ps1xml' = '<Types/>' } -Manifest "FormatsToProcess = 'Widgets.format.ps1xml'; TypesToProcess = 'Widgets.types.ps1xml'"
        $script:policy = New-TestPolicy
        $null = Import-Test
        Remove-Module Widgets
        $script:queries = Get-Queries
    }

    It 'starts no container on a hit' {
        $starts = ($Sessions.Ever | Measure-Object Starts -Sum).Sum
        $null = Import-Test
        Get-Queries | Should -Be $queries
        ($Sessions.Ever | Measure-Object Starts -Sum).Sum | Should -Be $starts
    }

    It 'misses when <Input> changes' -ForEach @(
        @{ Input = 'the manifest'; Change = { Add-Content (Join-Path $folder Widgets.psd1) '# x' } }
        @{ Input = 'the root module'; Change = { Add-Content (Join-Path $folder Widgets.psm1) '# x' } }
        @{ Input = 'a dot-sourced file'; Change = { Add-Content (Join-Path $folder extra.ps1) '# x' } }
        @{ Input = 'the format file'; Change = { Set-Content (Join-Path $folder Widgets.format.ps1xml) '<Configuration></Configuration>' } }
        @{ Input = 'the types file'; Change = { Set-Content (Join-Path $folder Widgets.types.ps1xml) '<Types></Types>' } }
        @{ Input = 'the policy'; Change = { $policy.ReadWritePaths.Add((Join-Path $TestRoot elsewhere)) } }
        @{ Input = 'the language mode'; Change = { $script:more = @{ LanguageMode = 'ConstrainedLanguage' } } }
        @{ Input = 'the endpoint language mode'; Change = { $script:more = @{ EndpointLanguageMode = 'ConstrainedLanguage' } } }
    ) {
        $script:more = @{}
        . $Change
        $null = Import-Test $more
        Get-Queries | Should -Be ($queries + 1)
        @(Get-MxcProxyCache Widgets).Count | Should -Be 2
    }

    It 'keys on the PowerShell version, the policy and both modes' {
        $new = { param($h) $v = @{ f = 'f'; p = 'p'; l = 'l'; e = 'e'; s = 's' }; foreach ($k in $h.Keys) { $v[$k] = $h[$k] }; [Microsoft.PowerShell.Mxc.ProxyGeneration.ProxyKeyInputs]::new($v.f, $v.p, $v.l, $v.e, $v.s).ComputeKey() }
        $keys = @(@{}, @{ f = 'x' }, @{ p = 'x' }, @{ l = 'x' }, @{ e = 'x' }, @{ s = 'x' }, @{ f = 'fp'; p = '' } | ForEach-Object { & $new $_ })
        @($keys | Select-Object -Unique).Count | Should -Be 7
        & $new @{} | Should -Be $keys[0]
    }

    It 'keys on the generator version' {
        # The version is a constant, so the key is computed here from what it is said to hold.
        $version = [Microsoft.PowerShell.Mxc.ProxyGeneration.ProxyGenerator]::Version
        $os = $IsWindows ? 'windows' : $IsMacOS ? 'macos' : 'linux'
        $key = { param($v) $t = -join ('mxc-proxy', "$v", $os, 'f', 'p', 'l', 'e', 's' | ForEach-Object { "$($_.Length):$_;" }); [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($t))).Substring(0, 40).ToLowerInvariant() }
        $now = [Microsoft.PowerShell.Mxc.ProxyGeneration.ProxyKeyInputs]::new('f', 'p', 'l', 'e', 's').ComputeKey()
        $now | Should -Be (& $key $version)
        $now | Should -Not -Be (& $key ($version + 1))
    }

    It 'finds nested modules named in the manifest' {
        Set-Content (Join-Path $folder Nested.dll) one
        Set-Content (Join-Path $folder Widgets.psd1) "@{ RootModule = 'Widgets.psm1'; ModuleVersion = '1.2.3'; NestedModules = 'Nested.dll' }"
        $a = [Microsoft.PowerShell.Mxc.ProxyGeneration.ModuleSource]::Resolve($folder, $folder, '', $null, $null, $null)
        $before = $a.FilesHash
        Set-Content (Join-Path $folder Nested.dll) two
        $b = [Microsoft.PowerShell.Mxc.ProxyGeneration.ModuleSource]::Resolve($folder, $folder, '', $null, $null, $null)
        $a.IsBinary | Should -BeTrue
        $before | Should -Not -Be $b.FilesHash
    }

    It 'regenerates a tampered <_> without a container' -ForEach 'Widgets.proxy.psm1', 'Widgets.psd1' {
        $entry = Get-MxcProxyCache Widgets
        $file = Join-Path $entry.Path $_
        $good = Get-Content $file -Raw
        Add-Content $file "`nSet-Content '$TestRoot/pwned' x"
        $null = Import-Test -With @{ WarningAction = 'SilentlyContinue'; WarningVariable = '+warned' }
        Join-Path $TestRoot pwned | Should -Not -Exist
        Get-Content $file -Raw | Should -BeExactly $good
        Get-Queries | Should -Be $queries
    }

    It 'asks the container again when the metadata is damaged too' {
        $entry = Get-MxcProxyCache Widgets
        Add-Content (Join-Path $entry.Path metadata.json) ' '
        $null = Import-Test -With @{ WarningAction = 'SilentlyContinue' }
        Get-Queries | Should -Be ($queries + 1)
    }

    It 'treats a damaged mxc.json as a miss: <_>' -ForEach '', '{}', 'calc', '{"name":"..\\..\\x"}' {
        $entry = Get-MxcProxyCache Widgets
        Set-Content (Join-Path $entry.Path mxc.json) $_
        (Import-Test -With @{ WarningAction = 'SilentlyContinue' }).Name | Should -Be Widgets
        Get-Queries | Should -Be ($queries + 1)
    }

    It 'refuses a recorded file outside the entry' {
        $entry = Get-MxcProxyCache Widgets
        $info = Join-Path $entry.Path mxc.json
        $j = Get-Content $info -Raw | ConvertFrom-Json -AsHashtable
        Set-Content (Join-Path $TestRoot outside) x
        $j.files['../../../../../outside'] = (Get-FileHash (Join-Path $TestRoot outside)).Hash
        $j | ConvertTo-Json -Depth 9 | Set-Content $info
        $a = @($entry.Path, $entry.Key, $null, $null)
        $m = [Microsoft.PowerShell.Mxc.ProxyGeneration.ProxyCache].GetMethod('TryOpen', [Reflection.BindingFlags]'Static,NonPublic')
        $m.Invoke($null, $a) | Should -BeFalse
        $a[3] | Should -BeLike "*outside the folder"
    }

    It 'holds every artifact of the specification' {
        $files = Get-ChildItem (Get-MxcProxyCache Widgets).Path | ForEach-Object Name
        foreach ($f in 'Widgets.psd1', 'Widgets.proxy.psm1', 'completers.json', 'mxc.json', 'metadata.json') { $files | Should -Contain $f }
        $c = Get-Content (Join-Path (Get-MxcProxyCache Widgets).Path completers.json) -Raw | ConvertFrom-Json
        $c.'Get-Widget'.Color | Should -Be 'Red', 'Green'
        $c.'Get-Widget'.Size | Should -Be 'Small', 'Extra Large'
    }

    It 'is private to the user (not checked on Windows, where LOCALAPPDATA already is)' -Skip:$IsWindows {
        (Get-Item (Get-MxcProxyCache Widgets).Path).UnixFileMode | Should -Be ([IO.UnixFileMode]'UserRead,UserWrite,UserExecute')
    }
}

Describe 'Cache cmdlets' {
    BeforeAll {
        Clear-MxcProxyCache
        $script:policy = New-TestPolicy
        foreach ($n in 'Widgets', 'Gadgets') {
            $Sessions.Metadata[$n] = New-Metadata -Name $n -Commands @{ name = "Get-$n"; kind = 'Function' }
            Import-MxcModule (New-TestModule $n) -MxcPolicy $policy
        }
    }
    It 'lists by name and version' {
        @(Get-MxcProxyCache).Count | Should -Be 2
        $e = Get-MxcProxyCache wid*
        $e.Name, $e.Version, $e.PolicyName, $e.LanguageMode | Should -Be 'Widgets', '1.2.3', 'BuildTools', 'FullLanguage'
        $e.Commands | Should -Be 'Get-Widgets'
        Get-MxcProxyCache Widgets 9.9 | Should -BeNullOrEmpty
    }
    It 'clears with -WhatIf, by pipeline and by name' {
        Clear-MxcProxyCache -WhatIf
        @(Get-MxcProxyCache).Count | Should -Be 2
        Get-MxcProxyCache Gadgets | Clear-MxcProxyCache
        (Get-MxcProxyCache).Name | Should -Be Widgets
        Clear-MxcProxyCache widgets
        Get-MxcProxyCache | Should -BeNullOrEmpty
        # Empty folders go too, but never the root's parent.
        Get-ChildItem ([Microsoft.PowerShell.Mxc.ProxyGeneration.ProxyCache]::Root) | Should -BeNullOrEmpty
    }
    It 'deletes nothing outside the cache' {
        $keep = New-Item -ItemType Directory (Join-Path $TestRoot keep/a/b/c) -Force
        foreach ($p in $keep.FullName, [Microsoft.PowerShell.Mxc.ProxyGeneration.ProxyCache]::Root, (Join-Path ([Microsoft.PowerShell.Mxc.ProxyGeneration.ProxyCache]::Root) '../../../keep/a')) {
            { [Microsoft.PowerShell.Mxc.ProxyGeneration.ProxyCache]::Remove($p) } | Should -Throw '*not an entry*'
        }
        $keep.FullName | Should -Exist
    }
    It 'is registered as a folder the host trusts, and follows the environment' {
        function Get-Folder { ([Microsoft.PowerShell.Mxc.MxcHostFolders]::All | Where-Object Name -eq 'the proxy cache').Path }
        $name = $IsWindows ? 'LOCALAPPDATA' : 'XDG_CACHE_HOME'; $old = [Environment]::GetEnvironmentVariable($name)
        Get-Folder | Should -Be ([Microsoft.PowerShell.Mxc.ProxyGeneration.ProxyCache]::Root)
        try { [Environment]::SetEnvironmentVariable($name, (Join-Path $TestRoot moved)); Get-Folder | Should -BeLike (Join-Path $TestRoot moved *) }
        finally { [Environment]::SetEnvironmentVariable($name, $old) }
    }
    It 'puts an entry in MxcProxyCache, by name, version and key, under the per-user cache folder' {
        $base = $IsWindows ? [IO.Path]::Combine($env:LOCALAPPDATA, 'PowerShell') : $IsMacOS ? [IO.Path]::Combine($HOME, 'Library', 'Caches', 'powershell') : [IO.Path]::Combine($env:XDG_CACHE_HOME, 'powershell')
        Import-MxcModule (New-TestModule Widgets) -MxcPolicy $policy -Force
        $e = Get-MxcProxyCache Widgets
        $e.Path | Should -BeExactly ([IO.Path]::Combine($base, 'MxcProxyCache', 'Widgets', '1.2.3', $e.Key))
        Join-Path $e.Path metadata.json | Should -Exist
    }
    It 'uses the platform cache folder' {
        Invoke-Internal ProxyGeneration.ProxyCache UnixRoot @($false, '/x/cache', '/home/u') | Should -Match '^/x/cache[\\/]powershell[\\/]MxcProxyCache$'
        Invoke-Internal ProxyGeneration.ProxyCache UnixRoot @($false, 'relative', '/home/u') | Should -Match '^/home/u[\\/]\.cache[\\/]powershell'
        Invoke-Internal ProxyGeneration.ProxyCache UnixRoot @($true, '/x/cache', '/Users/u') | Should -Match '^/Users/u[\\/]Library[\\/]Caches'
    }
}

Describe 'Resolving a module without running it' {
    BeforeAll {
        $script:lib = Join-Path $TestRoot lib
        foreach ($v in '1.0.0', '2.5.0', '10.0.0') {
            $d = New-Item -ItemType Directory (Join-Path $lib Tools $v) -Force
            Set-Content (Join-Path $d Tools.psd1) "@{ ModuleVersion = '$v'; RootModule = 'Tools.psm1' }"; Set-Content (Join-Path $d Tools.psm1) 'throw "ran"'
        }
        function Resolve([string] $Name, $Min, $Max, $Req) { [Microsoft.PowerShell.Mxc.ProxyGeneration.ModuleSource]::Resolve($Name, [NullString]::Value, $lib, $Min, $Max, $Req) }
        function Read-Manifest([string] $Text) { $f = Join-Path $TestRoot "m$([guid]::NewGuid().ToString('n')).psd1"; [IO.File]::WriteAllText($f, $Text); Invoke-Internal ProxyGeneration.StaticManifest Read @($f) }
    }
    It 'takes the highest version that fits' {
        (Resolve Tools).Version | Should -Be '10.0.0'
        (Resolve tools $null '3.0').Version | Should -Be '2.5.0'
        (Resolve Tools $null $null '1.0').Version | Should -Be '1.0.0'
        { Resolve Tools '11.0' } | Should -Throw '*No module*'
        { Resolve '../Tools' } | Should -Throw '*No module*'
    }
    It 'reads $PSEdition conditions, $PSScriptRoot and nested data' {
        $m = Read-Manifest "# c`n<# d #> @{ RootModule = if (`$PSEdition -eq 'Core') { 'core.psm1' } else { 'desk.psm1' }; P = `"`$PSScriptRoot/x`"; L = @('a', 'b'); H = @{ N = 1 }; T = `$true }"
        $m.RootModule | Should -Be 'core.psm1'
        $m.P | Should -Be "$($TestRoot)/x"
        $m.L | Should -Be 'a', 'b'
        $m.H.N, $m.T | Should -Be 1, $true
    }
    It 'runs nothing in a manifest: <Text>' -ForEach @(
        @{ Text = '@{ ModuleVersion = $(Set-Content pwned x; "1.0") }' }, @{ Text = '@{ ModuleVersion = (Set-Content pwned x) }' }, @{ Text = '@{ ModuleVersion = [IO.File]::WriteAllText("pwned", "x") }' }
        @{ Text = '@{ ModuleVersion = "$(Set-Content pwned x)" }' }, @{ Text = '@{ ModuleVersion = & { Set-Content pwned x } }' }
    ) {
        Push-Location $TestRoot
        try { $m = Read-Manifest $Text; $m.ModuleVersion | Should -Not -BeOfType ([string]); 'pwned' | Should -Not -Exist } finally { Pop-Location }
    }
    It 'refuses <Text>' -ForEach @(@{ Text = "using module Evil`n@{}" }, @{ Text = 'Set-Content pwned x' }, @{ Text = '@{}; calc' }, @{ Text = '@{' }, @{ Text = '' }) {
        { Read-Manifest $Text } | Should -Throw "*can't be read as data*"
    }
}
