BeforeAll {
    . "$PSScriptRoot/Helpers.ps1"
    Set-TestStore (New-TestRoot store)
    $script:root = New-TestRoot volumes
}

# .NET takes the '\\?\' off a junction's target, so one that names a volume or a device looks like a relative name.
# Windows follows a junction to a volume, and anyone who can write a folder can make one.
Describe 'A junction that names a volume or a device (Windows: only Windows has junctions)' -Skip:(-not $IsWindows) {
    BeforeAll {
        # mklink refuses most device paths, so the reparse data is written directly, as contained code could.
        Add-Type -Namespace MxcPolicyTest -Name Junction -MemberDefinition @'
[DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
static extern Microsoft.Win32.SafeHandles.SafeFileHandle CreateFileW(string n, uint a, uint s, IntPtr sec, uint c, uint f, IntPtr t);
[DllImport("kernel32.dll", SetLastError = true)]
static extern bool DeviceIoControl(Microsoft.Win32.SafeHandles.SafeFileHandle h, uint code, byte[] i, int il, byte[] o, int ol, out int r, IntPtr ov);
public static void Create(string path, string target) {
    System.IO.Directory.CreateDirectory(path);
    var name = System.Text.Encoding.Unicode.GetBytes(target);
    var data = new byte[16 + name.Length + 4];
    BitConverter.GetBytes(0xA0000003u).CopyTo(data, 0);
    BitConverter.GetBytes((ushort)(data.Length - 8)).CopyTo(data, 4);
    BitConverter.GetBytes((ushort)name.Length).CopyTo(data, 10);
    BitConverter.GetBytes((ushort)(name.Length + 2)).CopyTo(data, 12);
    name.CopyTo(data, 16);
    using (var handle = CreateFileW(path, 0x40000000, 7, IntPtr.Zero, 3, 0x02200000, IntPtr.Zero)) {
        int written;
        if (!DeviceIoControl(handle, 0x000900A4, data, data.Length, null, 0, out written, IntPtr.Zero))
            throw new System.ComponentModel.Win32Exception();
    }
}
'@
        $script:junctions = [Collections.Generic.List[string]]::new()
        function New-Junction([string] $Path, [string] $Target) {
            [MxcPolicyTest.Junction]::Create($Path, $Target)
            $junctions.Add($Path)
            $Path
        }
        $script:work = New-Folder "$root/work"
        $script:secret = New-Folder "$root/secret"
        Set-Content "$secret/key" 'k'
        # '\??\Volume{...}\', the name of the disk the tests are on.
        $drive = [IO.Path]::GetPathRoot($root)
        $script:volume = (mountvol $drive /L).Trim() -replace '^\\\\\?\\', '\??\'
        $script:byVolume = New-Junction "$work/volume" ($volume + $secret.Substring($drive.Length))
        # A device that would be a server, under an address set aside for documentation.
        $script:byDevice = New-Junction "$work/device" '\??\GLOBALROOT\Device\Mup\192.0.2.1\share'

        function Update-Quietly($Resource, $Access, $Policy = (New-MxcPolicy)) {
            $w = @()
            $denial = [Microsoft.PowerShell.Mxc.MxcDenial]::new($Resource, 'file', $Access, 1, $null)
            $new = $denial | Update-MxcPolicy $Policy -WarningVariable w -WarningAction SilentlyContinue
            [pscustomobject]@{ Policy = $new; Warnings = "$($w | ForEach-Object Message)" }
        }
    }

    # Here and not at the end of the file: Pester empties TestDrive after this, and fails listing a device junction.
    AfterAll {
        foreach ($junction in $junctions) { [IO.Directory]::Delete($junction) }
    }

    It 'is one that Windows follows' {
        Get-Content "$byVolume/key" | Should -Be k
    }
    It 'is followed to the folder that a volume name leads to, so a deny there holds' {
        $policy = New-MxcPolicy | Add-MxcFileRule -ReadOnly $work -Deny $secret
        $r = Update-Quietly "$byVolume/key" write $policy
        $r.Policy.ReadWritePaths.Count | Should -Be 0
        $r.Warnings | Should -Match 'the policy denies it'
    }
    It 'grants by its real name what a denial names through it' {
        $r = Update-Quietly "$byVolume/key" read
        @($r.Policy.ReadOnlyPaths) | Should -Be @(Join-Path $secret key)
    }
    It 'to a whole volume is a link to a volume root' {
        # No such junction is made: one left behind would let a cleanup tool delete everything on the disk. The module
        # is asked what that target means, and is then given the answer for a path where there is nothing.
        $lookups = [Microsoft.PowerShell.Mxc.MergeMxcPolicyCommand].Assembly.GetType('Microsoft.PowerShell.Mxc.LinkLookups', $true)
        $all = [IO.Path]::Combine($root, 'all')
        $answer = $lookups.GetMethod('Named', [Reflection.BindingFlags]'NonPublic,Static').Invoke($null, [object[]]@($all, [string] $volume))
        $answer.Item2 | Should -Be ([IO.Path]::GetPathRoot($root))

        Invoke-WithPretendLink $all $answer.Item2 {
            { New-MxcPolicy | Add-MxcFileRule -ReadOnly $all } | Should -Throw '*link to a volume root*'
        }
        $all | Should -Not -Exist
    }
    It 'that names a device is not looked into' {
        $r = Update-Quietly "$byDevice/x" read
        $r.Policy.ReadOnlyPaths.Count | Should -Be 0
        $r.Warnings | Should -Match 'not looked into'
    }
    It 'that names a device is reported at launch as a path that cannot be followed' {
        $policy = New-MxcPolicy | Add-MxcFileRule -ReadOnly "$byDevice/x"
        @($Service.GetEnforcementGaps($policy).Field) | Should -Contain 'filesystem.readonlyPaths'
    }
}
