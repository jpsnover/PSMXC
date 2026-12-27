# A location or a variable name from a container must not take the host to another machine or write to its terminal.
BeforeAll {
    . "$PSScriptRoot/Helpers.ps1"; $Stateful = Join-Path $PSScriptRoot Modules Stateful Stateful.psm1; $start = "$PWD"
    $flags = [Reflection.BindingFlags]'Static,NonPublic'; $type = $sessions.GetType().Assembly.GetType('Microsoft.PowerShell.Mxc.Runtime.LocalFolder')
    $links = $type.GetProperty('LinkTarget', $flags); $systems = $type.GetProperty('FileSystem', $flags)
    $real = $links.GetValue($null), $systems.GetValue($null)
    function Resolve-Local([string] $Path) { $type.GetMethod('Resolve', $flags).Invoke($null, @($Path)) }
    $root = $IsWindows ? 'C:\' : '/'
    function At([string] $Path) { $root + $Path.Replace('/', [IO.Path]::DirectorySeparatorChar) }
    function New-BackSession {
        $p = New-SessionPolicy; $p.Sidecar.StateSync = 'Bidirectional'; $p.Sidecar.EnvironmentBackflow = '*'; $script:work = $p.ReadWritePaths[0]
        $o = [Microsoft.PowerShell.Mxc.MxcSessionOptions]::new(); $o.Dedicated = $true; $s = $sessions.GetOrCreate($p, $o); $s.AddModule($Stateful); $s
    }
}
AfterAll { Set-Location $start }

Describe 'A path that leads off this machine' {
    BeforeAll {
        # /net is an automounter, /mnt/share a share; looking at anything on them is the fault to avoid.
        $script:looked = [Collections.Generic.List[string]]::new()
        $systems.SetValue($null, [Func[string, string]] { param($p) foreach ($k in $types.Keys) { if ($p -eq (At $k) -or $p.StartsWith((At "$k/"))) { return $types[$k] } }; 'ext4' })
        $links.SetValue($null, [Func[string, string]] { param($p) $looked.Add($p); foreach ($k in $targets.Keys) { if ($p -eq (At $k)) { return $targets[$k] } }; [NullString]::Value })
        $types = @{ 'net' = 'autofs'; 'mnt/share' = 'nfs4'; 'mnt/prog' = 'fuse.sshfs'; 'mnt/odd' = [NullString]::Value; 'mnt/c' = '9p' }
        $targets = @{ 'w/net' = (At 'net/evil/x'); 'w/server' = '\\evil\share'; 'w/slashes' = '//evil/share'; 'w/device' = '\\?\UNC\evil\share'; 'w/up' = '../mnt/share'; 'w/one' = (At 'w/two'); 'w/two' = (At 'mnt/share'); 'w/loop' = (At 'w/loop'); 'w/fine' = (At 'home/me'); 'w/back' = '../home'
            # What .NET makes of junctions to \??\Volume{...}\home and \??\UNC\evil\share: it drops the prefix.
            'w/volume' = 'Volume{01234567-89ab-cdef-0123-456789abcdef}\home'; 'w/junction' = 'UNC\evil\share' }
    }
    AfterAll { $links.SetValue($null, $real[0]); $systems.SetValue($null, $real[1]) }
    It 'is refused, and never looked at: <_>' -ForEach 'net/evil', 'mnt/share', 'mnt/share/a', 'mnt/prog/a', 'mnt/odd', 'w/net', 'w/net/a', 'w/up/a', 'w/one', 'w/loop', 'w/loop/a', 'home/../net/evil' {
        $looked.Clear(); Resolve-Local (At $_) | Should -BeNullOrEmpty
        $looked | Where-Object { $_ -match 'evil|share|prog|odd' } | Should -BeNullOrEmpty
    }
    It 'is refused behind a link to <_>' -ForEach 'server', 'slashes', 'device' {
        # Off Windows a backslash is an ordinary character, so the target is a file name there.
        if ($IsWindows -or $_ -eq 'slashes') { Resolve-Local (At "w/$_") | Should -BeNullOrEmpty } else { Resolve-Local (At "w/$_") | Should -BeLike '/w/\\*' }
    }
    It 'is told from a local one: <Path>' -ForEach @{ Path = 'home/me'; Real = 'home/me' }, @{ Path = 'w/fine/a'; Real = 'home/me/a' }, @{ Path = 'w/fine/./a/..'; Real = 'home/me' }, @{ Path = 'mnt/c/a'; Real = 'mnt/c/a' }, @{ Path = 'network'; Real = 'network' } {
        Resolve-Local (At $Path) | Should -Be (At $Real)
    }
    It 'is refused on Windows, and followed elsewhere, behind a link whose target is not fully qualified: <Link>' -ForEach @(
        @{ Link = 'volume'; Real = 'w/Volume{01234567-89ab-cdef-0123-456789abcdef}\home/a' }, @{ Link = 'junction'; Real = 'w/UNC\evil\share/a' }, @{ Link = 'back'; Real = 'home/a' }
    ) {
        $looked.Clear(); $found = Resolve-Local (At "w/$Link/a")
        if ($IsWindows) { $found | Should -BeNullOrEmpty; $looked | Should -Be (At w), (At "w/$Link") } else { $found | Should -Be "/$Real" }
    }
}

Describe 'The file system of a path' {
    It 'is known for the folders used here' { $real[1].Invoke($TestDrive) | Should -Not -BeNullOrEmpty; Resolve-Local $TestDrive | Should -Not -BeNullOrEmpty }
    It 'is that of the closest mount (Linux: from the kernel''s list)' -Skip:(-not $IsLinux) { $real[1].Invoke('/proc/self') | Should -Be proc; $real[1].Invoke('/process') | Should -Not -Be proc }
    It 'is read with its escapes' { $type.GetMethod('Unescape', $flags).Invoke($null, @('/a\040b\134c')) | Should -Be '/a b\c' }
}

# A Windows process container cannot make a link (access denied), only follow one that is there.
Describe 'A container that goes through a link, which it makes itself off Windows' {
    BeforeEach { $s = New-BackSession; $target = (New-Item -ItemType Directory (Join-Path $work target)).FullName; $link = Join-Path $work link; Set-Location $work
        if ($IsWindows) { $null = New-Item -ItemType Junction -Path $link -Value $target }
    }
    AfterEach { Set-Location $start; $systems.SetValue($null, $real[1]); $s.Dispose() }
    It 'takes the caller along when it leads to a folder of this machine' {
        $r = Invoke-Stage $s (New-Stage Set-LinkedLocation @{ Link = $link; Target = $target } Stateful)
        ($r | Where-Object Kind -eq Output).Data | Should -Be $link; "$PWD" | Should -Be $link
    }
    It 'does not when it leads to a share' {
        $systems.SetValue($null, [Func[string, string]] { param($p) if ($p.StartsWith($target)) { 'nfs4' } else { 'ext4' } })
        $r = Invoke-Stage $s (New-Stage Set-LinkedLocation @{ Link = $link; Target = $target } Stateful)
        ($r | Where-Object Kind -eq Output).Data | Should -Be $link; "$PWD" | Should -Be $work; $r.Kind | Should -Not -Contain Information
    }
}

Describe 'A variable name with terminal codes' {
    It 'is not applied and not shown' {
        $s = New-BackSession; $name = "MXC_T_`e[2K"
        try {
            $r = Invoke-Stage $s (New-Stage Set-State @{ Variables = @{ $name = 'x'; MXC_T_PLAIN = 'y' } } Stateful)
            $info = @($r | Where-Object Kind -eq Information).Data.MessageData
            $info | Should -Be 'MXC Test: $env:MXC_T_PLAIN was set.'
            [Environment]::GetEnvironmentVariable($name) | Should -BeNullOrEmpty
        } finally { $env:MXC_T_PLAIN = $null; $s.Dispose() }
    }
}
