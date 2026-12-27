# docs/design.md D41: MXC follows the links it finds at each launch, so a rule through a link that a container could
# have left is refused, and a read-write grant that only repeats a wider one is not sent.
BeforeAll {
    . "$PSScriptRoot/Helpers.ps1"
    Set-TestStore (New-TestRoot store)
    $script:root = New-TestRoot link-rules
    $script:linkType = $IsWindows ? 'Junction' : 'SymbolicLink'
    foreach ($d in 'work/a/b', 'work/a/c', 'work/ro', 'work/other', 'outside', 'private/b') { $null = New-Folder "$root/$d" }
    function New-Link([string] $Path, [string] $Target) { $null = New-Item -ItemType $linkType "$root/$Path" -Value "$root/$Target" }
    New-Link 'work/planted' private          # in a writable folder
    New-Link 'work/ro/planted' private       # below a read-only rule in it: the folder above can still be swapped
    New-Link 'outside/shortcut' private      # in no writable folder
    New-Link 'outside/into' work             # leads into one, and is not in one

    function New-Rules([hashtable] $Rules) {
        $splat = @{}
        foreach ($k in $Rules.Keys) { $splat[$k] = @($Rules[$k] | ForEach-Object { "$root/$_" }) }
        New-MxcPolicy linked | Add-MxcFileRule @splat
    }
    function Get-Sent([hashtable] $Rules) {
        $sent = ($Service.ToMxcJson((New-Rules $Rules), $null) | ConvertFrom-Json).filesystem.readwritePaths
        @($sent | ForEach-Object { [IO.Path]::GetRelativePath($root, $_).Replace('\', '/') })
    }
}

Describe 'A rule through a link in a writable folder' {
    It 'refuses the launch: <Name>' -ForEach @(
        @{ Name = 'a read-only rule that is the link'; Rules = @{ ReadWrite = 'work'; ReadOnly = 'work/planted' }; Field = 'readonlyPaths' }
        @{ Name = 'a read-write grant below the link'; Rules = @{ ReadWrite = 'work', 'work/planted/b' }; Field = 'readwritePaths' }
        @{ Name = 'a deny below the link'; Rules = @{ ReadWrite = 'work'; Deny = 'work/planted/b' }; Field = 'deniedPaths' }
        @{ Name = 'a link below a read-only rule'; Rules = @{ ReadWrite = 'work'; ReadOnly = 'work/ro', 'work/ro/planted' }; Field = 'readonlyPaths' }
        @{ Name = 'a link reached through another'; Rules = @{ ReadWrite = 'work'; ReadOnly = 'outside/into/planted' }; Field = 'readonlyPaths' }
        @{ Name = 'a grant of the link alone, beside its folder'; Rules = @{ ReadWrite = 'work/planted', 'work' }; Field = 'readwritePaths' }
    ) {
        $policy = New-Rules $Rules
        Assert-Refused { $Service.ToMxcJson($policy, $null) } MxcRuleThroughWritableLink "filesystem.$Field"
    }
    It 'names the rule and the link, and has the policy as its target' {
        $policy = New-Rules @{ ReadWrite = 'work'; ReadOnly = 'work/planted/b' }
        $e = try { $Service.ToMxcJson($policy, $null) } catch { $_.Exception.InnerException }
        $e.Message | Should -BeLike "*linked*planted?b*link '*planted'*real path*"
        $e.Policy | Should -Be $policy
    }
    It 'makes Test-MxcPolicy report the policy invalid' {
        $result = New-Rules @{ ReadWrite = 'work'; ReadOnly = 'work/planted' } | Test-MxcPolicy -WarningAction Ignore
        $result.IsValid | Should -BeFalse
        $result.ErrorField | Should -Be 'filesystem.readonlyPaths'
    }
    It 'leaves a rule alone through <Name>' -ForEach @(
        @{ Name = 'a link in no writable folder'; Rules = @{ ReadWrite = 'work'; ReadOnly = 'outside/shortcut' } }
        @{ Name = 'a link into a writable folder, with none below'; Rules = @{ ReadWrite = 'work'; ReadOnly = 'outside/into/a' } }
        @{ Name = 'a link in a folder that is only read'; Rules = @{ ReadOnly = 'work', 'work/planted' } }
        @{ Name = 'a link that is the writable folder'; Rules = @{ ReadWrite = 'outside/shortcut' } }
        @{ Name = 'no link'; Rules = @{ ReadWrite = 'work'; ReadOnly = 'work/a/b'; Deny = 'work/a/c' } }
    ) {
        { $Service.ToMxcJson((New-Rules $Rules), $null) } | Should -Not -Throw
    }
}

Describe 'A read-write grant inside another' {
    It 'is not sent: <Name>' -ForEach @(
        @{ Name = 'directly inside'; Rules = @{ ReadWrite = 'work', 'work/a' }; Sent = @('work') }
        @{ Name = 'two, one inside the other'; Rules = @{ ReadWrite = 'work/a/b', 'work/a', 'work' }; Sent = @('work') }
        @{ Name = 'beside a rule elsewhere'; Rules = @{ ReadWrite = 'work', 'work/a'; ReadOnly = 'work/other' }; Sent = @('work') }
        @{ Name = 'with a rule below it'; Rules = @{ ReadWrite = 'work', 'work/a'; Deny = 'work/a/b' }; Sent = @('work') }
    ) {
        Get-Sent $Rules | Should -Be $Sent
    }
    It 'is sent when <Name>' -ForEach @(
        @{ Name = 'a read-only rule lies between'; Rules = @{ ReadWrite = 'work', 'work/a/b'; ReadOnly = 'work/a' }; Sent = 'work', 'work/a/b' }
        @{ Name = 'a deny lies between'; Rules = @{ ReadWrite = 'work', 'work/a/b'; Deny = 'work/a' }; Sent = 'work', 'work/a/b' }
        @{ Name = 'the wider folder is read-only too'; Rules = @{ ReadWrite = 'work', 'work/a'; ReadOnly = 'work' }; Sent = 'work', 'work/a' }
        @{ Name = 'it is beside, not inside'; Rules = @{ ReadWrite = 'work/a', 'work/other' }; Sent = 'work/a', 'work/other' }
        @{ Name = 'a link of its own leads to it'; Rules = @{ ReadWrite = 'work', 'outside/into/a' }; Sent = 'work', 'outside/into/a' }
    ) {
        Get-Sent $Rules | Should -Be $Sent
    }
    It 'is still part of the policy, and of its hash' {
        $with = New-Rules @{ ReadWrite = 'work', 'work/a' }
        $Service.GetHash($with) | Should -Not -Be $Service.GetHash((New-Rules @{ ReadWrite = 'work' }))
        $null = $Service.ToMxcJson($with, $null)
        $with.ReadWritePaths.Count | Should -Be 2
    }
    It 'can still be written in a real container' {
        . "$PSScriptRoot/ContainerHelpers.ps1"
        Register-TestLauncher (Join-Path $PSHOME ($IsWindows ? 'pwsh.exe' : 'pwsh'))
        $script:work = "$root/work"
        $policy = New-MxcPolicy -ForPowerShell | Add-MxcFileRule -ReadWrite "$root/work", "$root/work/a/b"
        Invoke-Contained $policy "Set-Content '$root/work/a/b/made.txt' inside; 'DONE'" | Should -Match 'DONE'
        Get-Content "$root/work/a/b/made.txt" | Should -Be inside
    }
}
