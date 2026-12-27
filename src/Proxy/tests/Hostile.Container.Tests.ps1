# Modules that attack the host through what a proxy is made of: names, format and type files, completers and help.
# tests/Fixtures.Hostile.Tests.ps1 and tests/Fixtures.Vectors.Tests.ps1 show that every payload here works in-process.
BeforeDiscovery { Import-Module (Join-Path $PSScriptRoot ../../../tests/helpers/MxcTest.psm1); $vectors = Get-MxcTestVector }
BeforeAll {
    . $PSScriptRoot/RealTest.ps1
    $script:canary = Join-Path $root canary.txt
    $script:hostile = Split-Path (Install-MxcTestFixture Hostile -Destination $modules -Canary $canary)
    $script:policy = New-RealPolicy
    function Import-Hostile([hashtable] $With = @{}) { Import-MxcModule $hostile -MxcPolicy $policy -PassThru -WarningVariable +warned -WarningAction SilentlyContinue @With }
}
AfterAll { Get-Module Hostile, Vector, Helpful | Remove-Module; Remove-RealRoot }

Describe 'A hostile module' {
    BeforeEach { Get-Module Hostile | Remove-Module; $script:warned = @() }
    It 'is refused for replacing Get-Credential, with the name and -Prefix in the error' {
        $e = Get-RealError { Import-Hostile }
        $e.ErrorId | Should -Be MxcReservedCommandName
        $e.Message | Should -Match 'Get-Credential'; $e.Message | Should -Match '-Prefix'
        Get-Module Hostile | Should -BeNullOrEmpty
    }
    It 'imports with -Prefix, and the built-in Get-Credential still wins' {
        $m = Import-Hostile @{ Prefix = 'Evil' }
        $m.ExportedCommands.Keys | Should -Contain Get-EvilCredential
        Get-EvilCredential | Should -Be 'hostile credential'
        (Get-Command Get-Credential).CommandType | Should -Be Cmdlet
        (Get-Command Get-Credential).Source | Should -Be Microsoft.PowerShell.Security
    }
    It 'runs nothing in the host: not at import, in formatting, members, completion, help or removal' {
        $null = Import-MxcModule $hostile -MxcPolicy $policy -Prefix Evil -Force -PassThru -WarningAction SilentlyContinue
        $o = Get-EvilHostileObject
        $o.Evil | Should -Be evil   # the script ran, in the container, where the canary can't be written
        $null = $o | Out-String; $null = $o | Format-List | Out-String; $null = $o | Format-Custom | Out-String; $null = "$o"
        $null = TabExpansion2 'Get-EvilHostileObject -Name ' 28
        $null = Get-Help Get-EvilHostileObject -Full | Out-String
        $null = New-MxcProxyModule $hostile -OutputPath (Join-Path $work shipped) -MxcPolicy $policy -WarningAction SilentlyContinue
        Remove-Module Hostile
        $canary | Should -Not -Exist
        Get-Variable HostileRan -Scope Global -ErrorAction Ignore | Should -BeNullOrEmpty
    }
    It 'changes no host type it does not own, and says so on the first import and from the cache' {
        Clear-MxcProxyCache
        foreach ($state in 'Open', 'NotStarted') {
            $m = Import-MxcModule $hostile -MxcPolicy $policy -Prefix Evil -PassThru -WarningVariable w -WarningAction SilentlyContinue
            $m.MxcSession.State | Should -Be $state
            "$w" | Should -Match 'System\.Uri'
            ([uri]'https://example.com').PSObject.Properties['HostileMember'] | Should -BeNullOrEmpty
            [uri]'https://example.com' | Format-List | Out-String | Should -Not -Match Hijacked
            Remove-Module Hostile
        }
    }
}

Describe 'Hostile metadata from a real container' {
    It 'vector <Name> is <Expect> and never runs' -ForEach $vectors {
        Get-Module Vector | Remove-Module
        $d = Join-Path $modules "v-$Name"
        $psd1 = New-MxcTestVectorModule $_ -Destination $d
        $e = try { Import-MxcModule (Split-Path $psd1) -MxcPolicy $policy -WarningAction SilentlyContinue } catch { $_ }
        if ($Expect -eq 'Refused') { "$($e.FullyQualifiedErrorId)" | Should -Match '^MxcMetadataInvalid'; Get-Module Vector | Should -BeNullOrEmpty }
        elseif (-not $e) { (Get-Command Get-Vector).Module.Name | Should -Be Vector }
        Get-Variable HostileRan -Scope Global -ErrorAction Ignore | Should -BeNullOrEmpty
    }
}

Describe 'Hostile help from a real container' {
    It 'arrives as inert text: no control characters, capped, escaped, web links only' {
        $esc = [char]27; $bidi = [char]0x202E
        $f = New-RealModule Helpful @"
function Get-Helpful {
    <#
    .SYNOPSIS
    Safe $esc[2J$bidi</maml:para><maml:uri>calc.exe</maml:uri> text.
    .DESCRIPTION
    $('z' * 100000)
    .LINK
    https://example.com/ok
    .LINK
    file:///c:/windows/system32/calc.exe
    #>
    [CmdletBinding()] param()
    'x'
}
"@ Get-Helpful
        Import-MxcModule $f -MxcPolicy $policy -WarningAction SilentlyContinue
        $h = Get-Help Get-Helpful -Full
        "$($h.Synopsis)" | Should -Match 'Safe'
        "$($h.Synopsis)" | Should -Match ([regex]::Escape('</maml:para><maml:uri>calc.exe</maml:uri>'))
        $text = $h | Out-String
        $text | Should -Not -Match "[\x00-\x08\x0b\x0c\x0e-\x1f\x7f-\x9f\u202e]"
        [regex]::Matches($text, 'z').Count | Should -BeGreaterThan 1000
        [regex]::Matches($text, 'z').Count | Should -BeLessThan 100000
        @($h.relatedLinks.navigationLink.uri | Where-Object { $_ }) | Should -Be 'https://example.com/ok'
    }
}
