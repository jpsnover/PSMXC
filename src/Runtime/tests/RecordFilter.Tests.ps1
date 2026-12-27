# Information records of a session opened for remoting: nobody but the engine stands between the container and the caller, so
# the transport itself takes out the tag and the source with which the host says what it applied.
BeforeAll {
    . "$PSScriptRoot/Helpers.ps1"
    $any = [Reflection.BindingFlags]'Instance,Static,Public,NonPublic'; $record = [Management.Automation.InformationRecord]; $assembly = $remoting.GetType().Assembly
    $filterType = $assembly.GetType('Microsoft.PowerShell.Mxc.Runtime.RecordFilter'); $limitType = $assembly.GetType('Microsoft.PowerShell.Mxc.Runtime.ReceiveLimit')
    $on = "<Data Stream='Default' PSGuid='00000000-0000-0000-0000-000000000007'>"; $ns = 'xmlns="http://schemas.microsoft.com/powershell/2004/04"'
    function New-Filter { $filterType.GetConstructors($any)[0].Invoke(@()) }
    function Pass($Filter, [string] $Packet) { , [string[]]@($filterType.GetMethod('Pass', $any).Invoke($Filter, @($Packet))) }
    function New-Message([string] $Xml, [uint32] $Type = 0x41011) { , [byte[]](@(1, 0, 0, 0) + [BitConverter]::GetBytes($Type) + [guid]::NewGuid().ToByteArray() + [guid]::NewGuid().ToByteArray() + [Text.Encoding]::UTF8.GetBytes($Xml)) }
    function New-Fragments([byte[]] $Message, [int] $Size = 32KB, [long] $Object = 5) {
        $all = [IO.MemoryStream]::new()
        for (($at = 0), ($n = 0L); $at -lt $Message.Length; ($at += $Size), $n++) {
            $part = [Math]::Min($Size, $Message.Length - $at)
            foreach ($v in $Object, $n) { $b = [BitConverter]::GetBytes([long]$v); [array]::Reverse($b); $all.Write($b) }
            $all.WriteByte(($n -eq 0 ? 1 : 0) + ($at + $part -eq $Message.Length ? 2 : 0)); $b = [BitConverter]::GetBytes($part); [array]::Reverse($b); $all.Write($b); $all.Write($Message, $at, $part)
        }
        , $all.ToArray()
    }
    function New-Packet([byte[]] $Bytes) { "$on$([Convert]::ToBase64String($Bytes))</Data>" }
    # What the engine would put together: the messages of all packets, which must also be in the order the host insists on.
    function Join-Packets([string[]] $Packets) {
        $limit = $limitType.GetConstructors($any)[0].Invoke(@(100MB, $null, $null)); $message = [IO.MemoryStream]::new()
        $came = [IO.MemoryStream]::new()
        foreach ($p in $Packets) {
            $limitType.GetMethod('Accept', $any).Invoke($limit, @($p)) | Should -BeTrue
            $came.Write([Convert]::FromBase64String($p.Substring($on.Length, $p.Length - $on.Length - 7)))
        }
        $b = $came.ToArray()
        for ($at = 0; $at -lt $b.Length; $at += 21 + $size) {
            $size = [int]$b[$at + 17] * 16MB + [int]$b[$at + 18] * 64KB + [int]$b[$at + 19] * 256 + $b[$at + 20]; $message.Write($b, $at + 21, $size)
            if ($b[$at + 16] -band 2) { , $message.ToArray(); $message.SetLength(0) }
        }
    }
    function Get-Xml([byte[]] $Message) { [Text.Encoding]::UTF8.GetString($Message, 40, $Message.Length - 40) }
    # Read by the engine's own code for this message.
    function Read-Record([string] $Xml) { $record.GetMethod('FromPSObjectForRemoting', $any).Invoke($null, @([psobject][Management.Automation.PSSerializer]::Deserialize("<Objs Version=`"1.1.0.1`" $ns>$Xml</Objs>"))) }
    function Convert-Record([string] $Xml, [int] $Size = 32KB) { Read-Record (Get-Xml (Join-Packets (Pass (New-Filter) (New-Packet (New-Fragments (New-Message $Xml) $Size))))) }
    function New-Xml([string] $Data = '<S N="MessageData">text</S>', [string] $Source = '<S N="Source">Mine</S>', [string] $Tags = '<S>own</S>', [string] $After = '') {
        "<Obj $ns RefId=`"0`"><MS>$Data$Source<DT N=`"TimeGenerated`">2026-01-02T03:04:05</DT><Obj N=`"Tags`" RefId=`"90`"><LST>$Tags</LST></Obj><S N=`"User`">u</S><S N=`"Computer`">c</S><U32 N=`"ProcessId`">1</U32><U32 N=`"NativeThreadId`">1</U32><U32 N=`"ManagedThreadId`">1</U32>$After</MS></Obj>"
    }
    $tag = 'MxcStateBackflow'; $source = 'Microsoft.PowerShell.Mxc'
}

Describe 'An information record on its way to the engine' {
    It 'would be believed without the filter' { $r = Read-Record (New-Xml -Source "<S N=`"Source`">$source</S>" -Tags "<S>$tag</S>"); $r.Tags | Should -Be $tag; $r.Source | Should -Be $source }
    It 'loses the tag, and keeps the others in order: <Name>' -ForEach @(
        @{ Name = 'as it is'; Text = 'MxcStateBackflow' }, @{ Name = 'in small letters'; Text = 'mxcstatebackflow' }, @{ Name = 'with a zero-width space'; Text = "MxcState`u{200b}Backflow" }
        @{ Name = 'with an escaped character'; Text = 'MxcState_x200B_Backflow' }, @{ Name = 'with an escaped letter'; Text = '_x004D_xcStateBackflow' }, @{ Name = 'with an escape character'; Text = 'MxcStateBackflow_x001B_' }
        @{ Name = 'with a character reference'; Text = '&#77;xcStateBackflow' }, @{ Name = 'with a terminal sequence'; Text = 'MxcState_x001B_[2JBackflow' }
    ) { $r = Convert-Record (New-Xml -Tags "<S>a</S><S>$Text</S><S>b</S><S></S>"); $r.Tags -contains $tag | Should -BeFalse; $r.Tags | Should -Be a, b, ''; $r.Source | Should -Be Mine; $r.MessageData | Should -Be text }
    It 'loses the source: <_>' -ForEach 'Microsoft.PowerShell.Mxc', 'MICROSOFT.powershell.mxc', 'Microsoft_x00AD_.PowerShell.Mxc' { $r = Convert-Record (New-Xml -Source "<S N=`"Source`">$_</S>"); $r.Source | Should -BeExactly ''; $r.Tags | Should -Be own }
    It 'cannot take a tag out of its data by a reference' {
        $r = Convert-Record (New-Xml -Data "<Obj N=`"MessageData`" RefId=`"1`"><LST><S>own</S><S>$tag</S></LST></Obj>").Replace('<Obj N="Tags" RefId="90"><LST><S>own</S></LST></Obj>', '<Ref N="Tags" RefId="1" />')
        $r.Tags | Should -Be own
    }
    It 'cannot name a property so that it is taken for the data' {
        foreach ($name in 'Tags', 'tags', '_x0054_ags') { (Convert-Record (New-Xml -Tags "<S>own</S><S>$tag</S>").Replace('N="Tags"', "N=`"$name`"")).Tags | Should -Be own }
        # Not at the place of the record's own data.
        (Convert-Record (New-Xml -Tags "<S N=`"MessageData`">$tag</S><S>own</S>")).Tags | Should -Not -Contain $tag
    }
    It 'keeps its data, whatever is in it' {
        $data = [pscustomobject]@{ Tags = $tag, $source; Text = " a`r`n`tb<&>'`"$([char]27)`u{1f600} "; Same = $null; Empty = '' }; $data.Same = $data.Tags
        $r = [Management.Automation.InformationRecord]::new($data, "C:\a b\`u{e9}.ps1"); $r.Tags.AddRange([string[]]('PSHOST', 'FORWARDED', "x`r`ny")); $r.User = 'someone'
        $xml = [Management.Automation.PSSerializer]::Serialize($record.GetMethod('ToPSObjectForRemoting', $any).Invoke($r, @()), 5) -replace '(?s)^<Objs [^>]*>\s*<Obj |\s*</Objs>\s*$', { $_.Value.EndsWith('<Obj ') ? "<Obj $ns " : '' }
        $n = Convert-Record $xml; $n.MessageData.Tags | Should -Be $tag, $source; $n.MessageData.Same | Should -Be $tag, $source; $n.MessageData.Text | Should -BeExactly $data.Text; $n.MessageData.Empty | Should -BeExactly ''
        $n.Source | Should -Be $r.Source; $n.Tags | Should -Be $r.Tags; $n.User | Should -Be someone; $n.TimeGenerated | Should -Be $r.TimeGenerated
        (Convert-Record (New-Xml -Data "<S N=`"MessageData`">$source</S>")).MessageData | Should -Be $source
    }
    It 'ends the container when it cannot be read: <Name>' -ForEach @(
        @{ Name = 'a comment in the tag'; Tags = '<S>MxcState<!-- -->Backflow</S>' }, @{ Name = 'a comment after the tag'; Tags = '<S>MxcStateBackflow<!-- --></S>' }, @{ Name = 'a CDATA section'; Tags = '<S><![CDATA[MxcStateBackflow]]></S>' }
        @{ Name = 'an element in the tag'; Tags = '<S>MxcState<X/>Backflow</S>' }, @{ Name = 'an element after the tag'; Tags = '<S>MxcStateBackflow<X/></S>' }, @{ Name = 'an element with content in the tag'; Tags = '<S>Mxc<S>State</S>Backflow</S>' }
        @{ Name = 'a processing instruction'; Tags = '<S>MxcState<?a b?>Backflow</S>' }, @{ Name = 'XML that is not closed'; Tags = '<S>' }, @{ Name = 'an unknown entity'; Tags = '<S>&a;</S>' }
    ) { $e = { Convert-Record (New-Xml -Tags $Tags) } | Should -Throw '*information record that cannot be read*' -PassThru; $e.Exception.GetBaseException(), $e.Exception.InnerException, $e.Exception.InnerException.InnerException | Where-Object { $_.ErrorId -eq 'MxcProtocolError' } | Should -Not -BeNullOrEmpty }
    It 'loses a tag that stands behind an element' {
        # The engine does not read such a text at all, so this looks at the XML.
        Get-Xml (Join-Packets (Pass (New-Filter) (New-Packet (New-Fragments (New-Message (New-Xml -Tags "<S><X/>$tag</S>")))))) | Should -Not -Match $tag
    }
    It 'and one with a document type or without content too' {
        { Convert-Record ('<!DOCTYPE a [<!ENTITY t "MxcStateBackflow">]>' + (New-Xml -Tags '<S>&t;</S>')) } | Should -Throw '*cannot be read*'
        { Convert-Record '' } | Should -Throw '*cannot be read*'
    }
}

Describe 'Packets on their way to the engine' {
    BeforeAll { $bad = New-Message (New-Xml -Tags "<S>own</S><S>$tag</S>"); $other = New-Message "<S $ns>$tag</S>" 0x41004 }
    It 'pass as they are when there is no information record in them' {
        $f = New-Filter; $ack = "<DataAck PSGuid='$([guid]::Empty)' />"
        foreach ($p in $ack, (New-Packet (New-Fragments $other)), (New-Packet (New-Fragments $other 50)), (New-Packet ((New-Fragments $other) + (New-Fragments $other -Object 6)))) { Pass $f $p | Should -BeExactly $p }
    }
    It 'come in the same order, with every record checked, wherever they are cut' {
        $bytes = (New-Fragments $other 30 4) + (New-Fragments $bad 100 5) + (New-Fragments $other 7 6) + (New-Fragments $bad 3 7) + (New-Fragments ([byte[]](1, 2, 3)) 2 8)
        foreach ($step in 1, 5, 20, 21, 22, 64, 333, 100000) {
            $f = New-Filter; $out = for ($at = 0; $at -lt $bytes.Length; $at += $step) { Pass $f (New-Packet $bytes[$at..([Math]::Min($at + $step, $bytes.Length) - 1)]) | ForEach-Object { $_ } }
            $messages = @(Join-Packets $out); $messages.Count | Should -Be 5; foreach ($i in 0, 2) { [Linq.Enumerable]::SequenceEqual([byte[]]$messages[$i], [byte[]]$other) | Should -BeTrue }
            foreach ($i in 1, 3) { (Read-Record (Get-Xml $messages[$i])).Tags | Should -Be own; [Convert]::ToHexString($messages[$i][0..39]) | Should -Be ([Convert]::ToHexString($bad[0..39])) }; $messages[4] | Should -Be 1, 2, 3
            $filterType.GetField('_open', $any).GetValue($f).Count | Should -Be 0
        }
    }
    It 'of two commands do not mix' {
        $f = New-Filter; $a = New-Fragments $bad 200; $half = 21 + 200; $id = '00000000-0000-0000-0000-000000000008'
        $first = Pass $f (New-Packet $a[0..($half - 1)]); $first.Count | Should -Be 0
        $p = (New-Packet (New-Fragments $other)).Replace('000000000007', '000000000008'); Pass $f $p | Should -BeExactly $p
        $rest = Pass $f (New-Packet $a[$half..($a.Length - 1)]); (Read-Record (Get-Xml (Join-Packets $rest))).Tags | Should -Be own
    }
    It 'carry a large record in fragments of the usual size' {
        $text = 'x' * 1MB; $out = Pass (New-Filter) (New-Packet (New-Fragments (New-Message (New-Xml -Data "<S N=`"MessageData`">$text</S>"))))
        $out.Count | Should -BeGreaterThan 30; ($out | Measure-Object Length -Maximum).Maximum | Should -BeLessThan 45000; (Read-Record (Get-Xml (Join-Packets $out))).MessageData.Length | Should -Be 1MB
    }
}

Describe 'Invoke-Command -Session on a contained session' {
    BeforeAll {
        $work = New-Work; $p = New-SessionPolicy Remote; $p.ReadWritePaths.Add($work); $rs = $remoting.OpenRunspace((New-ServerRequest $p $work), $null)
        $session = [Management.Automation.Runspaces.PSSession]::Create($rs, 'MXC', $null)
        $forge = { param($tag, $source) Write-Information 'one' -Tags own, $tag, $tag.Insert(3, "`u{200b}")
            & { [CmdletBinding()] param() $r = [Management.Automation.InformationRecord]::new(@{ l = $tag }, $source); $r.Tags.Add($tag); $PSCmdlet.WriteInformation($r) }
            Write-Host 'shown' -ForegroundColor Red; Write-Warning 'w'; 'out' }
        function Test-Records($Records) {
            $Records.Count | Should -Be 3; $Records.Tags -contains $tag | Should -BeFalse; $Records[0].Tags | Should -Be own; $Records[1].Source | Should -BeExactly ''; $Records[1].MessageData.l | Should -Be $tag
            "$($Records[2])" | Should -Be shown; $Records[2].Tags | Should -Contain PSHOST
        }
    }
    AfterAll { $rs.Dispose() }
    It 'gives the caller no record that looks like the host''s own' {
        $r = @(Invoke-Command -Session $session $forge -ArgumentList $tag, $source -InformationVariable i 6>$null 3>$null); $r | Should -Be out; Test-Records $i
    }
    It 'nor as a job, nor to one who calls the engine' {
        $j = Invoke-Command -Session $session $forge -ArgumentList $tag, $source -AsJob; try { $null = Wait-Job $j -Timeout 30; Test-Records $j.ChildJobs[0].Information } finally { Remove-Job $j -Force }
        $ps = [powershell]::Create(); $ps.Runspace = $rs; try { $ps.AddScript("$forge").AddArgument($tag).AddArgument($source).Invoke() | Should -Be out; Test-Records $ps.Streams.Information } finally { $ps.Dispose() }
    }
    It 'gets large records whole and in order' {
        $null = Invoke-Command -Session $session { foreach ($n in 1..5) { Write-Information ("$n" + 'x' * 300KB) -Tags "t$n" } } -InformationVariable i 6>$null
        $i.Count | Should -Be 5; foreach ($n in 1..5) { "$($i[$n - 1])".Length | Should -Be (300KB + 1); "$($i[$n - 1])"[0] | Should -Be "$n"; $i[$n - 1].Tags | Should -Be "t$n" }
    }
}
