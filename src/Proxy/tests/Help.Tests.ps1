BeforeAll {
    . $PSScriptRoot/ProxyTest.ps1
    function Build-Help([string] $Folder, [string] $Json) { [Microsoft.PowerShell.Mxc.ProxyGeneration.HelpFiles]::Build($Folder, [Microsoft.PowerShell.Mxc.ProxyGeneration.ProxyMetadata]::Parse($Json)) }
    function Maml([string] $Command, [string] $Synopsis, [string] $Uri = 'https://example.com/help') {
        @"
<?xml version="1.0" encoding="utf-8"?><helpItems schema="maml" xmlns="http://msh"><command:command xmlns:maml="http://schemas.microsoft.com/maml/2004/10" xmlns:command="http://schemas.microsoft.com/maml/dev/command/2004/10" xmlns:dev="http://schemas.microsoft.com/maml/dev/2004/10">
<command:details><command:name>$Command</command:name><maml:description><maml:para>$Synopsis</maml:para></maml:description></command:details>
<maml:relatedLinks><maml:navigationLink><maml:linkText>Online</maml:linkText><maml:uri>$Uri</maml:uri></maml:navigationLink></maml:relatedLinks></command:command></helpItems>
"@
    }
    # Shows help from a proxy folder the way a user would see it.
    function Show-Help($Help, [string] $Json, [scriptblock] $Script) {
        $dir = Join-Path $TestRoot "h$([guid]::NewGuid().ToString('n').Substring(0, 6))"; $null = New-Item -ItemType Directory $dir
        $m = [Microsoft.PowerShell.Mxc.ProxyGeneration.ProxyMetadata]::Parse($Json)
        Set-Content (Join-Path $dir Widgets.proxy.psm1) ([Microsoft.PowerShell.Mxc.ProxyGeneration.ProxyGenerator]::GenerateScript($m, $Help.Commands))
        Set-Content (Join-Path $dir Widgets.psd1) ([Microsoft.PowerShell.Mxc.ProxyGeneration.ProxyGenerator]::GenerateManifest($m, $false, $false))
        foreach ($f in $Help.Files.Keys) { $p = Join-Path $dir $f; $null = New-Item -ItemType Directory (Split-Path $p) -Force; Set-Content $p $Help.Files[$f] }
        Import-Module (Join-Path $dir Widgets.psd1) -Force
        try { & $Script } finally { Remove-Module Widgets }
    }
}
AfterAll { Remove-TestRoot }

Describe 'Help from MAML' {
    It 'is found through the proxy, for its own commands only' {
        $folder = New-TestModule -Files @{ 'en-US/Widgets-help.xml' = Maml Get-Widget 'Gets a widget.'; 'en-US/Other.dll-Help.xml' = Maml Get-ChildItem 'Hijacked.' }
        $json = New-Metadata
        $h = Build-Help $folder $json
        @($h.Commands) | Should -Be 'Get-Widget'
        ($h.Files.Values -join '') | Should -Not -Match Hijacked
        Show-Help $h $json { (Get-Help Get-Widget).Synopsis } | Should -Be 'Gets a widget.'
    }
    It 'keeps http and https links only: <Uri>' -ForEach @(
        @{ Uri = 'https://example.com/a'; Kept = $true }, @{ Uri = 'http://example.com/a'; Kept = $true }, @{ Uri = 'file:///c:/windows/system32/calc.exe'; Kept = $false }
        @{ Uri = 'calc.exe'; Kept = $false }, @{ Uri = 'ms-settings:x'; Kept = $false }, @{ Uri = 'javascript:alert(1)'; Kept = $false }, @{ Uri = '\\evil\share\x.exe'; Kept = $false }
    ) {
        $h = Build-Help (New-TestModule -Files @{ 'en-US/Widgets-help.xml' = Maml Get-Widget s $Uri }) (New-Metadata)
        ($h.Files.Values -join '').Contains($Uri) | Should -Be $Kept
    }
    It 'removes terminal escapes and caps text' {
        $h = Build-Help (New-TestModule -Files @{ 'en-US/Widgets-help.xml' = Maml Get-Widget ("a&#x9b;31mb&#x202e;c" + 'z' * 100000) }) (New-Metadata)
        $text = $h.Files.Values -join ''
        $text | Should -Match 'a31mbcz'
        $text | Should -Not -Match "[\x80-\x9f\u202e]"
        $text.Length | Should -BeLessThan 70000
    }
    It 'skips a file with a DTD and says so' {
        $h = Build-Help (New-TestModule -Files @{ 'en-US/Widgets-help.xml' = '<!DOCTYPE x [<!ENTITY a "b">]><helpItems/>' }) (New-Metadata)
        $h.Commands.Count | Should -Be 0
        $h.Dropped.Count | Should -Be 1
    }
    It 'copies about topics as cleaned text and ignores other files' {
        $h = Build-Help (New-TestModule -Files @{ 'en-US/about_Widgets.help.txt' = "topic $([char]27)[31mred"; 'en-US/evil.ps1' = 'calc'; 'scripts/about_x.help.txt' = 'x' }) (New-Metadata)
        @($h.Files.Keys).Count | Should -Be 1
        $h.Files.Values | Should -Match '^topic \[31mred'
    }
}

Describe 'Comment-based help from metadata' {
    BeforeAll {
        $doc = New-Metadata | ConvertFrom-Json -AsHashtable
        $doc.commands[0].help = @{
            synopsis = 'Gets <one> & more.'; description = "First.`n`nSecond."; notes = "Note $([char]27)[2Jx"
            parameters = @(@{ name = 'Name'; description = 'Which widget.' }); examples = @(@{ title = ''; code = 'Get-Widget gear'; remarks = 'Shows the gear.' })
            links = @('https://example.com/w', 'file:///etc/passwd', 'Set-Widget')
        }
        $script:json = $doc | ConvertTo-Json -Depth 12
        $script:h = Build-Help (New-TestModule) $json
    }
    It 'shows synopsis, parameters and examples' {
        $r = Show-Help $h $json { $x = Get-Help Get-Widget -Full; $x.Synopsis; ($x.parameters.parameter | Where-Object name -eq Name).description.Text; $x.examples.example[0].code; ($x | Out-String) }
        $r[0].Trim() | Should -Be 'Gets <one> & more.'
        $r[1].Trim() | Should -Be 'Which widget.'
        $r[2] | Should -Be 'Get-Widget gear'
        $r[3] | Should -Match 'Second\.'
    }
    It 'names types, output types and ShouldProcess parameters as PowerShell does' {
        $doc = $json | ConvertFrom-Json -AsHashtable
        $doc.commands[0].parameters += (New-Parameter Kind 'Widgets.Kind' @{ enumNames = @('Big', 'Small') }), (New-Parameter Raw 'Widgets.Part[]'), (New-Parameter Odd "a`e[31m"), (New-Parameter Many 'Widgets.Bag`1[[Widgets.Part, Widgets]]'), (New-Parameter Count 'System.Nullable`1[System.Int32]'), (New-Parameter Quick 'System.Management.Automation.SwitchParameter')
        $j = $doc | ConvertTo-Json -Depth 12
        $text = Show-Help (Build-Help (New-TestModule) $j) $j { Get-Help Get-Widget -Full | Out-String -Width 400 }
        $text | Should -Match '\[-Kind \{Big \| Small\}\]'
        $text | Should -Match '-Raw <Part\[\]>'; $text | Should -Match '-Odd <Object>'; $text | Should -Match '-Many <Bag>'; $text | Should -Match '-Count <Nullable\[Int32\]>'; $text | Should -Match '-Quick \[<SwitchParameter>\]'
        $text | Should -Match '-Confirm \[<SwitchParameter>\]'
        $text | Should -Match 'OUTPUTS\s+Widgets\.Widget'
        $text | Should -Match 'PS > Get-Widget gear'
    }
    It 'shows defaults and wildcard support, cleaned, and keeps defaults out of the script' {
        $doc = $json | ConvertFrom-Json -AsHashtable
        $doc.commands[0].parameters += (New-Parameter Count 'System.Int32'), (New-Parameter Flag 'System.Boolean'), (New-Parameter Day 'System.DateTime')
        $doc.commands[0].help.parameters = @{ name = 'Name'; defaultValue = "de`e[2J`u{202e}fault </dev:defaultValue><x/>`nsecond"; supportsWildcards = $true }, @{ name = 'Path'; defaultValue = 'z' * 100000 }
        $j = $doc | ConvertTo-Json -Depth 12
        $built = Build-Help (New-TestModule) $j
        $p = Show-Help $built $j { Get-Help Get-Widget -Parameter * }
        $of = { param($n) $p | Where-Object name -eq $n }
        (& $of Name).defaultValue | Should -BeExactly "de[2Jfault </dev:defaultValue><x/>`nsecond"
        (& $of Name).globbing, (& $of Path).globbing | Should -Be 'true', 'false'
        (& $of Path).defaultValue.Length | Should -BeLessThan 70000
        (& $of Count).defaultValue, (& $of Flag).defaultValue, "$((& $of Day).defaultValue)" | Should -Be '0', 'False', ''
        [Microsoft.PowerShell.Mxc.ProxyGeneration.ProxyGenerator]::GenerateScript([Microsoft.PowerShell.Mxc.ProxyGeneration.ProxyMetadata]::Parse($j), $built.Commands) | Should -Not -Match 'fault <|second|zzz'
    }
    It 'refuses <Field> of the wrong type' -ForEach @{ Field = 'defaultValue'; Value = 5 }, @{ Field = 'supportsWildcards'; Value = 'true' } {
        $doc = $json | ConvertFrom-Json -AsHashtable; $doc.commands[0].help.parameters[0][$Field] = $Value
        $e = try { [Microsoft.PowerShell.Mxc.ProxyGeneration.ProxyMetadata]::Parse(($doc | ConvertTo-Json -Depth 12)) } catch { $_.Exception.InnerException }
        $e.ErrorId | Should -Be MxcMetadataInvalid
    }
    It 'is found when the culture has no help folder' {
        $old = [cultureinfo]::CurrentUICulture
        try { [cultureinfo]::CurrentUICulture = 'de-DE'; (Show-Help $h $json { (Get-Help Get-Widget).Synopsis }).Trim() | Should -Be 'Gets <one> & more.' } finally { [cultureinfo]::CurrentUICulture = $old }
    }
    It 'opens only a web link, and prints no escapes' {
        $text = $h.Files.Values -join ''
        $text | Should -Match '<maml:uri>https://example.com/w</maml:uri>'
        $text | Should -Not -Match '<maml:uri>file'
        $text | Should -Not -Match "\x1b|&#x1B;"
    }
    It 'prefers a MAML file' {
        $h2 = Build-Help (New-TestModule -Files @{ 'en-US/Widgets-help.xml' = Maml Get-Widget 'From MAML.' }) $json
        $h2.Files.Values -join '' | Should -Not -Match 'one'
    }
}
