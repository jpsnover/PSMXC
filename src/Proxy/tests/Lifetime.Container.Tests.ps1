# When a module's container starts and ends, and what shares it, with real processes.
BeforeAll {
    . $PSScriptRoot/RealTest.ps1
    # Upper calls Lower. Both say which process they run in.
    $script:lower = New-RealModule Lower "`$script:calls = 0`nfunction Get-Lower { [CmdletBinding()] param() `$script:calls++; [pscustomobject]@{ Process = `$PID; Calls = `$script:calls } }" Get-Lower
    $script:upper = New-RealModule Upper "function Get-Upper { [CmdletBinding()] param() `$l = Get-Lower; [pscustomobject]@{ Process = `$PID; Lower = `$l.Process; Calls = `$l.Calls } }" Get-Upper "RequiredModules = 'Lower'"
    $env:PSModulePath = $modules + [IO.Path]::PathSeparator + $env:PSModulePath
    $script:policy = New-RealPolicy
    function Import-Real([string] $Folder, [hashtable] $With = @{}) { Import-MxcModule $Folder -MxcPolicy $policy -PassThru -WarningAction SilentlyContinue @With }
}
AfterAll { Set-MxcWarmPool $policy 0; Get-Module Upper, Lower | Remove-Module; Remove-RealRoot }

Describe 'The start of a container' {
    BeforeAll { $null = Import-Real $lower }   # fills the cache
    BeforeEach { Get-Module Lower | Remove-Module }
    It 'waits for the first call with -MxcStart Lazy, the default' {
        foreach ($with in @{}, @{ MxcStart = 'Lazy' }) {
            Get-Module Lower | Remove-Module
            $s = (Import-Real $lower $with).MxcSession
            Start-Sleep -Milliseconds 500
            $s.State | Should -Be NotStarted
            (Get-Lower).Calls | Should -Be 1
            $s.State | Should -Be Open
        }
    }
    It 'begins at import, without a call, with -MxcStart Eager' {
        $s = (Import-Real $lower @{ MxcStart = 'Eager' }).MxcSession
        Wait-MxcTestUntil { $s.State -eq 'Open' } -TimeoutSeconds 40 | Should -BeTrue
        Test-RealProcess $s.ProcessId | Should -BeTrue
    }
    It 'is taken from the pool with -MxcStart Warm' {
        Set-MxcWarmPool $policy 1
        Wait-MxcTestUntil { @(Get-MxcContainer | Where-Object Kind -EQ Warm).Count -eq 1 } -TimeoutSeconds 40 | Should -BeTrue
        $warm = (Get-MxcContainer | Where-Object Kind -EQ Warm).Id
        $s = (Import-Real $lower @{ MxcStart = 'Warm' }).MxcSession
        (Get-Lower).Calls | Should -Be 1
        $s.ProcessId | Should -Be $warm
        Set-MxcWarmPool $policy 0
    }
}

Describe 'Remove-Module' {
    It 'removes the proxy, and ends the container with the last module that uses it' {
        Get-Module Upper, Lower | Remove-Module
        $s = (Import-Real $lower).MxcSession
        [object]::ReferenceEquals((Import-Real $upper).MxcSession, $s) | Should -BeTrue
        $null = Get-Lower; $id = $s.ProcessId
        Remove-Module Lower
        Get-Module Lower | Should -BeNullOrEmpty
        Test-Path function:Get-Lower | Should -BeFalse   # not Get-Command, which would load the module itself from PSModulePath
        Test-RealProcess $id | Should -BeTrue
        (Get-Upper).Process | Should -Not -Be $PID
        $s.ProcessId | Should -Be $id
        Remove-Module Upper
        Wait-MxcTestUntil { -not (Test-RealProcess $id) } | Should -BeTrue
        @($service.Sessions) | Should -Not -Contain $s
    }
}

Describe 'A module with RequiredModules' {
    BeforeEach { Get-Module Upper, Lower | Remove-Module }
    It 'calls the required module inside its own container' {
        $null = Import-Real $upper
        Get-Module Lower | Should -BeNullOrEmpty
        $r = Get-Upper
        $r.Lower | Should -Be $r.Process
        $r.Process | Should -Not -Be $PID
    }
    It 'shares the required module''s state when both are imported under one policy' {
        $null = Import-Real $lower; $null = Import-Real $upper
        $a = Get-Lower; $b = Get-Upper
        $b.Lower | Should -Be $a.Process
        $b.Calls | Should -Be ($a.Calls + 1)
    }
}

Describe 'New-MxcProxyModule for a package' {
    It 'builds the MxcProxy folder, and the next import starts no container' {
        Get-Module Upper, Lower | Remove-Module   # their session would be shared
        $f = New-RealModule Packed 'function Get-Packed { [CmdletBinding()] param([int] $Number) "$Number $PID" }' Get-Packed
        $null = New-MxcProxyModule $f -OutputPath (Join-Path $f MxcProxy) -MxcPolicy $policy -WarningAction SilentlyContinue
        Join-Path $f MxcProxy metadata.json | Should -Exist
        Get-MxcProxyCache Packed | Should -BeNullOrEmpty
        $s = (Import-Real $f).MxcSession
        try {
            $s.State | Should -Be NotStarted
            (Get-Command Get-Packed).Parameters.Number.ParameterType | Should -Be ([int])
            Get-Packed 5 | Should -Match '^5 \d+$'
            Get-Packed 5 | Should -Not -Be "5 $PID"
        }
        finally { Remove-Module Packed }
    }
}
