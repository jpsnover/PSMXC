# Language modes and the manifest's Mxc section, in a real container. Each claim is shown beside the mode or policy that allows it.
BeforeAll {
    . $PSScriptRoot/RealTest.ps1
    $script:body = @'
$script:loadMode = "$($ExecutionContext.SessionState.LanguageMode)"
$script:loadCall = try { $null = [IO.Path]::GetTempPath(); 'ran' } catch { 'blocked' }
function Get-Mode {
    $call = try { $null = [IO.Path]::GetTempPath(); 'ran' } catch { 'blocked' }
    "load: $script:loadMode $script:loadCall", "function: $($ExecutionContext.SessionState.LanguageMode) $call"
}
function Invoke-Block { [CmdletBinding()] param([scriptblock] $Block) & $Block }
function Read-Any { [CmdletBinding()] param([string[]] $File) foreach ($f in $File) { try { Get-Content -LiteralPath $f -ErrorAction Stop } catch { 'denied' } } }
'@
    $script:folder = New-RealModule Modes $body Get-Mode, Invoke-Block, Read-Any
    $script:policy = New-RealPolicy
    function Import-Modes([hashtable] $With = @{}) { Get-Module Modes | Remove-Module; Import-MxcModule $folder -MxcPolicy $policy -PassThru -WarningAction SilentlyContinue @With }
}
AfterAll { Get-Module Modes, Declared | Remove-Module; Remove-RealRoot }

Describe 'Import-MxcModule -LanguageMode' {
    It 'ConstrainedLanguage holds load-time code and functions' {
        $null = Import-Modes @{ LanguageMode = 'ConstrainedLanguage' }
        Get-Mode | Should -Be 'load: ConstrainedLanguage blocked', 'function: ConstrainedLanguage blocked'
    }
    It 'FullLanguage, the default, holds neither' {
        $null = Import-Modes
        Get-Mode | Should -Be 'load: FullLanguage ran', 'function: FullLanguage ran'
    }
}

Describe 'Import-MxcModule -EndpointLanguageMode' {
    It 'NoLanguage, the default, refuses a script block argument' {
        foreach ($with in @{}, @{ EndpointLanguageMode = 'NoLanguage' }) {
            $null = Import-Modes $with
            (Get-RealError { Invoke-Block { 1 + 1 } }).ErrorId | Should -Be MxcScriptBlockNotAllowed
        }
    }
    It 'ConstrainedLanguage runs it constrained, in front of a FullLanguage module' {
        $null = Import-Modes @{ EndpointLanguageMode = 'ConstrainedLanguage' }
        Invoke-Block { 1 + 1 } | Should -Be 2
        Invoke-Block { $PID } | Should -Not -Be $PID
        Invoke-Block { "$($ExecutionContext.SessionState.LanguageMode)" } | Should -Be ConstrainedLanguage
        Invoke-Block { try { $null = [IO.Path]::GetTempPath(); 'ran' } catch { 'blocked' } } | Should -Be blocked
        (Get-Mode)[1] | Should -Be 'function: FullLanguage ran'
    }
}

Describe 'A module whose manifest has an Mxc section' {
    BeforeAll {
        $script:files = foreach ($n in 'callers', 'both', 'modules') { $d = New-Item -ItemType Directory (Join-Path $root "data-$n"); Set-Content (Join-Path $d f.txt) "of $n"; Join-Path $d f.txt }
        $d = $files | Split-Path
        $script:declared = New-RealModule Declared $body.Replace('Get-Mode', 'Get-DeclaredMode').Replace('Read-Any', 'Read-Declared') Get-DeclaredMode, Read-Declared "PrivateData = @{ PSData = @{ Mxc = @{ Policy = 'policy.mxc.json'; LanguageMode = 'ConstrainedLanguage'; Required = `$true } } }"
        New-RealPolicy Declared $d[1, 2] | Export-MxcPolicy (Join-Path $declared policy.mxc.json)
        $script:callers = New-RealPolicy Callers $d[0, 1]
    }
    BeforeEach { Get-Module Declared | Remove-Module }
    It 'is contained by a plain Import-MxcModule' {
        Import-MxcModule $declared -WarningAction SilentlyContinue
        Read-Declared $files | Should -Be denied, 'of both', 'of modules'
        (Get-DeclaredMode)[1] | Should -Be 'function: ConstrainedLanguage blocked'
    }
    It 'gets only what its own policy and a policy from the caller both grant' {
        Import-MxcModule $declared -MxcPolicy $callers -WarningAction SilentlyContinue
        Read-Declared $files | Should -Be denied, 'of both', denied
    }
}
