BeforeAll {
    . "$PSScriptRoot/Helpers.ps1"
    Set-TestStore (New-TestRoot store)
    $script:root = New-TestRoot work
    $script:ro = New-Folder "$root/repo"
    $script:rw = New-Folder "$root/repo/out"
    $script:deny = New-Folder "$root/repo/.secrets"
    function New-Sample { New-MxcPolicy -Name Sample | Add-MxcFileRule -ReadOnly $ro -ReadWrite $rw -Deny $deny }
    function New-Spec([hashtable] $Env = @{ SYSTEMROOT = 'r'; LOCALAPPDATA = 'l'; A = '1' }, [string] $Cwd = $rw, [int] $Timeout = 5000) {
        $d = [Collections.Generic.Dictionary[string, string]]::new()
        foreach ($k in $Env.Keys) { $d[$k] = $Env[$k] }
        [Microsoft.PowerShell.Mxc.MxcProcessSpec]::new('tool arg', $Cwd, $d, $Timeout)
    }
    function New-EnvMap([hashtable] $Values) {
        $d = [Collections.Generic.Dictionary[string, string]]::new([StringComparer]::Ordinal)
        foreach ($k in $Values.Keys) { $d[$k] = $Values[$k] }
        , $d
    }
}

Describe 'ToMxcJson' {
    It 'writes a complete request with an explicit environment' {
        $j = ConvertTo-Hashtable $Service.ToMxcJson((New-Sample), (New-Spec))
        $j.version | Should -Be '1.0.0'
        $j.containment | Should -Be 'process'
        $j.process.commandLine | Should -Be 'tool arg'
        $j.process.cwd | Should -Be $rw
        $j.process.inheritDefaultEnv | Should -BeFalse
        $j.process.env | Should -Contain 'A=1'
        $j.process.timeout | Should -Be 5000
        $j.filesystem.readonlyPaths | Should -Be @($ro)
        $j.filesystem.readwritePaths | Should -Be @($rw)
        $j.filesystem.deniedPaths | Should -Be @($deny)
        $j.network.egress.default | Should -Be 'deny'
        $j.network.ingress.hostLoopback | Should -Be 'deny'
        $j.ui.disable | Should -BeTrue
    }
    It 'omits cwd and timeout when not set, and never emits the sidecar or the name' {
        $json = $Service.ToMxcJson((New-Sample), (New-Spec -Cwd '' -Timeout 0))
        $j = ConvertTo-Hashtable $json
        $j.process.Keys | Should -Not -Contain 'cwd'
        $j.process.Keys | Should -Not -Contain 'timeout'
        foreach ($word in 'powershell', 'Sample', 'TOKEN', 'languageMode', 'stateSync') { $json | Should -Not -Match $word }
    }
    It 'refuses <Field>' -ForEach @(
        @{ Field = 'process.cwd'; Make = { New-Spec -Cwd 'relative' } }
        @{ Field = 'process.env'; Make = { New-Spec -Env @{ 'A=B' = '1'; SYSTEMROOT = 'r'; LOCALAPPDATA = 'l' } } }
    ) {
        $policy = New-Sample
        Assert-Refused { $Service.ToMxcJson($policy, (& $Make)) } MxcInvalidPolicy $Field
    }
    It 'requires SYSTEMROOT and LOCALAPPDATA on Windows' -Skip:(-not $IsWindows) {
        Assert-Refused { $Service.ToMxcJson((New-Sample), (New-Spec -Env @{ A = '1' })) } MxcInvalidPolicy 'process.env'
    }
    It 'refuses a containment this OS does not have' {
        $p = New-Sample
        $p.Containment = $IsLinux ? 'processcontainer' : 'bubblewrap'
        Assert-Refused { $Service.ToMxcJson($p, $null) } MxcInvalidPolicy 'containment'
    }
    It 'puts the policy in the exception so a launch can report it' {
        $p = New-Sample; $p.ReadOnlyPaths.Add('relative')
        try { $Service.ToMxcJson($p, $null) } catch { $e = $_.Exception.InnerException }
        $e.Policy | Should -Be $p
        $e.Field | Should -BeLike 'filesystem.readonlyPaths*'
    }
}

Describe 'GetHash' {
    It 'is a SHA-256 that ignores the name and the order of rules' {
        $a = New-MxcPolicy -Name one | Add-MxcFileRule -ReadOnly $ro, $rw |
            Add-MxcNetworkRule -Egress -Allow -Cidr 10.0.0.0/8, 192.168.0.0/16 -Port 443, 80
        $b = New-MxcPolicy -Name two | Add-MxcFileRule -ReadOnly $rw | Add-MxcFileRule -ReadOnly $ro |
            Add-MxcNetworkRule -Egress -Allow -Cidr 192.168.0.0/16, 10.0.0.0/8 -Port 80, 443
        $Service.GetHash($a) | Should -Match '^[0-9a-f]{64}$'
        $Service.GetHash($a) | Should -Be $Service.GetHash($b)
    }
    It 'changes when <Name> changes' -ForEach @(
        @{ Name = 'a path'; Change = { $args[0].ReadOnlyPaths.Add($rw) } }
        @{ Name = 'the network default'; Change = { $args[0].EgressDefaultAllow = $true } }
        @{ Name = 'the UI'; Change = { $args[0].UiDisable = $false } }
        @{ Name = 'the language mode in the sidecar'; Change = { $args[0].Sidecar.LanguageMode = 'ConstrainedLanguage' } }
        @{ Name = 'the environment filter'; Change = { $args[0].Sidecar.EnvironmentDeny.Add('X*') } }
        @{ Name = 'an unmodelled section'; Change = { $args[0].ExtensionJson['lifecycle'] = '{"destroyOnExit":true}' } }
    ) {
        $a = New-MxcPolicy | Add-MxcFileRule -ReadOnly $ro
        $b = $a.Clone()
        & $Change $b
        $Service.GetHash($b) | Should -Not -Be $Service.GetHash($a)
    }
}

Describe 'FilterEnvironment' {
    BeforeAll {
        $script:source = New-EnvMap @{
            KEEP = '1'; MY_TOKEN = 't'; github_token = 't'; ApiSecret = 's'; DB_PASSWORD = 'p'; SSH_KEY = 'k'
            AWS_CREDENTIALS = 'c'; '=C:' = 'x'; SYSTEMROOT = 'sr'; LOCALAPPDATA = 'la'; PATH = '/p'; HOME = '/h'
        }
    }
    It 'drops secrets by default, ignoring case, and hidden drive variables' {
        $r = $Service.FilterEnvironment((New-MxcPolicy), $source)
        $r['KEEP'] | Should -Be '1'
        $r.Keys | Should -Not -Contain '=C:'
        foreach ($k in 'MY_TOKEN', 'github_token', 'ApiSecret', 'DB_PASSWORD', 'SSH_KEY', 'AWS_CREDENTIALS') { $r.Keys | Should -Not -Contain $k }
    }
    It 'applies allow and deny, and still includes what the platform needs' {
        $p = New-MxcPolicy | Set-MxcEnvironmentRule -Allow 'KE*' -Deny 'SYSTEMROOT', 'PATH'
        $r = $Service.FilterEnvironment($p, $source)
        $required = $IsWindows ? @('SYSTEMROOT', 'LOCALAPPDATA') : @('PATH', 'HOME')
        @($r.Keys | Sort-Object) | Should -Be @(@('KEEP') + $required | Sort-Object)
        $r[$required[0]] | Should -Be $source[$required[0]]
    }
    It 'supplies the required variables when the caller has none' {
        $r = $Service.FilterEnvironment((New-MxcPolicy), (New-EnvMap @{}))
        foreach ($k in ($IsWindows ? @('SYSTEMROOT', 'LOCALAPPDATA') : @('PATH', 'HOME'))) { $r[$k] | Should -Not -BeNullOrEmpty }
    }
    It 'adds to the default deny patterns, and replaces them only with -Replace' {
        $r = $Service.FilterEnvironment((New-MxcPolicy | Set-MxcEnvironmentRule -Deny 'KEEP'), $source)
        $r.Keys | Should -Not -Contain 'KEEP'
        $r.Keys | Should -Not -Contain 'MY_TOKEN'
        $r = $Service.FilterEnvironment((New-MxcPolicy | Set-MxcEnvironmentRule -Deny 'KEEP' -Replace), $source)
        $r.Keys | Should -Contain 'MY_TOKEN'
    }
}

Describe 'IsPathGranted' {
    BeforeAll { $script:p = New-Sample }
    It '<Path> read=<Read> write=<Write>' -ForEach @(
        @{ Path = 'repo'; Read = $true; Write = $false }
        @{ Path = 'repo/src/file.cs'; Read = $true; Write = $false }
        @{ Path = 'repo/out'; Read = $true; Write = $true }
        @{ Path = 'repo/out/a/b'; Read = $true; Write = $true }
        @{ Path = 'repo/outside'; Read = $true; Write = $false }
        @{ Path = 'repo/.secrets'; Read = $false; Write = $false }
        @{ Path = 'repo/.secrets/key'; Read = $false; Write = $false }
        @{ Path = 'repository'; Read = $false; Write = $false }
        @{ Path = 'elsewhere'; Read = $false; Write = $false }
    ) {
        $full = Join-Path $root $Path
        $Service.IsPathGranted($p, $full, $false) | Should -Be $Read
        $Service.IsPathGranted($p, $full, $true) | Should -Be $Write
    }
    It 'refuses relative paths and paths with ..' {
        $Service.IsPathGranted($p, 'repo', $false) | Should -BeFalse
        $Service.IsPathGranted($p, "$rw/../out", $false) | Should -BeFalse
    }
    It 'lets the more specific rule win, and read-only win a tie' {
        $inner = New-Folder "$deny/reopened"
        $q = New-Sample | Add-MxcFileRule -ReadOnly $inner, $rw
        $Service.IsPathGranted($q, "$inner/f", $false) | Should -BeTrue
        $Service.IsPathGranted($q, "$rw/f", $true) | Should -BeFalse
    }
    It 'follows links, so a link out of a grant is not granted' {
        $outside = New-Folder "$root/private"
        $link = Join-Path $rw link
        $null = New-Item -ItemType ($IsWindows ? 'Junction' : 'SymbolicLink') -Path $link -Target $outside
        $Service.IsPathGranted($p, $link, $false) | Should -BeFalse
        $Service.IsPathGranted($p, "$link/file", $false) | Should -BeFalse
    }
    It 'compares names with the OS case rule' {
        $Service.IsPathGranted($p, $ro.ToUpperInvariant(), $false) | Should -Be (-not $IsLinux)
    }
}

Describe 'Resolve' {
    BeforeAll {
        $script:file = Join-Path $root 'saved.mxc.json'
        New-Sample | Export-MxcPolicy $file
        New-Sample | Register-MxcPolicy -Name Registered
    }
    It 'accepts an object and returns a copy' {
        $p = New-Sample
        $r = $Service.Resolve($p, $null)
        [object]::ReferenceEquals($p, $r) | Should -BeFalse
        $Service.GetHash($r) | Should -Be $Service.GetHash($p)
        $Service.Resolve([psobject]$p, $null).Name | Should -Be Sample
    }
    It 'accepts a registered name, ignoring case' {
        $Service.Resolve('registered', $ExecutionContext.SessionState).ReadWritePaths | Should -Be @($rw)
    }
    It 'accepts a path, relative to the current location' {
        $Service.Resolve($file, $null).Name | Should -Be Sample
        Push-Location $root
        try { $Service.Resolve('./saved.mxc.json', $ExecutionContext.SessionState).Name | Should -Be Sample } finally { Pop-Location }
        $Service.Resolve((Get-Item $file), $null).Name | Should -Be Sample
    }
    It 'refuses <Name>' -ForEach @(
        @{ Name = 'an unknown name'; Value = 'NoSuchPolicy' }
        @{ Name = 'a missing file'; Value = './nope.mxc.json' }
        @{ Name = 'another type'; Value = 42 }
    ) {
        Assert-Refused { $Service.Resolve($Value, $ExecutionContext.SessionState) } MxcPolicyNotFound
    }
    It 'validates an object it is given' {
        $p = New-Sample; $p.Version = '2.0.0'
        Assert-Refused { $Service.Resolve($p, $null) } MxcUnsupportedVersion 'version'
    }
}
