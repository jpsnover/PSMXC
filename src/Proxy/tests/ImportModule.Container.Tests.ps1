# Import-Module and auto-loading of modules that must be contained (design D51), with the shipped services and real
# containers. Every module notes the process its code ran in, at import and in its command.
BeforeAll {
    . $PSScriptRoot/RealTest.ps1
    $env:PSModulePath = $modules, (Join-Path $PSHOME Modules) -join [IO.Path]::PathSeparator
    $global:MxcLoadedHere = [Collections.Generic.List[string]]::new()
    # In a container the list doesn't exist; there the module only remembers its process.
    $body = 'if ($global:MxcLoadedHere) {{ }}; try {{ $global:MxcLoadedHere.Add("{0}") }} catch {{ }}; $script:loadedIn = $PID; function Get-{0}Place {{ "$script:loadedIn $PID" }}'
    function New-Placed([string] $Name, [string] $Key = '') {
        $d = New-RealModule $Name ($body -f $Name) "Get-${Name}Place" $Key
        if ($Key) { New-RealPolicy "$Name-own" | Export-MxcPolicy -Path (Join-Path $d own.json) }
        $d
    }
    $asks = 'PrivateData = @{ PSData = @{ Mxc = @{ Policy = "own.json"; Required = $true } } }'
    $null = New-Placed Plain; $null = New-Placed Asks $asks; $null = New-Placed Auto $asks; $null = New-Placed Ruled
    $null = New-RealModule NoPolicy ($body -f 'NoPolicy') Get-NoPolicyPlace 'PrivateData = @{ PSData = @{ Mxc = @{ Required = $true } } }'
    $script:policy = New-RealPolicy
    $script:blind = New-MxcPolicy -Name Blind   # grants nothing, not even PowerShell itself
    function Reset-Placed { Get-Module Plain, Asks, Auto, Ruled, NoPolicy | Remove-Module; Remove-Variable PSModuleMxcPolicy -Scope Global -ErrorAction Ignore; $MxcLoadedHere.Clear() }
    function Assert-Contained([string] $Places) {
        $a, $b = $Places.Split(' ')
        $a | Should -Match '^\d+$'
        $b | Should -Be $a -Because 'the command runs where the module was loaded'
        $session = (Get-Module Plain, Asks, Auto, Ruled).MxcSession
        $session.State | Should -Be Open
        # Process ids are the container's own on Linux, so "elsewhere" is shown by the list that only this process has.
        if ($IsWindows) { $a | Should -Not -Be $PID }
        $MxcLoadedHere | Should -BeNullOrEmpty
    }
}
AfterAll { Reset-Placed; Remove-Variable MxcLoadedHere -Scope Global; Remove-RealRoot }

Describe 'Import-Module in a real container' {
    BeforeEach { Reset-Placed }
    It 'the check itself works: an ordinary import runs here' {
        Import-Module Plain
        $MxcLoadedHere | Should -Be Plain
        Get-PlainPlace | Should -Be "$PID $PID"
    }
    It 'runs a module with -MxcPolicy only in the container' {
        Import-Module Plain -MxcPolicy $policy
        Assert-Contained (Get-PlainPlace)
    }
    It 'runs a module that asks for it only in the container' {
        Import-Module Asks
        Assert-Contained (Get-AsksPlace)
    }
    It 'runs a module that a rule matches only in the container' {
        $global:PSModuleMxcPolicy = @{ Match = @{ Name = 'Ruled' }; MxcPolicy = $policy }
        Import-Module Ruled
        Assert-Contained (Get-RuledPlace)
    }
    It 'refuses instead of loading here: <Case>' -ForEach @(@{ Case = 'no policy'; Do = { Import-Module NoPolicy } }, @{ Case = 'no policy, by its command'; Do = { Get-NoPolicyPlace } }
        @{ Case = 'the container can''t start'; Do = { Import-Module Plain -MxcPolicy $blind -WarningAction Ignore } }
        @{ Case = 'the container can''t start, by a rule and its command'; Do = { $global:PSModuleMxcPolicy = @{ MxcPolicy = $blind }; Get-PlainPlace } }) {
        { & $Do } | Should -Throw
        Get-Module Plain, NoPolicy | Should -BeNullOrEmpty
        $MxcLoadedHere | Should -BeNullOrEmpty
    }
}

Describe 'Auto-loading in a real container' {
    BeforeEach { Reset-Placed }
    It 'loads a module that asks for it contained when its command is first used' {
        Assert-Contained (Get-AutoPlace)
        (Get-Module Auto).MxcPolicy.Name | Should -Be Auto-own
    }
    It 'loads a module that a rule matches contained, and others here' {
        $global:PSModuleMxcPolicy = @{ Match = @{ Name = 'Ruled' }; MxcPolicy = $policy }
        Assert-Contained (Get-RuledPlace)
        Get-PlainPlace | Should -Be "$PID $PID"
    }
}
