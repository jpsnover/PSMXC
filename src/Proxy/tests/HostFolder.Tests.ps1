# The host loads script from the proxy cache, so a policy that lets a container change or replace it is refused at import
# (design D34). The policy service here is the real one; only the session is a double, to see that nothing starts.
BeforeAll {
    . $PSScriptRoot/ProxyTest.ps1
    [Microsoft.PowerShell.Mxc.MxcServices]::Register[Microsoft.PowerShell.Mxc.IMxcPolicyService]($RealPolicies)
    # The policy stores sit beside the cache and would be found first, which would hide a cache that is not found.
    foreach ($f in [Microsoft.PowerShell.Mxc.MxcHostFolders]::All | Where-Object Name -ne 'the proxy cache') {
        $away = Join-Path ([IO.Path]::GetTempPath()) "mxcproxy-none-$([guid]::NewGuid().ToString('n'))"
        [Microsoft.PowerShell.Mxc.MxcHostFolders]::Register($f.Name, [Func[string]] { $away }.GetNewClosure())
    }
    $Sessions.Metadata['Widgets'] = New-Metadata
    $script:folder = New-TestModule
    $script:cache = [Microsoft.PowerShell.Mxc.ProxyGeneration.ProxyCache]::Root
    $script:cacheBase = Split-Path (Split-Path $cache)
    $null = New-Item -ItemType Directory $cache, (Join-Path $TestRoot work), "$cache-other" -Force
    $script:link = Join-Path $TestRoot shortcut
    # A junction needs no privilege on Windows.
    $null = New-Item -ItemType ($IsWindows ? 'Junction' : 'SymbolicLink') $link -Target $cacheBase
    function New-Grant([string[]] $ReadWrite, [string[]] $Deny = @()) {
        $p = [Microsoft.PowerShell.Mxc.MxcPolicy]@{ Name = 'Grants'; UiDisable = $false }
        $p.ReadOnlyPaths.Add($folder)
        foreach ($x in $ReadWrite) { $p.ReadWritePaths.Add($x) }
        foreach ($x in $Deny) { $p.DeniedPaths.Add($x) }
        $p
    }
    function Get-Refusal([hashtable] $With) { try { Import-MxcModule $folder -WarningAction SilentlyContinue @With; $null } catch { $_ } }
}
AfterAll { Remove-TestRoot }

Describe 'A policy that lets the container replace the proxy cache' {
    BeforeEach { Get-Module Widgets | Remove-Module; $Sessions.Ever.Clear() }

    It 'is refused with a grant <Case>, also with -AllowUnenforced' -ForEach @(
        @{ Case = 'on the cache'; Grant = { $cache } }
        @{ Case = 'on the folder above it'; Grant = { Split-Path $cache } }
        @{ Case = 'far above it'; Grant = { $TestRoot } }
        @{ Case = 'below it'; Grant = { Join-Path $cache Widgets } }
        @{ Case = 'above it, with the cache denied'; Grant = { $cacheBase }; Deny = { $cache } }
        @{ Case = 'far above it, with the cache and the folder above it denied'; Grant = { $TestRoot }; Deny = { $cache, (Split-Path $cache) } }
        @{ Case = 'through a link to a folder above it'; Grant = { $link } }
    ) {
        $policy = New-Grant (& $Grant) $(if ($Deny) { & $Deny })
        foreach ($with in @{ MxcPolicy = $policy }, @{ MxcPolicy = $policy; AllowUnenforced = $true }) {
            $e = Get-Refusal $with
            $e.FullyQualifiedErrorId | Should -BeLike 'MxcHostFolderWritable,*'
            $e.TargetObject | Should -BeOfType ([Microsoft.PowerShell.Mxc.MxcPolicy])
            $e.Exception.Field | Should -Be filesystem.readwritePaths
            "$e" | Should -BeLike "*the proxy cache ($cache)*Grant a narrower folder*"
        }
        Get-Module Widgets | Should -BeNullOrEmpty
        $Sessions.Ever.Count | Should -Be 0
    }
    It 'is refused by New-MxcProxyModule too' {
        { New-MxcProxyModule $folder -MxcPolicy (New-Grant $TestRoot) -WarningAction SilentlyContinue } | Should -Throw -ErrorId 'MxcHostFolderWritable,*'
    }
    It 'is refused when the proxy is already cached' {
        # The same policy is harmless until the cache moves under its grant. The key does not change with that.
        $work = Join-Path $TestRoot work; $policy = New-Grant $work
        Import-MxcModule $folder -MxcPolicy $policy -AllowUnenforced -WarningAction SilentlyContinue
        $key = Split-Path (Get-Module Widgets).ModuleBase -Leaf; Remove-Module Widgets
        $name = $IsWindows ? 'LOCALAPPDATA' : 'XDG_CACHE_HOME'; $old = [Environment]::GetEnvironmentVariable($name)
        Copy-Item $cacheBase (Join-Path $work cache) -Recurse
        try {
            [Environment]::SetEnvironmentVariable($name, (Join-Path $work cache))
            (Get-MxcProxyCache Widgets).Key | Should -Contain $key
            (Get-Refusal @{ MxcPolicy = $policy; AllowUnenforced = $true }).FullyQualifiedErrorId | Should -BeLike 'MxcHostFolderWritable,*'
        }
        finally { [Environment]::SetEnvironmentVariable($name, $old) }
    }
    It 'is refused for any other folder the host trusts, by name' {
        $trusted = Join-Path $TestRoot trusted; $null = New-Item -ItemType Directory $trusted
        [Microsoft.PowerShell.Mxc.MxcHostFolders]::Register('a test folder', [Func[string]] { $trusted }.GetNewClosure())
        "$(Get-Refusal @{ MxcPolicy = (New-Grant $trusted) })" | Should -BeLike "*a test folder ($trusted)*"
    }
    It 'says to change the setting when the trusted path <Case>, because no grant helps then' -ForEach @(
        @{ Case = 'is not fully qualified'; Setting = { 'relative/folder' } }
        if ($IsWindows) {
            @{ Case = 'has a device prefix'; Setting = { "\\?\$(Join-Path $TestRoot elsewhere)" } }
            @{ Case = 'is a share of this computer'; Setting = { '\\localhost\C$\elsewhere' } }
        }
    ) {
        $setting = & $Setting
        [Microsoft.PowerShell.Mxc.MxcHostFolders]::Register('a test folder', [Func[string]] { $setting }.GetNewClosure())
        try {
            # A grant that has nothing to do with the path.
            $e = Get-Refusal @{ MxcPolicy = (New-Grant (Join-Path $TestRoot work)); AllowUnenforced = $true }
            $e.FullyQualifiedErrorId | Should -BeLike 'MxcHostFolderWritable,*'
            $e.TargetObject | Should -BeOfType ([Microsoft.PowerShell.Mxc.MxcPolicy])
            "$e".Contains("a test folder ($setting)") | Should -BeTrue
            "$e".Contains('If that path is not a plain local path (it is not fully qualified, starts with a device prefix such as \\?\, or is a share of this computer), no grant helps: change the setting it comes from to the plain local path.') | Should -BeTrue
            $Sessions.Ever.Count | Should -Be 0
        }
        finally { [Microsoft.PowerShell.Mxc.MxcHostFolders]::Register('a test folder', [Func[string]] { [NullString]::Value }) }
    }
}
Describe 'A policy that leaves the proxy cache alone' {
    It 'is accepted with a grant <Case>' -ForEach @(
        @{ Case = 'beside it'; Grant = { Join-Path $TestRoot work } }
        @{ Case = 'on a folder whose name starts the same'; Grant = { "$cache-other" } }
    ) {
        Get-Module Widgets | Remove-Module
        Get-Refusal @{ MxcPolicy = (New-Grant (& $Grant)); AllowUnenforced = $true } | Should -BeNullOrEmpty
        Get-Module Widgets | Should -Not -BeNullOrEmpty
    }
}
