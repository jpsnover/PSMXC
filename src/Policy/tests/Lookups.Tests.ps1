# A call may reuse what it learned about links until it returns, and never after: a link can change between calls (t/51).
BeforeAll {
    . "$PSScriptRoot/Helpers.ps1"
    Set-TestStore (New-TestRoot store)
    $script:root = New-TestRoot lookups
    $script:granted = New-Folder "$root/granted/sub"
    $script:other = New-Folder "$root/other/sub"
    $script:link = "$root/link"
    $script:linkType = $IsWindows ? 'Junction' : 'SymbolicLink'
    $script:registered = "$link/sub"
    [Microsoft.PowerShell.Mxc.MxcHostFolders]::Register('a trusted test folder', [Func[string]] { $script:registered })

    function Set-Link([string] $Target) {
        if (Test-Path -LiteralPath $link) { [IO.Directory]::Delete($link) }
        $null = New-Item -ItemType $linkType $link -Value $Target
    }
}

# A path with no other name is settled by one look (t/51); these are the shapes that must not be taken for one.
Describe 'Where the link is on a path' {
    BeforeAll {
        $tree = New-Folder "$root/shapes"
        $null = New-Folder "$tree/real/sub"
        $null = New-Folder "$tree/plain/sub"
        Set-Content "$tree/real/sub/file.txt" x
        Set-Content "$tree/plain/sub/file.txt" x
        $null = New-Item -ItemType $linkType "$tree/via" -Value "$tree/real"
        $script:shapes = New-MxcPolicy | Add-MxcFileRule -ReadOnly $tree | Add-MxcFileRule -Deny "$tree/real"
    }
    It 'follows it to the denied folder for <Name>' -ForEach @(
        @{ Name = 'a file below the link'; Path = 'via/sub/file.txt' }
        @{ Name = 'a folder below the link'; Path = 'via/sub' }
        @{ Name = 'the link itself'; Path = 'via' }
        @{ Name = 'a name not there yet below the link'; Path = 'via/sub/new' }
        @{ Name = 'two names not there yet below the link'; Path = 'via/new/deeper' }
    ) {
        $Service.IsPathGranted($shapes, "$root/shapes/$Path", $false) | Should -BeFalse
    }
    It 'finds none for <Name>' -ForEach @(
        @{ Name = 'a file'; Path = 'plain/sub/file.txt' }
        @{ Name = 'a name not there yet'; Path = 'plain/new' }
        @{ Name = 'two names not there yet'; Path = 'plain/new/deeper' }
    ) {
        $Service.IsPathGranted($shapes, "$root/shapes/$Path", $false) | Should -BeTrue
    }
}

Describe 'A link that changes between two calls' {
    BeforeEach { Set-Link "$root/granted" }
    It 'is followed afresh by IsPathGranted' {
        # The link is inside a grant, so on Linux it is there in the container and is followed.
        $p = New-MxcPolicy | Add-MxcFileRule -ReadOnly $root | Add-MxcFileRule -Deny "$root/other"
        $Service.IsPathGranted($p, "$link/sub", $false) | Should -BeTrue
        Set-Link "$root/other"
        $Service.IsPathGranted($p, "$link/sub", $false) | Should -BeFalse
    }
    It 'is followed afresh by FindWritableHostFolder' {
        $p = New-MxcPolicy | Add-MxcFileRule -ReadWrite "$root/other"
        $Service.FindWritableHostFolder($p) | Should -BeNullOrEmpty
        Set-Link "$root/other"
        $Service.FindWritableHostFolder($p).Path | Should -Be $registered
    }
    It 'is followed afresh by the checks of <Call>' -ForEach @(
        @{ Call = 'Resolve'; Run = { $Service.Resolve($args[0], $null) } }
        @{ Call = 'GetHash'; Run = { $Service.GetHash($args[0]) } }
        @{ Call = 'GetEnforcementGaps'; Run = { $Service.GetEnforcementGaps($args[0]) } }
        @{ Call = 'ToMxcJson'; Run = { $Service.ToMxcJson($args[0], $null) } }
    ) {
        # What the link changes to is a whole disk, so this one is only told to the module.
        $told = [IO.Path]::Combine($root, 'told')
        $p = New-MxcPolicy | Add-MxcFileRule -ReadOnly $told
        Invoke-WithPretendLink $told "$root/granted" { { & $Run $p } | Should -Not -Throw }
        Invoke-WithPretendLink $told ([IO.Path]::GetPathRoot($root)) { { & $Run $p } | Should -Throw '*volume root*' }
    }
    AfterAll { if (Test-Path -LiteralPath $link) { [IO.Directory]::Delete($link) } }
}
