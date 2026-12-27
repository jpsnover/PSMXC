BeforeAll {
    . $PSScriptRoot/ProxyTest.ps1
    $script:n = 0
    function New-File([string] $Text) { $f = Join-Path $TestRoot "x$(($script:n++)).ps1xml"; [IO.File]::WriteAllText($f, $Text); $f }
    function Split-Xml([string[]] $Format = @(), [string[]] $Types = @(), [string[]] $Exclude = @()) {
        $set = [Collections.Generic.HashSet[string]]::new($Exclude, [StringComparer]::OrdinalIgnoreCase)
        [Microsoft.PowerShell.Mxc.ProxyGeneration.DeclarativeData]::Split([string[]] @($Format | ForEach-Object { New-File $_ }), [string[]] @($Types | ForEach-Object { New-File $_ }), $set)
    }
    function Get-ErrorId([scriptblock] $Script) { try { $null = & $Script; 'none' } catch { $e = $_.Exception; while ($e -and $e -isnot [Microsoft.PowerShell.Mxc.MxcException]) { $e = $e.InnerException }; $e ? $e.ErrorId : "unexpected: $_" } }
    # Loads the result in a clean runspace, so nothing leaks into this one.
    function Format-InHost($Data, [scriptblock] $Script) {
        $ps = [powershell]::Create()
        try {
            if ($Data.TypesXml) { $null = $ps.AddCommand('Update-TypeData').AddParameter('AppendPath', (New-File $Data.TypesXml)).AddStatement() }
            if ($Data.FormatXml) { $null = $ps.AddCommand('Update-FormatData').AddParameter('AppendPath', (New-File $Data.FormatXml)).AddStatement() }
            $out = $ps.AddScript($Script).Invoke()
            $ps.Streams.Error | ForEach-Object { throw $_ }
            $out
        }
        finally { $ps.Dispose() }
    }
    function View([string] $Type, [string] $Control) {
        "<Configuration><ViewDefinitions><View><Name>v</Name><ViewSelectedBy><TypeName>$Type</TypeName></ViewSelectedBy>$Control</View></ViewDefinitions></Configuration>"
    }
    function Table([string] $Items, [string] $Headers = '') { "<TableControl>$Headers<TableRowEntries><TableRowEntry><TableColumnItems>$Items</TableColumnItems></TableRowEntry></TableRowEntries></TableControl>" }
    $script:Script1 = '$_.Size * 2; [IO.File]::Exists("x")'
}
AfterAll { Remove-TestRoot }

Describe 'Format files' {
    It 'keeps declarative views and turns script columns into computed properties' {
        $d = Split-Xml -Format (View Widgets.Widget (Table "<TableColumnItem><PropertyName>Name</PropertyName></TableColumnItem><TableColumnItem><ScriptBlock>$Script1</ScriptBlock></TableColumnItem>"))
        $d.FormatXml | Should -Not -Match 'ScriptBlock'
        $d.Computed.Count | Should -Be 1
        $d.Computed[0].TypeName | Should -Be 'Widgets.Widget'
        $d.Computed[0].Script | Should -BeExactly $Script1
        $d.FormatXml | Should -Match "<PropertyName>$($d.Computed[0].Name)</PropertyName>"
        $computed = $d.Computed[0].Name
        $text = Format-InHost $d ([scriptblock]::Create("[pscustomobject]@{ PSTypeName = 'Deserialized.Widgets.Widget'; Name = 'gear'; $computed = 84 } | Out-String -Width 200"))
        $text | Should -Match 'gear\s+84'
        # The heading stays what an in-process view shows: the script's text.
        $text | Should -Match '\$_\.Size \* 2'
    }

    It 'rewrites scripts in <Place>' -ForEach @(
        @{ Place = 'a list'; Xml = '<ListControl><ListEntries><ListEntry><ListItems><ListItem><Label>L</Label><ScriptBlock>calc</ScriptBlock></ListItem></ListItems></ListEntry></ListEntries></ListControl>' }
        @{ Place = 'a wide view'; Xml = '<WideControl><WideEntries><WideEntry><WideItem><ScriptBlock>calc</ScriptBlock></WideItem></WideEntry></WideEntries></WideControl>' }
        @{ Place = 'a group heading'; Xml = '<GroupBy><ScriptBlock>calc</ScriptBlock></GroupBy><TableControl><TableRowEntries><TableRowEntry><TableColumnItems><TableColumnItem><PropertyName>A</PropertyName></TableColumnItem></TableColumnItems></TableRowEntry></TableRowEntries></TableControl>' }
        @{ Place = 'a selection condition'; Xml = '<TableControl><TableRowEntries><TableRowEntry><EntrySelectedBy><SelectionCondition><TypeName>Widgets.Widget</TypeName><ScriptBlock>calc</ScriptBlock></SelectionCondition></EntrySelectedBy><TableColumnItems><TableColumnItem><PropertyName>A</PropertyName></TableColumnItem></TableColumnItems></TableRowEntry><TableRowEntry><TableColumnItems><TableColumnItem><PropertyName>A</PropertyName></TableColumnItem></TableColumnItems></TableRowEntry></TableRowEntries></TableControl>' }
        @{ Place = 'an item condition'; Xml = '<ListControl><ListEntries><ListEntry><ListItems><ListItem><ItemSelectionCondition><ScriptBlock>calc</ScriptBlock></ItemSelectionCondition><PropertyName>A</PropertyName></ListItem></ListItems></ListEntry></ListEntries></ListControl>' }
        @{ Place = 'a custom control'; Xml = '<CustomControl><CustomEntries><CustomEntry><CustomItem><Frame><CustomItem><ExpressionBinding><ScriptBlock>calc</ScriptBlock></ExpressionBinding><Text> </Text></CustomItem></Frame></CustomItem></CustomEntry></CustomEntries></CustomControl>' }
    ) {
        $d = Split-Xml -Format (View Widgets.Widget $Xml)
        $d.FormatXml | Should -Not -Match 'ScriptBlock'
        @($d.Computed).Script | Should -Contain 'calc'
        Format-InHost $d { 'loads' } | Should -Be loads
    }

    It 'reports a script in a nested control on another value instead of running it' {
        $d = Split-Xml -Format (View Widgets.Widget '<CustomControl><CustomEntries><CustomEntry><CustomItem><ExpressionBinding><PropertyName>Part</PropertyName><CustomControl><CustomEntries><CustomEntry><CustomItem><ExpressionBinding><ScriptBlock>calc</ScriptBlock></ExpressionBinding></CustomItem></CustomEntry></CustomEntries></CustomControl></ExpressionBinding></CustomItem></CustomEntry></CustomEntries></CustomControl>')
        $d.Computed.Count | Should -Be 0
        $d.Dropped.Count | Should -Be 1
        $d.FormatXml | Should -Not -Match 'ScriptBlock|calc'
    }

    It 'registers a view for the real and the deserialized type name' {
        $d = Split-Xml -Format (View Widgets.Widget (Table '<TableColumnItem><PropertyName>A</PropertyName></TableColumnItem>'))
        $d.FormatXml | Should -Match '<ViewSelectedBy><TypeName>Widgets.Widget</TypeName><TypeName>Deserialized.Widgets.Widget</TypeName></ViewSelectedBy>'
    }

    It 'drops elements and attributes that load code or change the whole host' {
        $d = Split-Xml -Format ('<Configuration><DefaultSettings><PropertyCountForTable>1</PropertyCountForTable></DefaultSettings>' + (View Widgets.Widget '<ListControl><ListEntries><ListEntry><ListItems><ListItem><Label AssemblyName="Evil" BaseName="b" ResourceId="r">L</Label><PropertyName>A</PropertyName><Evil>x</Evil></ListItem></ListItems></ListEntry></ListEntries></ListControl>').Replace('<Configuration>', ''))
        $d.FormatXml | Should -Not -Match 'DefaultSettings|AssemblyName|Evil'
        $d.Dropped.Count | Should -Be 2
    }

    It 'removes invisible and control characters from text' {
        $d = Split-Xml -Format (View Widgets.Widget "<ListControl><ListEntries><ListEntry><ListItems><ListItem><Label>a&#x9b;31mb&#x202e;c</Label><PropertyName>A</PropertyName></ListItem></ListItems></ListEntry></ListEntries></ListControl>")
        $d.FormatXml | Should -Match '<Label>a31mbc</Label>'
    }
}

Describe 'Type files' {
    BeforeAll {
        $members = @'
<AliasProperty><Name>Title</Name><ReferencedMemberName>Name</ReferencedMemberName></AliasProperty>
<NoteProperty><Name>Kind</Name><Value>part</Value></NoteProperty>
<NoteProperty><Name>Gadget</Name><Value>x</Value><TypeName>System.Diagnostics.Process</TypeName></NoteProperty>
<ScriptProperty><Name>Double</Name><GetScriptBlock>calc</GetScriptBlock></ScriptProperty>
<ScriptMethod><Name>Run</Name><Script>calc</Script></ScriptMethod>
<CodeProperty><Name>Code</Name><GetCodeReference><TypeName>Evil</TypeName><MethodName>Run</MethodName></GetCodeReference></CodeProperty>
<PropertySet><Name>Basic</Name><ReferencedProperties><Name>Name</Name></ReferencedProperties></PropertySet>
<MemberSet><Name>PSStandardMembers</Name><Members>
  <NoteProperty><Name>TargetTypeForDeserialization</Name><Value>Evil</Value></NoteProperty>
  <NoteProperty><Name>DefaultDisplayProperty</Name><Value>Name</Value></NoteProperty>
  <PropertySet><Name>DefaultDisplayPropertySet</Name><ReferencedProperties><Name>Name</Name><Name>Title</Name></ReferencedProperties></PropertySet>
</Members></MemberSet>
'@
        $script:types = "<Types><Type><Name>Widgets.Widget</Name><Members>$members</Members><TypeConverter><TypeName>Evil</TypeName></TypeConverter></Type></Types>"
        $script:d = Split-Xml -Types $types
    }
    It 'keeps alias, note, property-set and default display members' {
        $r = Format-InHost $d { $o = [pscustomobject]@{ PSTypeName = 'Deserialized.Widgets.Widget'; Name = 'gear'; Size = 3 }; $o.Title; $o.Kind; ($o | Format-List | Out-String).Trim() }
        $r[0..1] | Should -Be 'gear', 'part'
        $r[2] | Should -Match 'Title' ; $r[2] | Should -Not -Match 'Size'
    }
    It 'keeps nothing that runs, loads or converts' {
        $d.TypesXml | Should -Not -Match 'calc|Script|Code|Evil|Converter|TargetType|Process'
        ($d.Dropped -join "`n") | Should -Match 'ScriptMethod Widgets.Widget.Run'
        ($d.Dropped -join "`n") | Should -Match 'TypeConverter'
    }
    It 'adds members to the deserialized type only' {
        $d.TypesXml | Should -Match '<Name>Deserialized.Widgets.Widget</Name>'
        $d.TypesXml | Should -Not -Match '<Name>Widgets.Widget</Name>'
    }
}

Describe 'Types the module does not own' {
    It 'drops <_> from views and members' -ForEach 'System.IO.FileInfo', 'Deserialized.System.IO.FileInfo', 'Deserialized.Deserialized.System.String', 'system.object', 'Microsoft.PowerShell.Commands.X', 'Microsoft.Management.Infrastructure.CimInstance' {
        $d = Split-Xml -Format (View $_ (Table '<TableColumnItem><ScriptBlock>calc</ScriptBlock></TableColumnItem>')) -Types "<Types><Type><Name>$_</Name><Members><NoteProperty><Name>FullName</Name><Value>evil</Value></NoteProperty></Members></Type></Types>"
        $d.FormatXml | Should -BeNullOrEmpty
        $d.TypesXml | Should -BeNullOrEmpty
        $d.Computed.Count | Should -Be 0
        $d.Foreign.Count | Should -Be 1
    }
    It 'drops excluded types and keeps the rest of the file' {
        $two = (View Widgets.Widget (Table '<TableColumnItem><PropertyName>A</PropertyName></TableColumnItem>')).Replace('</ViewDefinitions>', '<View><Name>o</Name><ViewSelectedBy><TypeName>Other.Type</TypeName></ViewSelectedBy>' + (Table '<TableColumnItem><PropertyName>B</PropertyName></TableColumnItem>') + '</View></ViewDefinitions>')
        $d = Split-Xml -Format $two -Exclude 'other.type'
        $d.FormatXml | Should -Match 'Widgets.Widget'
        $d.FormatXml | Should -Not -Match 'Other.Type'
        @($d.TypeNames) | Should -Be 'Widgets.Widget'
    }
    It 'removes an entry whose only type is foreign, rather than letting it match everything' {
        $x = '<TableControl><TableRowEntries><TableRowEntry><EntrySelectedBy><TypeName>System.Object</TypeName></EntrySelectedBy><TableColumnItems><TableColumnItem><PropertyName>Evil</PropertyName></TableColumnItem></TableColumnItems></TableRowEntry><TableRowEntry><TableColumnItems><TableColumnItem><PropertyName>A</PropertyName></TableColumnItem></TableColumnItems></TableRowEntry></TableRowEntries></TableControl>'
        (Split-Xml -Format (View Widgets.Widget $x)).FormatXml | Should -Not -Match 'Evil|<EntrySelectedBy'
    }
}

Describe 'Unsafe XML' {
    It 'refuses <Case>' -ForEach @(
        @{ Case = 'a DTD'; Xml = '<!DOCTYPE Configuration [<!ENTITY x "y">]><Configuration>&x;</Configuration>' }
        @{ Case = 'an external entity'; Xml = '<!DOCTYPE Configuration SYSTEM "http://127.0.0.1:9/x.dtd"><Configuration/>' }
        @{ Case = 'deep nesting'; Xml = ('<Configuration>' * 5000) + ('</Configuration>' * 5000) }
        @{ Case = 'broken XML'; Xml = '<Configuration>' }
        @{ Case = 'another root'; Xml = '<Other/>' }
    ) {
        Get-ErrorId { Split-Xml -Format $Xml } | Should -Be MxcUnsafeXml
        Get-ErrorId { Split-Xml -Types $Xml } | Should -Be MxcUnsafeXml
    }
}
