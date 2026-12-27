# Which imported modules are together in one container (t/73, docs/design.md D3). Through Import-MxcModule, real containers.
BeforeAll {
    . "$PSScriptRoot/Helpers.ps1"
    $old = $env:XDG_CACHE_HOME, $env:XDG_CONFIG_HOME, $env:LOCALAPPDATA; $store = New-Work store
    if ($IsWindows) { $env:LOCALAPPDATA = $store } else { $env:XDG_CACHE_HOME = $env:XDG_CONFIG_HOME = $store }
    $folder = New-Work modules; $policy = New-SessionPolicy Together; $policy.ReadOnlyPaths.Add($folder); $names = 'One', 'Two', 'Strict', 'Endpoint', 'Alone'
    foreach ($n in $names) {
        $null = New-Item -ItemType Directory (Join-Path $folder "Shared$n"); Set-Content (Join-Path $folder "Shared$n" "Shared$n.psm1") "function Get-${n}Process { [CmdletBinding()] param() `$PID }; function Get-${n}Mark { [CmdletBinding()] param() `"`$global:SharedMark`" }; function Set-${n}Mark { [CmdletBinding()] param() `$global:SharedMark = '$n' }"
    }
    function Import-It([string] $Name, [hashtable] $With) { Import-MxcModule (Join-Path $folder "Shared$Name" "Shared$Name.psm1") @With -WarningAction SilentlyContinue -PassThru }
    $own = New-MxcSession $policy
    $one = Import-It One @{ MxcPolicy = $policy }; $two = Import-It Two @{ MxcPolicy = $policy }; $strict = Import-It Strict @{ MxcPolicy = $policy; LanguageMode = 'ConstrainedLanguage' }
    $endpoint = Import-It Endpoint @{ MxcPolicy = $policy; EndpointLanguageMode = 'ConstrainedLanguage' }; $alone = Import-It Alone @{ MxcSession = $own }
}
AfterAll { foreach ($n in $names) { Remove-Module "Shared$n" -Force -ErrorAction Ignore }; $own.Dispose(); $env:XDG_CACHE_HOME, $env:XDG_CONFIG_HOME, $env:LOCALAPPDATA = $old }

Describe 'Modules imported under one policy' {
    It 'share a container when their modes are the same, and only then; -MxcSession gives one its own' {
        # By the id the process has out here: in a container on Linux each server has the same.
        foreach ($n in $names) { & "Get-${n}Process" | Should -BeGreaterThan 0 }
        $id = $one.MxcSession.ProcessId; $two.MxcSession.ProcessId | Should -Be $id; $alone.MxcSession.ProcessId | Should -Be $own.ProcessId
        $all = @($id; $strict.MxcSession.ProcessId; $endpoint.MxcSession.ProcessId; $own.ProcessId); @($all | Select-Object -Unique).Count | Should -Be 4 -Because "$all"
        foreach ($i in $all) { $i | Should -BeIn (Get-MxcContainer).Id }
    }
    It 'see the state of another only in the same container' {
        Set-OneMark; Get-TwoMark | Should -Be One; Get-StrictMark | Should -BeNullOrEmpty; Get-EndpointMark | Should -BeNullOrEmpty; Get-AloneMark | Should -BeNullOrEmpty
        Set-AloneMark; Get-AloneMark | Should -Be Alone; Get-OneMark | Should -Be One
    }
}
