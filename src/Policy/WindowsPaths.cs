using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;

namespace Microsoft.PowerShell.Mxc;

/// <summary>
/// The other names Windows gives a folder: 8.3 short names, subst drives and mapped drives. Call only on Windows.
/// </summary>
internal static class WindowsPaths
{
    private const int FileNotFound = 2, PathNotFound = 3;

    /// <summary>
    /// The path with its last name in full. A path that does not exist is returned as it is; null when it cannot be told.
    /// </summary>
    public static string? LongName(string path)
    {
        var buffer = new char[32768];
        var length = GetLongPathName(path, buffer, buffer.Length);
        if (length > 0 && length < buffer.Length) return new string(buffer, 0, length);
        return Marshal.GetLastWin32Error() is FileNotFound or PathNotFound ? path : null;
    }

    /// <summary>
    /// True when Windows names what this path opens exactly as the path does. Then no part of it is a junction, a
    /// symbolic link, a subst drive or a short name, and one open has said what a walk asks folder by folder. False
    /// says nothing: not there, not readable, another spelling or another name.
    /// </summary>
    public static bool IsOwnName(string path)
    {
        const uint ShareAll = 7, OpenExisting = 3;
        // Backup semantics opens folders. Anonymous: should a link lead to a pipe, its server cannot act as us.
        const uint BackupSemantics = 0x02000000, AnonymousOnly = 0x00100000;
        const string Prefix = @"\\?\";
        // No access is asked for. Links are followed, so that the name is that of where they lead.
        using var handle = CreateFile(path, 0, ShareAll, 0, OpenExisting, BackupSemantics | AnonymousOnly, 0);
        if (handle.IsInvalid) return false;
        var name = new char[Prefix.Length + path.Length + 1];
        // Compared exactly, so that another spelling is walked, which settles what it is.
        return GetFinalPathNameByHandle(handle, name, name.Length, 0) == Prefix.Length + path.Length
            && name.AsSpan(0, Prefix.Length).SequenceEqual(Prefix) && name.AsSpan(Prefix.Length, path.Length).SequenceEqual(path);
    }

    /// <summary>
    /// The full target of a junction or symbolic link as the link holds it, such as '\??\Volume{...}\folder';
    /// <paramref name="target"/> is null for a relative symbolic link. False when the link cannot be read.
    /// </summary>
    public static bool TryAbsoluteTarget(string link, out string? target)
    {
        const uint ShareAll = 7, OpenExisting = 3, BackupSemantics = 0x02000000, OpenLinkItself = 0x00200000;
        const uint GetReparsePoint = 0x000900A8, MountPoint = 0xA0000003, SymbolicLink = 0xA000000C;
        const int RelativeFlag = 1;
        target = null;
        using var handle = CreateFile(link, 0, ShareAll, 0, OpenExisting, BackupSemantics | OpenLinkItself, 0);
        var data = new byte[16 * 1024];
        if (handle.IsInvalid || !DeviceIoControl(handle, GetReparsePoint, 0, 0, data, data.Length, out var read, 0) || read < 16)
            return false;

        // The tag, then where the name the system follows starts and ends in the text after the header.
        var tag = BitConverter.ToUInt32(data, 0);
        if (tag != MountPoint && tag != SymbolicLink) return false;
        if (tag == SymbolicLink && (BitConverter.ToInt32(data, 16) & RelativeFlag) != 0) return true;
        var start = (tag == MountPoint ? 16 : 20) + BitConverter.ToUInt16(data, 8);
        var length = BitConverter.ToUInt16(data, 10);
        if (start + length > read) return false;
        target = System.Text.Encoding.Unicode.GetString(data, start, length);
        return true;
    }

    /// <summary>Where a volume such as '\\?\Volume{...}\' is mounted: its drive letter first. Null when it cannot be told.</summary>
    public static string? VolumeMount(string volume)
    {
        var buffer = new char[32768];
        if (!GetVolumePathNamesForVolumeName(volume, buffer, buffer.Length, out _)) return null;
        var names = new string(buffer).Split('\0', StringSplitOptions.RemoveEmptyEntries);
        return names.FirstOrDefault(n => n.Length == 3) ?? names.FirstOrDefault();
    }

    /// <summary>The folder a subst drive such as 'X:' stands for, or null when it is not one.</summary>
    public static string? SubstTarget(string drive)
    {
        var buffer = new char[32768];
        if (QueryDosDevice(drive, buffer, buffer.Length) == 0) return null;
        var target = new string(buffer, 0, Math.Max(0, Array.IndexOf(buffer, '\0')));
        const string Alias = @"\??\", Share = @"UNC\";
        if (!target.StartsWith(Alias, StringComparison.Ordinal)) return null;
        target = target[Alias.Length..];
        if (target.StartsWith(Share, StringComparison.OrdinalIgnoreCase)) return @"\\" + target[Share.Length..];
        if (target.Length < 2 || target[1] != ':') return null;
        return target.Length == 2 ? target + @"\" : target;
    }

    /// <summary>The share a mapped drive such as 'Z:' is connected to, or null when it cannot be found.</summary>
    public static string? MappedShare(string drive)
    {
        var buffer = new char[32768];
        var length = buffer.Length;
        if (WNetGetConnection(drive, buffer, ref length) != 0) return null;
        var end = Array.IndexOf(buffer, '\0');
        return end > 0 ? new string(buffer, 0, end) : null;
    }

    [DllImport("kernel32.dll", EntryPoint = "CreateFileW", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern SafeFileHandle CreateFile(string name, uint access, uint share, nint security, uint disposition, uint flags, nint template);

    [DllImport("kernel32.dll", EntryPoint = "GetFinalPathNameByHandleW", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern int GetFinalPathNameByHandle(SafeFileHandle file, [Out] char[] path, int length, uint flags);

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool DeviceIoControl(SafeFileHandle device, uint code, nint input, int inputLength, [Out] byte[] output,
        int outputLength, out int returned, nint overlapped);

    [DllImport("kernel32.dll", EntryPoint = "GetVolumePathNamesForVolumeNameW", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern bool GetVolumePathNamesForVolumeName(string volume, [Out] char[] names, int length, out int needed);

    [DllImport("kernel32.dll", EntryPoint = "GetLongPathNameW", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern int GetLongPathName(string shortPath, [Out] char[] longPath, int length);

    [DllImport("kernel32.dll", EntryPoint = "QueryDosDeviceW", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern int QueryDosDevice(string device, [Out] char[] target, int length);

    [DllImport("mpr.dll", EntryPoint = "WNetGetConnectionW", CharSet = CharSet.Unicode)]
    private static extern int WNetGetConnection(string localName, [Out] char[] remoteName, ref int length);
}
