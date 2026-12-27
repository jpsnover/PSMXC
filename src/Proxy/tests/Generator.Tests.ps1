BeforeAll {
    . $PSScriptRoot/ProxyTest.ps1
    function New-Script([string] $Json) { [Microsoft.PowerShell.Mxc.ProxyGeneration.ProxyGenerator]::GenerateScript([Microsoft.PowerShell.Mxc.ProxyGeneration.ProxyMetadata]::Parse($Json)) }
    # Independent of the shipped verifier: lists everything in generated script that the template does not contain.
    function Find-Foreign([string] $Script) {
        $errors = $null
        $ast = [Management.Automation.Language.Parser]::ParseInput($Script, [ref] $null, [ref] $errors)
        $errors | ForEach-Object { "parse error: $_" }
        @($ast.UsingStatements | Where-Object { "$_" -ne 'using namespace Microsoft.PowerShell.Mxc' }) | ForEach-Object { "using: $_" }
        $template = @(
            'dynamicparam { [MxcProxyHost]::GetDynamicParameters($PSCmdlet, $PSBoundParameters) }'
            'begin { $mxc = [MxcProxyInvoker]::Begin($PSCmdlet, $PSBoundParameters) }'
            'process { $mxc.Process($_) }', 'end { $mxc.End() }', 'clean { if ($mxc) { $mxc.Dispose() } }')
        $last = $ast.EndBlock.Statements[-1]
        foreach ($s in $ast.EndBlock.Statements) {
            if ($s -eq $last -and $s.Extent.Text -eq 'Export-ModuleMember -Function * -Alias *') { continue }
            if ($s -isnot [Management.Automation.Language.FunctionDefinitionAst]) { "statement: $s" }
            else {
                foreach ($b in 'DynamicParamBlock', 'BeginBlock', 'ProcessBlock', 'EndBlock', 'CleanBlock') {
                    $block = $s.Body.$b
                    if ($block -and $block.Extent.Text -notin $template) { "block: $block" }
                }
                $inBlocks = { param($n) $p = $n; while ($p) { if ($p -is [Management.Automation.Language.NamedBlockAst]) { return $true }; if ($p -eq $s.Body) { return $false }; $p = $p.Parent }; $false }
                $s.Body.FindAll({ $args[0] -is [Management.Automation.Language.CommandAst] -or $args[0] -is [Management.Automation.Language.ScriptBlockExpressionAst] -or
                    $args[0] -is [Management.Automation.Language.SubExpressionAst] -or $args[0] -is [Management.Automation.Language.ExpandableStringExpressionAst] -or $args[0] -is [Management.Automation.Language.InvokeMemberExpressionAst] }, $true) |
                    Where-Object { -not (& $inBlocks $_) } | ForEach-Object { "code outside the template: $_" }
            }
        }
    }
    function Get-ErrorId([scriptblock] $Script) { try { $null = & $Script; 'none' } catch { $e = $_.Exception; while ($e -and $e -isnot [Microsoft.PowerShell.Mxc.MxcException]) { $e = $e.InnerException }; $e ? $e.ErrorId : "unexpected: $_" } }
}
AfterAll { Remove-TestRoot }

Describe 'Proxy generator' {
    BeforeAll { $script = New-Script (New-Metadata) }

    It 'writes only the template' { Find-Foreign $script | Should -BeNullOrEmpty }

    It 'keeps parameter sets, types, attributes and aliases' {
        $m = New-Module -Name GenTest ([scriptblock]::Create($script))
        try {
            $c = $m.ExportedFunctions['Get-Widget']
            $c.DefaultParameterSet | Should -Be ByName
            ($c.ParameterSets.Name | Sort-Object) -join ',' | Should -Be 'ById,ByName'
            $c.Parameters.Name.ParameterType | Should -Be ([string[]])
            $c.Parameters.Id.ParameterType | Should -Be ([guid])
            $c.Parameters.Id.ParameterSets.ById.IsMandatory | Should -BeTrue
            $c.Parameters.Name.ParameterSets.ByName.Position | Should -Be 0
            $c.Parameters.Name.ParameterSets.ByName.ValueFromPipeline | Should -BeTrue
            $c.Parameters.ContainsKey('WhatIf') | Should -BeTrue
            $c.OutputType.Name | Should -Be 'Widgets.Widget'
            $c.ScriptBlock.Attributes.Where({ $_ -is [Management.Automation.CmdletBindingAttribute] }).ConfirmImpact | Should -Be High
            $a = $c.ScriptBlock.Attributes.Where({ $_ -is [Microsoft.PowerShell.Mxc.MxcProxyAttribute] })
            $a.Module, $a.Command | Should -Be 'Widgets', 'Get-Widget'
            $m.ExportedAliases.Keys | Should -Be 'gwd'
        }
        finally { Remove-Module GenTest }
    }

    It 'maps an unknown type to object and marks path parameters' {
        $script | Should -Match '\[object\] \$Color'
        $script | Should -Match "ArgumentCompletions\('Red', 'Green'\)"
        $script | Should -Match '\[MxcPath\(\)\]\s+\[string\] \$Path'
        $script | Should -Not -Match 'Widgets.Color'
    }

    It 'gives loose arguments of a simple function to MxcArguments, not to the pipeline parameter' {
        foreach ($case in @{ p = @(); out = 'In= X= Args=1 two' }, @{ p = @(New-Parameter X 'System.Object' @{ sets = @(@{ position = 0 }) }); out = 'In= X=1 Args=two' }, @{ p = @(New-Parameter X 'System.Object'); out = 'In= X= Args=1 two' }) {
            $s = New-Script (New-Metadata -Commands @{ name = 'Get-A'; kind = 'Function'; isAdvanced = $false; parameters = $case.p })
            # The generated param block, with a body that shows what was bound.
            $s = $s -replace '(?s)    begin \{ \$mxc.*?(?=\n\})', '    end { "In=$MxcInputObject X=$X Args=$MxcArguments" }'
            $m = New-Module -Name GenTest ([scriptblock]::Create($s))
            try { & $m.ExportedFunctions['Get-A'] 1 two | Should -Be $case.out } finally { Remove-Module GenTest }
        }
    }

    It 'leaves out what says nothing, without changing the parameters' {
        $s = New-Script (New-Metadata -Commands @{ name = 'Get-A'; kind = 'Function'; supportsShouldProcess = $true; parameters = @((New-Parameter A), (New-Parameter B 'System.String' @{ sets = @(@{ name = 'S' }) })) })
        $s | Should -Not -Match '\[Parameter\(\)\]|ConfirmImpact|Export-ModuleMember'
        $full = $s -replace '(?m)^(\s+)(\[string\] \$A)', '$1[Parameter()] $2' -replace 'SupportsShouldProcess', "SupportsShouldProcess, ConfirmImpact = 'Medium'"
        $full | Should -Match '\[Parameter\(\)\]'
        $seen = foreach ($text in $s, $full) {
            $m = New-Module -Name GenTest ([scriptblock]::Create($text))
            try {
                $c = $m.ExportedFunctions['Get-A']
                ($c.ParameterSets | ForEach-Object { $set = $_; $_.Parameters | ForEach-Object { "$($set.Name)/$($_.Name)/$($_.Position)/$($_.IsMandatory)/$($_.ValueFromPipeline)" } } | Sort-Object) -join ';'
                $c.ScriptBlock.Attributes.Where({ $_ -is [Management.Automation.CmdletBindingAttribute] }).ConfirmImpact
            }
            finally { Remove-Module GenTest }
        }
        $seen[0] | Should -Match '/A/'
        $seen[0], $seen[1] | Should -Be $seen[2], $seen[3]
    }

    It 'gives a cmdlet no implicit positions' { $script | Should -Match 'function Set-Widget \{\s+\[CmdletBinding\(PositionalBinding = \$false\)\]' }

    It 'offers a parameter named like an automatic variable as a dynamic one' {
        $s = New-Script (New-Metadata -Commands @{ name = 'Get-A'; kind = 'Cmdlet'; parameters = @((New-Parameter Host), (New-Parameter ErrorActionPreference), (New-Parameter Ok)) })
        $s | Should -Not -Match '\$Host|\$ErrorActionPreference'
        $s | Should -Match 'dynamicparam'
        $s | Should -Match '\[string\] \$Ok'
    }

    It 'accepts loose arguments and input for a function without CmdletBinding' {
        $s = New-Script (New-Metadata -Commands @{ name = 'Get-A'; kind = 'Function'; isAdvanced = $false; parameters = @() })
        $s | Should -Match '\[object\[\]\] \$MxcArguments'
        $s | Should -Match 'IsSimple = \$true'
        New-Script (New-Metadata) | Should -Not -Match IsSimple
        Find-Foreign $s | Should -BeNullOrEmpty
    }

    It 'refuses a simple function that already has a parameter named <_>, and allows it in an advanced one' -ForEach MxcArguments, mxcinputobject {
        $p = @{ name = 'Get-A'; kind = 'Function'; isAdvanced = $false; parameters = @((New-Parameter $_)) }
        Get-ErrorId { New-Script (New-Metadata -Commands $p) } | Should -Be MxcMetadataInvalid
        $p.parameters = @((New-Parameter Other 'System.String' @{ aliases = @($_) }))
        Get-ErrorId { New-Script (New-Metadata -Commands $p) } | Should -Be MxcMetadataInvalid
        $p.isAdvanced = $true; $p.parameters = @((New-Parameter $_))
        New-Script (New-Metadata -Commands $p) | Should -Match "\[string\] \`$$_"
    }

    It 'maps <Type> to <Expected>' -ForEach @(
        @{ Type = 'System.Int32[]'; Expected = 'int[]' }, @{ Type = 'System.Nullable`1[System.Int32]'; Expected = 'System.Nullable[int]' }
        @{ Type = 'System.Nullable`1[[System.DateTime, System.Private.CoreLib, Version=8.0.0.0]]'; Expected = 'System.Nullable[datetime]' }
        @{ Type = 'System.String[][]'; Expected = 'object' }, @{ Type = 'Evil.Type[]'; Expected = 'object[]' }, @{ Type = 'System.Diagnostics.Process'; Expected = 'object' }
        @{ Type = '$(calc)'; Expected = 'object' }, @{ Type = 'System.Management.Automation.SwitchParameter'; Expected = 'switch' }
    ) { [Microsoft.PowerShell.Mxc.ProxyGeneration.HostType]::Map($Type).Literal | Should -Be $Expected }
}

Describe 'Hostile metadata' {
    BeforeAll {
        $script:Attacks = @(
            "x'; calc; '", "x$([char]0x2019); calc; $([char]0x2019)", "x$([char]0x2018)$([char]0x201B)$([char]0x201A)", 'x"; calc; "', '$(calc)', "a`ncalc", "a`rcalc", "Get-A`n", 'a} calc; function b {',
            '#> calc <#', "a$([char]0x2028)calc", "a$([char]0)b", "a$([char]27)[2Jb", "$([char]0x202E)abc", 'a`nb', 'a;b', 'a|b', 'a&b', '..\..\evil', '../../evil', '', ' ', 'a b"]', "a')] [ScriptBlock]`$x={calc}",
            ('a' * 5000), "$([char]0xD83D)", '@{a=1}', '%{calc}', "Get$([char]0x2013)A")
        # Puts one attack in one field of a document with a single command.
        $script:Places = [ordered]@{
            'module.name'         = { param($d, $x) $d.module.name = $x }
            'module.version'      = { param($d, $x) $d.module.version = $x }
            'module.guid'         = { param($d, $x) $d.module.guid = $x }
            'command.name'        = { param($d, $x) $d.commands[0].name = $x }
            'command.kind'        = { param($d, $x) $d.commands[0].kind = $x }
            'defaultParameterSet' = { param($d, $x) $d.commands[0].defaultParameterSet = $x }
            'confirmImpact'       = { param($d, $x) $d.commands[0].confirmImpact = $x }
            'outputTypes'         = { param($d, $x) $d.commands[0].outputTypes = @($x) }
            'parameter.name'      = { param($d, $x) $d.commands[0].parameters[0].name = $x }
            'typeName'            = { param($d, $x) $d.commands[0].parameters[0].typeName = $x }
            'typeName[]'          = { param($d, $x) $d.commands[0].parameters[0].typeName = "$x[]" }
            'parameter.aliases'   = { param($d, $x) $d.commands[0].parameters[0].aliases = @($x) }
            'validateSet'         = { param($d, $x) $d.commands[0].parameters[0].validateSet = @('ok', $x) }
            'enumNames'           = { param($d, $x) $d.commands[0].parameters[0].enumNames = @($x) }
            'set.name'            = { param($d, $x) $d.commands[0].parameters[0].sets[0].name = $x }
            'alias.name'          = { param($d, $x) $d.aliases[0].name = $x }
            'alias.target'        = { param($d, $x) $d.aliases[0].target = $x }
            'scriptProperty'      = { param($d, $x) $d.scriptProperties = @(@{ typeName = $x; name = $x }) }
            # A default value is not part of the document: it must be ignored, not copied.
            'defaultValue'        = { param($d, $x) $d.commands[0].parameters[0].defaultValue = $x }
            'help'                = { param($d, $x) $d.commands[0].help = @{ parameters = @(@{ name = 'Name'; description = $x; defaultValue = $x; supportsWildcards = $true }); synopsis = $x; description = $x; notes = $x; links = @($x); examples = @(@{ title = $x; code = $x; remarks = $x }) } }
        }
    }

    It 'fails or comes out inert in <_>' -ForEach @('module.name', 'module.version', 'module.guid', 'command.name', 'command.kind', 'defaultParameterSet', 'confirmImpact', 'outputTypes', 'parameter.name',
        'typeName', 'typeName[]', 'parameter.aliases', 'validateSet', 'enumNames', 'set.name', 'alias.name', 'alias.target', 'scriptProperty', 'defaultValue', 'help') {
        $place = $_
        foreach ($attack in $Attacks) {
            $doc = New-Metadata -Commands @{ name = 'Get-A'; kind = 'Function'; parameters = @((New-Parameter Name)) } -Aliases @{ name = 'gaa'; target = 'Get-A' } | ConvertFrom-Json -AsHashtable
            & $Places[$place] $doc $attack
            $json = $doc | ConvertTo-Json -Depth 12
            $metadata = try { [Microsoft.PowerShell.Mxc.ProxyGeneration.ProxyMetadata]::Parse($json) } catch { $_.Exception.InnerException.ErrorId | Should -Be 'MxcMetadataInvalid'; $null }
            if (-not $metadata) { continue }
            $script = [Microsoft.PowerShell.Mxc.ProxyGeneration.ProxyGenerator]::GenerateScript($metadata)
            Find-Foreign $script | Should -BeNullOrEmpty -Because "of the attack '$attack'"
            # The manifest must still be plain data.
            $psd1 = [Microsoft.PowerShell.Mxc.ProxyGeneration.ProxyGenerator]::GenerateManifest($metadata, $false, $false)
            $ast = [Management.Automation.Language.Parser]::ParseInput($psd1, [ref] $null, [ref] $null)
            { $ast.EndBlock.Statements[0].PipelineElements[0].Expression.SafeGetValue() } | Should -Not -Throw
            $ast.EndBlock.Statements.Count | Should -Be 1
        }
    }

    It 'refuses quotes, separators, newlines and look-alikes in every name' {
        foreach ($name in "a'b", "a$([char]0x2019)b", 'a;b', "a`n", 'a b', 'a$b', "$([char]0x0430)bc", 'a{b', '-a', '') {
            Get-ErrorId { [Microsoft.PowerShell.Mxc.ProxyGeneration.ProxyMetadata]::Parse((New-Metadata -Commands @{ name = $name; kind = 'Function' })) } | Should -Be MxcMetadataInvalid -Because "'$name'"
        }
    }

    It 'keeps a quote in a ValidateSet value as text' {
        $s = New-Script (New-Metadata -Commands @{ name = 'Get-A'; kind = 'Function'; parameters = @((New-Parameter P 'System.String' @{ validateSet = @("it's", "o$([char]0x2019)clock") })) })
        $values = [scriptblock]::Create($s).Ast.Find({ $args[0] -is [Management.Automation.Language.AttributeAst] -and $args[0].TypeName.Name -eq 'ValidateSet' }, $true).PositionalArguments.Value
        $values | Should -Be "it's", "o$([char]0x2019)clock"
    }

    It 'refuses <Case>' -ForEach @(
        @{ Case = 'text that is not JSON'; Json = 'calc' }, @{ Case = 'another schema'; Json = '{"schema":2}' }, @{ Case = 'a wrong type'; Json = '{"schema":1,"module":[]}' }
        @{ Case = 'deep nesting'; Json = ('[' * 200) + (']' * 200) }
    ) { Get-ErrorId { [Microsoft.PowerShell.Mxc.ProxyGeneration.ProxyMetadata]::Parse($Json) } | Should -Be MxcMetadataInvalid }

    It 'refuses duplicate commands and colliding parameters' {
        $a = @{ name = 'Get-A'; kind = 'Function' }
        Get-ErrorId { [Microsoft.PowerShell.Mxc.ProxyGeneration.ProxyMetadata]::Parse((New-Metadata -Commands $a, @{ name = 'GET-a'; kind = 'Function' })) } | Should -Be MxcMetadataInvalid
        Get-ErrorId { [Microsoft.PowerShell.Mxc.ProxyGeneration.ProxyMetadata]::Parse((New-Metadata -Commands @{ name = 'Get-A'; kind = 'Function'; parameters = @((New-Parameter A), (New-Parameter B 'System.String' @{ aliases = @('a') })) })) } | Should -Be MxcMetadataInvalid
        Get-ErrorId { [Microsoft.PowerShell.Mxc.ProxyGeneration.ProxyMetadata]::Parse((New-Metadata -Commands @{ name = 'Get-A'; kind = 'Function'; parameters = @((New-Parameter A 'System.String' @{ aliases = @('ea') })) })) } | Should -Be MxcMetadataInvalid
    }
}

Describe 'Proxy verifier' {
    It 'refuses script that is not the template, even if the generator had written it' {
        $m = [Microsoft.PowerShell.Mxc.ProxyGeneration.ProxyMetadata]::Parse((New-Metadata))
        $good = [Microsoft.PowerShell.Mxc.ProxyGeneration.ProxyGenerator]::GenerateScript($m)
        $bad = @(
            $good + "calc`n"
            $good.Replace('process { $mxc.Process($_) }', 'process { $mxc.Process($_); calc }')
            $good.Replace('[guid] $Id', '[guid] $Id = (calc)')
            $good.Replace("'Red'", '$(calc)')
            $good.Replace('[guid]', '[Evil.Type]')
            $good.Replace('[OutputType(', '[Evil(')
            "using module Evil`n" + $good
        )
        foreach ($b in $bad) { $b | Should -Not -BeExactly $good; Get-ErrorId { Invoke-Internal ProxyGeneration.ProxyVerifier Verify @($b, $m) } | Should -Be MxcProxyRefused }
    }
}

Describe 'Completion text' {
    It 'is always one literal argument' {
        foreach ($text in 'a b', '; calc', '$(calc)', "it's", "'quoted value'", '"a"; calc; "b"', '-Force', 'a,b', '@(1)', "x$([char]0x2019);calc", '&calc', '{a}', 'plain', 'C:\a\b.txt', '#x', 'a`b') {
            $json = ConvertTo-Json @(@{ text = $text })
            $r = Invoke-Internal MxcProxyHost ParseCompletions @($json)
            $ast = [Management.Automation.Language.Parser]::ParseInput("Get-Widget -Name $($r[0].CompletionText)", [ref] $null, [ref] $null)
            $elements = $ast.EndBlock.Statements[0].PipelineElements[0].CommandElements
            $ast.EndBlock.Statements.Count | Should -Be 1 -Because $text
            $elements.Count | Should -Be 3 -Because $text
            $elements[2] | Should -BeOfType ([Management.Automation.Language.StringConstantExpressionAst]) -Because $text
        }
    }
    It 'drops control and invisible characters, and bad JSON' {
        foreach ($text in "a`nb", "a$([char]27)[2J", "a$([char]0x202E)b", '') { (Invoke-Internal MxcProxyHost ParseCompletions @((ConvertTo-Json @(@{ text = $text })))).Count | Should -Be 0 }
        (Invoke-Internal MxcProxyHost ParseCompletions @('nope')).Count | Should -Be 0
    }
}
