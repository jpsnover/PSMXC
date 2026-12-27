# A contained module compared with the same module in-process: what it looks like, what it prints and what its help says.
BeforeAll {
    . $PSScriptRoot/RealTest.ps1
    $script:folders = @(Install-MxcTestFixture Widgets, CoolTools -Destination $modules | Split-Path) + (New-RealModule Preset @'
<#
.SYNOPSIS
Has every kind of default.
.PARAMETER Text
Only this one is described.
#>
function Get-Preset {
    [CmdletBinding()] param([SupportsWildcards()] [string] $Text = 'it''s', [SupportsWildcards()] [string[]] $Pattern, $None, $Null = $null, [int] $Count, [int] $Size = 1MB, [double] $Rate, [bool] $Flag, [bool] $Yes = $true,
        [switch] $Quick, [switch] $On = $true, [guid] $Id, [datetime] $When = (Get-Date), [Parameter(Mandatory)] [int] $Must, $List = @(1, 'two'), $Block = { 1 + 1 }, $Mixed = "a $PID", $Here = @(
            'first'
            'second'), [PSDefaultValue(Help = 'The usual')] $Said = 1, [PSDefaultValue(Value = 8)] $Worth = 2)
}
<#
.SYNOPSIS
Has three sets, the default one last, and positions out of order.
#>
function Get-PresetOrder {
    [CmdletBinding(DefaultParameterSetName = 'Z')] param([Parameter(ParameterSetName = 'X')] $InX, [Parameter(ParameterSetName = 'Y', Mandatory)] $InY, $All, [Parameter(ParameterSetName = 'Z', Position = 2)] $Third,
        [switch] $Named, [Parameter(ParameterSetName = 'Z', Position = 0)] $First, [Parameter(ParameterSetName = 'Z', Position = 1)] $Second)
}
'@ Get-Preset, Get-PresetOrder)
    # Runs unchanged in a plain pwsh with the modules themselves, and here with their proxies.
    $script:probe = {
        $PSStyle.OutputRendering = 'PlainText'
        function Show($x) { ($x | Out-String -Width 120) -replace "`r" }
        $common = [Management.Automation.Internal.CommonParameters].GetProperties().Name + 'WhatIf', 'Confirm'
        $commands = foreach ($c in Get-Command -Module Widgets, CoolTools -CommandType Function | Sort-Object Name) {
            $binding = $c.ScriptBlock.Attributes.Where({ $_ -is [Management.Automation.CmdletBindingAttribute] })
            "$($c.Name) default=$($c.DefaultParameterSet) output=$($c.OutputType.Name) should=$($c.Parameters.ContainsKey('WhatIf')) impact=$($binding.ConfirmImpact)"
            foreach ($p in $c.Parameters.Values | Where-Object Name -NotIn $common | Sort-Object Name) {
                $set = $p.Attributes.Where({ $_ -is [Management.Automation.ValidateSetAttribute] }).ValidValues -join ','
                # The host never loads a module's types, so an enum outside the known types is an object there (design, Metadata document).
                $type = $p.ParameterType -in [ConsoleColor], [object] ? 'object' : $p.ParameterType
                "  $($c.Name) -$($p.Name) [$type] aliases=$($p.Aliases) values=$set"
                foreach ($s in $p.ParameterSets.Keys | Sort-Object) { $i = $p.ParameterSets[$s]; "    $($c.Name) -$($p.Name) in $s position=$($i.Position) mandatory=$($i.IsMandatory) pipeline=$($i.ValueFromPipeline)/$($i.ValueFromPipelineByPropertyName) rest=$($i.ValueFromRemainingArguments)" }
            }
        }
        $w = Get-Widget w-beta
        [pscustomobject]@{
            Commands = @($commands); Aliases = @(Get-Command -Module Widgets -CommandType Alias | ForEach-Object { "$($_.Name)=$($_.Definition)" })
            TypeName = $w.PSObject.TypeNames[0]; Table = Show (Get-Widget); List = Show ($w | Format-List); NoView = Show (Get-Widget | Export-Widget)
            Area = $w.Area; AreaKind = "$($w.PSObject.Properties['Area'].MemberType)"; Label = $w.Label; Kind = $w.Kind; Describe = [bool]$w.PSObject.Methods['Describe']
            Range = $(try { $null = $w | Update-Widget -Size 500 -ErrorAction Stop; 'accepted' } catch { 'refused' })
            CommentHelp = (Get-Command -Module Widgets, Preset -CommandType Function | Sort-Object Name | ForEach-Object { Show (Get-Help $_.Name -Full) }) -join ""; CommentExamples = Show (Get-Help Get-Widget -Examples)
            MamlHelp = Show (Get-Help Convert-Thing -Full); MamlExamples = Show (Get-Help Convert-Thing -Examples)
        }
    }
    $script:original = Invoke-MxcTestPwsh ([scriptblock]::Create("param(`$m) Import-Module `$m`n& { $probe }")) -ArgumentList (, $folders)
    # Every line that differs, in order: < is the original's, > the proxy's.
    function Get-Difference([string] $Name) {
        $a = @($original.$Name -split "`n"); $b = @($contained.$Name -split "`n")
        for ($i = 0; $i -lt [Math]::Max($a.Count, $b.Count); $i++) { if ($a[$i] -cne $b[$i]) { "< $($a[$i])"; "> $($b[$i])" } }
    }
    $script:policy = New-RealPolicy
    foreach ($f in $folders) { Import-MxcModule $f -MxcPolicy $policy -WarningAction SilentlyContinue }
    $script:contained = & $probe
}
AfterAll { Get-Module Widgets, CoolTools, Preset | Remove-Module; Remove-RealRoot }

Describe 'A contained module beside the same module in-process' {
    It 'was compared with the real one' {
        $original.TypeName | Should -Be Widgets.Widget
        $contained.TypeName | Should -Be Deserialized.Widgets.Widget
    }
    It 'has the same commands, parameters, sets, positions, aliases, values, output types and ShouldProcess support' {
        $original.Commands.Count | Should -BeGreaterThan 60
        Get-Difference Commands | Should -BeNullOrEmpty
        $contained.Aliases | Should -Be $original.Aliases
        $contained.Range | Should -Be $original.Range
    }
    It 'prints the same table, with declarative and script columns' {
        $original.Table | Should -Match 'w-beta\s+7\s+#######\s+49\s+Blue'
        Get-Difference Table | Should -BeNullOrEmpty
    }
    It 'prints the same list, and the same for a type without a view' {
        $original.List | Should -Match 'Area\s+: 49'
        Get-Difference List | Should -BeNullOrEmpty
        Get-Difference NoView | Should -BeNullOrEmpty
    }
    It 'gives a ScriptProperty as a note property with the same value' {
        $original.AreaKind | Should -Be ScriptProperty
        $contained.AreaKind | Should -Be NoteProperty
        $contained.Area | Should -Be $original.Area
        $contained.Label, $contained.Kind | Should -Be $original.Label, $original.Kind
    }
    It 'shows the same help for comment-based help, defaults and wildcard support included' {
        $original.CommentHelp | Should -Match 'Wildcards are allowed'
        $original.CommentHelp | Should -Match 'Default value +The usual'
        Get-Difference CommentHelp | Should -BeNullOrEmpty
        Get-Difference CommentExamples | Should -BeNullOrEmpty
    }
    It 'shows the same help for MAML' {
        $original.MamlHelp | Should -Match 'Reads a text file'
        Get-Difference MamlHelp | Should -BeNullOrEmpty
        Get-Difference MamlExamples | Should -BeNullOrEmpty
    }
}

Describe 'A ScriptMethod' {
    It 'is absent from host objects and works while the object stays in the container' {
        Get-Module Widgets | Remove-Module
        Import-MxcModule $folders[0] -MxcPolicy $policy -EndpointLanguageMode FullLanguage -WarningAction SilentlyContinue
        $original.Describe | Should -BeTrue
        $w = Get-Widget w-beta
        $w.PSObject.Methods['Describe'] | Should -BeNullOrEmpty
        { $w.Describe() } | Should -Throw
        Get-Widget w-beta | Invoke-WidgetScript { $_.Describe() } | Should -Be 'w-beta is Blue'
    }
}

Describe 'A module imported from the cache' {
    It 'answers Get-Command and Get-Help -Examples without starting a container' {
        Get-Module Widgets, CoolTools, Preset | Remove-Module   # all, because they share a session
        $m = Import-MxcModule $folders[0] -MxcPolicy $policy -PassThru -WarningAction SilentlyContinue
        (Get-Command Get-Widget).Module.Name | Should -Be Widgets
        (Get-Command -Module Widgets).Count | Should -BeGreaterThan 10
        Get-Help Get-Widget -Examples | Out-String | Should -Match 'Gets every widget whose name starts with w'
        $m.MxcSession.State | Should -Be NotStarted
        $m.MxcSession.ProcessId | Should -BeNullOrEmpty
        @($service.Sessions).Count | Should -Be 1
    }
}
