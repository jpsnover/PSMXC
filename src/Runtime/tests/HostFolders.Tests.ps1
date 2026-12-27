# docs/design.md D34: no container may be able to replace files the host trusts, whatever launches it.
BeforeAll {
    . "$PSScriptRoot/Helpers.ps1"
    $root = New-Work root
    $trusted = (New-Item -ItemType Directory (Join-Path $root above trusted) -Force).FullName
    $above = Split-Path $trusted
    $beside = (New-Item -ItemType Directory (Join-Path $root beside)).FullName
    # A delegate without script, because a session starts its container on another thread. 'a' sorts before the real folders.
    [Microsoft.PowerShell.Mxc.MxcHostFolders]::Register('a trusted test folder', [Func[string]]$trusted.ToString)
    # One whose path a test can change, as a user can with a setting.
    $setting = [Text.StringBuilder]::new($trusted); [Microsoft.PowerShell.Mxc.MxcHostFolders]::Register('a trusted test setting', [Func[string]]$setting.ToString)
    function New-Case([hashtable] $Rules) {
        $p = New-SessionPolicy Exposed
        foreach ($k in $Rules.Keys) { foreach ($path in $Rules[$k]) { $p.$k.Add($path) } }
        $p
    }
}

Describe 'A policy that exposes a folder the host trusts' {
    It 'is refused when the folder is <Name> (AllowUnenforced: <Allow>)' -ForEach @(
        foreach ($allow in $false, $true) {
            @{ Allow = $allow; Name = 'granted'; Rules = { @{ ReadWritePaths = $trusted } } }
            @{ Allow = $allow; Name = 'below a grant'; Rules = { @{ ReadWritePaths = $above } } }
            @{ Allow = $allow; Name = 'below a grant and denied'; Rules = { @{ ReadWritePaths = $above; DeniedPaths = $trusted } } }
        }
    ) {
        $policy = New-Case (& $Rules)
        $e = Get-MxcError { $launcher.Start((New-ServerRequest $policy $policy.ReadWritePaths[0] @{ AllowUnenforced = $Allow })).Dispose() }
        $e.ErrorId | Should -Be 'MxcHostFolderWritable'
        $e.Field | Should -Be 'filesystem.readwritePaths'
        [object]::ReferenceEquals($e.Policy, $policy) | Should -BeTrue
        $e.Message | Should -BeLike "*a trusted test folder ('$trusted')*Grant a narrower folder*"
    }
    It 'gets no session either (AllowUnenforced: <_>)' -ForEach $false, $true {
        $o = [Microsoft.PowerShell.Mxc.MxcSessionOptions]::new(); $o.Dedicated = $true; $o.AllowUnenforced = $_
        $s = $sessions.GetOrCreate((New-Case @{ ReadWritePaths = $above }), $o)
        try {
            $s.AddModule($Gadgets)
            $e = Get-MxcError { Read-All (Start-Stage $s (New-Stage Get-Gadget)) }
            $ids = for (; $e; $e = $e.InnerException) { $e.ErrorId }
            $ids | Should -Contain 'MxcHostFolderWritable'
            $s.ProcessId | Should -BeNullOrEmpty
        } finally { $s.Dispose() }
    }
}

# Whoever can write to these decides what the next PowerShell runs outside any container. If one of these were not refused, a
# container that does nothing would start.
Describe 'A policy that exposes <Folder>' -ForEach @(
    @{ Folder = "this module's own folder"; Path = Split-Path $env:MXC_TEST_MODULE }
    @{ Folder = "PowerShell's own folder"; Path = $PSHOME }
) {
    It 'is refused by a launch and by Set-MxcWarmPool for a grant on <Name>' -ForEach @(
        @{ Name = 'it'; Grant = { $Path } }, @{ Name = 'the folder above it'; Grant = { Split-Path $Path } }
        @{ Name = 'a link to it'; Grant = { $l = Join-Path $root "link-$([guid]::NewGuid().ToString('n'))"; $null = New-Item -ItemType ($IsWindows ? 'Junction' : 'SymbolicLink') -Path $l -Value $Path; $l } }
    ) {
        $granted = & $Grant; $policy = New-Case @{ ReadWritePaths = $granted }
        # Read-only on the same folder would win, and rightly nothing would be refused.
        if ($Path -eq $PSHOME) { $null = $policy.ReadOnlyPaths.Remove($PSHOME) }
        $work = $policy.ReadWritePaths[0]
        $e = Get-MxcError { $launcher.Start((New-ScriptRequest $policy $work 'exit' 60000 @{ AllowUnenforced = $true })).Dispose() }
        $e.ErrorId | Should -Be MxcHostFolderWritable; $e.Field | Should -Be filesystem.readwritePaths; $e.Message | Should -BeLike "*$Folder ('$Path')*"
        { Set-MxcWarmPool $policy 1 -AllowUnenforced } | Should -Throw -ErrorId 'MxcHostFolderWritable,*'; Get-MxcContainer Exposed | Should -BeNullOrEmpty
    }
    It 'only to read starts a container' {
        $policy = New-Case @{ ReadOnlyPaths = $Path }; $p = $launcher.Start((New-ScriptRequest $policy $policy.ReadWritePaths[0] 'exit 3')); try { $p.WaitForExitAsync().Result | Should -Be 3 } finally { $p.Dispose() }
    }
}

Describe 'A policy that exposes the PowerShell that containers start, set with MXC_PWSH_PATH' {
    BeforeAll {
        $file = $IsWindows ? 'pwsh.exe' : 'pwsh'; $before = $env:MXC_PWSH_PATH
        $other = (New-Item -ItemType Directory (Join-Path $root "other-$([guid]::NewGuid().ToString('n'))" bin)).FullName; $null = New-Item (Join-Path $other $file)
        function Get-Refusal([string] $Granted) { $policy = New-Case @{ ReadWritePaths = $Granted }; Get-MxcError { $launcher.Start((New-ScriptRequest $policy $policy.ReadWritePaths[0] 'exit')).Dispose() } }
    }
    AfterAll { $env:MXC_PWSH_PATH = $before }
    It 'is refused for a grant on <Name>' -ForEach @{ Name = 'its folder'; Up = 0 }, @{ Name = 'the folder above that'; Up = 1 } {
        $env:MXC_PWSH_PATH = $other; $granted = $Up ? (Split-Path $other) : $other
        $e = Get-Refusal $granted; $e.ErrorId | Should -Be MxcHostFolderWritable; $e.Message | Should -BeLike "*the PowerShell that containers start ('$other')*"
        { Set-MxcWarmPool (New-Case @{ ReadWritePaths = $granted }) 1 -AllowUnenforced } | Should -Throw -ErrorId 'MxcHostFolderWritable,*'
    }
    It 'is refused for the folder a linked one is in, and for the one it leads to (Windows: making a link to a file takes administrator rights)' -Skip:$IsWindows {
        $links = New-Work links; $null = New-Item -ItemType SymbolicLink -Path (Join-Path $links pwsh) -Value (Join-Path $other pwsh); $env:MXC_PWSH_PATH = Join-Path $links pwsh
        (Get-Refusal $links).ErrorId | Should -Be MxcHostFolderWritable; (Get-Refusal $other).Message | Should -BeLike "*is linked to ('$other')*"
    }
    It 'does not hinder other launches when it names nothing' {
        $env:MXC_PWSH_PATH = Join-Path $root nothing; $policy = New-Case @{}; $p = $launcher.Start((New-ScriptRequest $policy $policy.ReadWritePaths[0] 'exit 3')); try { $p.WaitForExitAsync().Result | Should -Be 3 } finally { $p.Dispose() }
    }
}

Describe 'A trusted folder that cannot be checked' {
    # No grant is to blame here, so the message must point to the setting.
    It 'refuses every launch and says to change the setting, when it is written as <_>' -ForEach @('folder/below'; if ($IsWindows) { '\\?\{0}', '\\.\{0}', '//?/{0}', '\\localhost\C$\folder' }) {
        $path = $_ -f $trusted; $null = $setting.Clear().Append($path)
        try { $e = Get-MxcError { $policy = New-Case @{}; $launcher.Start((New-ScriptRequest $policy $policy.ReadWritePaths[0] 'exit' 60000 @{ AllowUnenforced = $true })).Dispose() } } finally { $null = $setting.Clear().Append($trusted) }
        $e.ErrorId | Should -Be MxcHostFolderWritable; $e.Field | Should -Be filesystem.readwritePaths
        $e.Message.Contains("a trusted test setting ('$path')") | Should -BeTrue; $e.Message | Should -BeLike '*not fully qualified*device prefix*share of this computer*change the setting*plain local path.'
    }
}

Describe 'A policy that does not' {
    It 'starts a container with <Name>' -ForEach @(
        @{ Name = 'a grant beside the folder'; Rules = { @{ ReadWritePaths = $beside } } }
        @{ Name = 'the folder read-only'; Rules = { @{ ReadOnlyPaths = $trusted } } }
        @{ Name = 'the folder denied'; Rules = { @{ DeniedPaths = $trusted } } }
    ) {
        $policy = New-Case (& $Rules); $work = $policy.ReadWritePaths[0]
        $p = $launcher.Start((New-ScriptRequest $policy $work '"started"; exit 3'))
        try {
            [IO.StreamReader]::new($p.StandardOutput).ReadToEnd().Trim() | Should -Be 'started'
            $p.WaitForExitAsync().Result | Should -Be 3
        } finally { $p.Dispose() }
    }
}
