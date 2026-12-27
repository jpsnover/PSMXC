# A copy that is passed back to its session becomes the original again. Real containers.
BeforeAll {
    . "$PSScriptRoot/Helpers.ps1"; $Handles = Join-Path $PSScriptRoot Modules Handles Handles.psm1; $s = New-TestSession -Module $Handles
    function Get-FromIt([string] $Command, [hashtable] $With = @{}) { Get-Output $s (New-Stage $Command $With Handles) }
    function Send-ToIt([string] $Command, $In, [hashtable] $With = @{}, $To = $s) { Get-Output $To (New-Stage $Command $With Handles) -In @(, $In) }
}
AfterAll { $s.Dispose() }

Describe 'A copy that is passed back' {
    It 'is the original again, with its methods and private state' {
        $h = Get-FromIt Get-Handle; $h.PSObject.TypeNames[0] | Should -Be Deserialized.Handle
        Send-ToIt Use-Handle $h | Should -Be 'h used 1'; Send-ToIt Use-Handle $h | Should -Be 'h used 2'
    }
    It 'binds to a parameter of its own type' { Send-ToIt Use-Typed (Get-FromIt Get-Handle) | Should -Be 'h used 1' }
    It 'is the original as an argument, and in a list' {
        $a, $b = Get-FromIt Get-Handle @{ Name = 'a', 'b' }
        Get-Output $s (New-Stage Use-Handle @{ InputObject = $a } Handles) | Should -Be 'a used 1'
        Get-Output $s (New-Stage Use-Handle @{ More = @($b, 'text', $a) } Handles) | Should -Be 'b used 1', 'copy ', 'a used 2'
    }
    It 'is a live stream again' { $x = Get-FromIt Get-Stream; Send-ToIt Read-Stream $x | Should -Be 1; Send-ToIt Read-Stream $x | Should -Be 2 }
    It 'is the original for common objects: <Command>' -ForEach @(
        @{ Command = 'Get-Item'; With = @{ Path = $PSHOME }; Kind = 'DirectoryInfo' }, @{ Command = 'Get-Process'; With = @{ Name = 'pwsh' }; Kind = 'Process' }
        @{ Command = 'Get-Command'; With = @{ Name = 'Get-Item' }; Kind = 'CmdletInfo' }, @{ Command = 'Get-Variable'; With = @{ Name = 'Host' }; Kind = 'PSVariable' }
        @{ Command = 'Select-Xml'; With = @{ Content = '<a><b/></a>'; XPath = '//b' }; Kind = 'SelectXmlInfo' }
    ) { Send-ToIt Get-Kind @(Get-Output $s (New-Stage $Command $With ''))[0] | Should -BeLike "*$Kind" }
    It 'is known by what a variable keeps of it: <_>' -ForEach 'table', 'unwrapped table' {
        $t = Get-FromIt Get-Table; if ($_ -like 'unwrapped*') { $t = $t.PSObject.BaseObject }
        Get-Output $s (New-Stage Test-Table @{ Table = $t } Handles) | Should -BeTrue
    }
    It 'shows no trace of it' {
        $h = Get-FromIt Get-Bag; $h.PSObject.Properties.Name | Should -Be Name; ($h | Get-Member -Force -MemberType NoteProperty).Name | Should -Be Name
        $h | ConvertTo-Json -Compress | Should -Be '{"Name":"bag"}'
    }
    It 'is told apart from what is written beside it' {
        $out = @((Invoke-Stage $s (New-Stage Get-Mixed @{} Handles)) | Where-Object Kind -eq Output).Data; $out.Count | Should -Be 5
        Send-ToIt Use-Handle $out[3] | Should -Be 'mixed used 1'; Send-ToIt Use-Handle $out[4] | Should -Be 'second used 1'
    }
}

Describe 'A copy that was changed here' {
    It 'keeps the change and is not exchanged: <_>' -ForEach @(
        { $h.Name = 'mine' }, { $h.Inner.a = 2 }, { $h.Inner.list[1] = 5 }, { $h.Inner.Add('b', 1) }, { $h | Add-Member Extra 1 }
        { $h | Add-Member ScriptProperty Bad { throw 'must not run' } }, { $h.PSObject.TypeNames.Insert(0, 'Mine') }
    ) {
        $h = Get-FromIt Get-Handle; . $_
        Send-ToIt Use-Handle $h | Should -Be "copy $($h.Name)"
    }
    It 'is the original once the change is undone' { $h = Get-FromIt Get-Handle; $h.Name = 'x'; $h.Name = 'h'; Send-ToIt Use-Handle $h | Should -Be 'h used 1' }
    It 'is a copy too when another object was made from it' { Send-ToIt Use-Handle (Get-FromIt Get-Handle | Select-Object *) | Should -Be 'copy h' }
}

Describe 'The table of originals' {
    It 'means nothing to another session' {
        $h = Get-FromIt Get-Handle; $other = New-TestSession -Module $Handles
        try { $null = Get-Output $other (New-Stage Get-Handle @{ Name = 1..50 } Handles); Send-ToIt Use-Handle $h -To $other | Should -Be 'copy h' } finally { $other.Dispose() }
    }
    It 'stays right when an object fails halfway' {
        # Its first half still arrives, and must not be taken for the object that is written next.
        $all = @(Invoke-Stage $s (New-Stage Get-Bad @{} Handles) | Where-Object Kind -eq Output).Data; $all[0].Name | Should -Be before; $all.Count | Should -Be 2
        $next = Get-FromIt Get-Handle @{ Name = 'next', 'last' }
        Send-ToIt Use-Handle $all[1] | Should -BeLike 'copy*'; Send-ToIt Use-Handle $all[0] | Should -Be 'before used 1'
        Send-ToIt Use-Handle $next[0] | Should -Be 'next used 1'; Send-ToIt Use-Handle $next[1] | Should -Be 'last used 1'
    }
    It 'survives an interrupted command' {
        $h = Get-FromIt Get-Handle; $i = Start-Stage $s (New-Stage Wait-Handle @{} Handles); $r = $null; $null = $i.TryRead([ref] $r, 20000)
        $i.Stop(); $null = Read-All $i 20; $i.Dispose()
        Send-ToIt Use-Handle $r.Data | Should -Be 'waiting used 1'; Send-ToIt Use-Handle $h | Should -Be 'h used 1'; Send-ToIt Use-Handle (Get-FromIt Get-Handle) | Should -Be 'h used 1'
    }
    It 'lets go of the least recently used, and then the copy is used' {
        $old, $used = Get-FromIt Get-Handle @{ Name = 'old', 'used' }
        $i = Start-Stage $s (New-Stage Get-Many @{ Count = 9990 } Handles); $null = Read-All $i; $i.Dispose()
        Send-ToIt Use-Handle $used | Should -Be 'used used 1'
        $i = Start-Stage $s (New-Stage Get-Many @{ Count = 100 } Handles); $null = Read-All $i; $i.Dispose()
        Send-ToIt Use-Handle $old | Should -Be 'copy old'; Send-ToIt Use-Handle $used | Should -Be 'used used 2'
    }
}

Describe 'What becomes a .NET object here' {
    BeforeAll {
        # A converter the user's own modules registered, as a gadget would need it.
        Add-Type 'using System; using System.Management.Automation; public class MxcTestTarget { public static int Made; public string Value { get; set; } public MxcTestTarget() { Made++; } }
            public class MxcTestConverter : PSTypeConverter { public static int Ran; public override bool CanConvertFrom(object s, Type t) { Ran++; return true; } public override object ConvertFrom(object s, Type t, IFormatProvider f, bool i) { Ran++; return new MxcTestTarget(); } public override bool CanConvertTo(object s, Type t) => false; public override object ConvertTo(object s, Type t, IFormatProvider f, bool i) => null; }'
        Update-TypeData -TypeName Deserialized.MxcTestTarget -TargetTypeForDeserialization MxcTestTarget -Force; Update-TypeData -TypeName MxcTestTarget -TypeConverter MxcTestConverter -Force
        function Assert-Data([object[]] $Out) {
            $Out[0].PSObject.BaseObject | Should -BeOfType Management.Automation.PSCustomObject; $Out[0].Value | Should -Be x; [MxcTestTarget]::Made + [MxcTestConverter]::Ran | Should -Be 0
            $Out[1] | Should -BeOfType ipaddress; $Out[2] | Should -BeOfType version; $Out[3] | Should -BeOfType hashtable
        }
    }
    AfterAll { Remove-TypeData Deserialized.MxcTestTarget, MxcTestTarget -ErrorAction Ignore }
    It 'is only what the engine itself converts, in a session' { Assert-Data (Get-FromIt Get-Convertible) }
    It 'is only what the engine itself converts, in ordinary remoting' {
        $work = New-Work; $p = New-SessionPolicy; $p.ReadWritePaths.Add($work); $rs = $remoting.OpenRunspace((New-ServerRequest $p $work), $null)
        try { $ps = [powershell]::Create(); $ps.Runspace = $rs; Assert-Data $ps.AddCommand('Import-Module').AddParameter('Name', $Handles).AddStatement().AddCommand('Get-Convertible').Invoke() } finally { $rs.Dispose() }
    }
}
