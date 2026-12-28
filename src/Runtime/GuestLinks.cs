using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;

namespace Microsoft.PowerShell.Mxc.Runtime;

/// <summary>
/// A Linux guest that may write a folder of this machine can leave a symbolic link there that leads out of it
/// (docs/design.md D61). Windows programs don't follow that kind of link, but WSL does. After the guest has ended, the
/// links it made or changed that lead outside their grant are deleted. Nothing protects them while it still runs.
/// </summary>
internal sealed partial class GuestLinks
{
    private const string Device = @"\\?\";
    private readonly MxcPolicy _policy;
    private readonly List<string> _roots;
    private readonly Dictionary<string, string> _before = new(StringComparer.Ordinal);

    private GuestLinks(MxcPolicy policy, List<string> roots)
    {
        (_policy, _roots) = (policy, roots);
        foreach (var root in roots)
            foreach (var (path, target) in Links(root, unread: null)) _before[path] = target;
    }

    /// <summary>Null when a launch under this policy can leave no such link. Taken before the launch.</summary>
    internal static GuestLinks? Watch(MxcPolicy policy)
    {
        if (!OperatingSystem.IsWindows() || !(Is(policy, "microvm") || Is(policy, "wslc"))) return null;
        // A grant inside another is looked at with the wider one, which a link may lead around in.
        var roots = new List<string>();
        foreach (var path in policy.ReadWritePaths.Where(Path.IsPathFullyQualified).Select(p => Path.TrimEndingDirectorySeparator(Path.GetFullPath(p))).OrderBy(p => p.Length))
            if (Directory.Exists(path) && !roots.Any(r => path.Equals(r, StringComparison.OrdinalIgnoreCase)
                    || path.StartsWith(Path.EndsInDirectorySeparator(r) ? r : r + '\\', StringComparison.OrdinalIgnoreCase)))
                roots.Add(path);
        return roots.Count == 0 ? null : new GuestLinks(policy, roots);

        static bool Is(MxcPolicy p, string name) => p.Containment.Equals(name, StringComparison.OrdinalIgnoreCase);
    }

    /// <summary>Deletes what the guest left that leads out, and says what was done.</summary>
    internal IReadOnlyList<string> RemoveEscaping()
    {
        const int Listed = 20;
        var said = new List<string>();
        var more = 0;
        void Say(string text) { if (said.Count < Listed) said.Add(text); else more++; }

        foreach (var root in _roots)
        {
            var unread = new List<string>();
            foreach (var (path, target) in Links(root, unread))
            {
                if (_before.TryGetValue(path, out var was) && was == target) continue;
                var folder = Path.GetDirectoryName(Shown(path))!;
                if (Stays(Path.GetRelativePath(root, folder), target)) continue;
                try
                {
                    File.Delete(path);
                    Say($"Removed the link '{Shown(path)}' -> '{target}', which the contained program left under policy '{_policy}': it leads outside the " +
                        "folder the program may write, so something on this computer could follow it to a file that was not granted. " +
                        "A link that is relative and stays inside that folder is kept.");
                }
                catch (Exception e) when (e is IOException or UnauthorizedAccessException)
                {
                    Say($"The link '{Shown(path)}' -> '{target}', left under policy '{_policy}', leads outside its folder and could not be removed: " +
                        $"{e.Message} Delete it before anything reads or writes there.");
                }
            }
            foreach (var folder in unread)
                Say($"The folder '{Shown(folder)}' could not be checked for links that the contained program left (policy '{_policy}', filesystem.readwritePaths). " +
                    "Look there for links before anything reads or writes it.");
        }
        if (more > 0) said.Add($"{more} more links or folders under policy '{_policy}' are not listed here.");
        return said;
    }

    /// <summary>
    /// Whether a link in <paramref name="folder"/>, relative to its grant, cannot lead out of the grant. '..' is taken
    /// only before the first name, because after a name it would climb from wherever that name leads.
    /// </summary>
    internal static bool Stays(string folder, string target)
    {
        if (target.Length == 0 || target[0] is '/' or '\\' || target.Contains(':')) return false;
        var depth = folder == "." ? 0 : folder.Split('\\', '/').Length;
        var named = false;
        foreach (var part in target.Split('/', '\\'))
        {
            if (part is "" or ".") continue;
            if (part != "..") named = true;
            else if (named || --depth < 0) return false;
        }
        return true;
    }

    private static string Shown(string path) => path.StartsWith(Device, StringComparison.Ordinal) ? path[Device.Length..] : path;

    /// <summary>The Linux links under a folder, without going into any link.</summary>
    private static IEnumerable<(string Path, string Target)> Links(string root, List<string>? unread)
    {
        var all = new EnumerationOptions { AttributesToSkip = 0, IgnoreInaccessible = false };
        var folders = new Stack<string>();
        // With the device prefix, names are taken as they are: long ones, and ones ending in a dot or a space.
        folders.Push(root.StartsWith(@"\\", StringComparison.Ordinal) ? root : Device + root);
        while (folders.TryPop(out var folder))
        {
            FileSystemInfo[] entries;
            try { entries = new DirectoryInfo(folder).GetFileSystemInfos("*", all); }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException) { unread?.Add(folder); continue; }
            foreach (var entry in entries)
            {
                if ((entry.Attributes & FileAttributes.ReparsePoint) != 0)
                {
                    if (LinuxTarget(entry.FullName) is { } target) yield return (entry.FullName, target);
                }
                else if (entry is DirectoryInfo) folders.Push(entry.FullName);
            }
        }
    }

    /// <summary>What a link of WSL's kind holds, or null for anything else.</summary>
    private static string? LinuxTarget(string path)
    {
        const uint ShareAll = 7, OpenExisting = 3, BackupSemantics = 0x02000000, OpenLinkItself = 0x00200000;
        const uint GetReparsePoint = 0x000900A8, LinuxSymbolicLink = 0xA000001D;
        using var handle = CreateFile(path, 0, ShareAll, 0, OpenExisting, BackupSemantics | OpenLinkItself, 0);
        var data = new byte[16 * 1024];
        if (handle.IsInvalid || !DeviceIoControl(handle, GetReparsePoint, 0, 0, data, data.Length, out var read, 0) || read < 8
            || BitConverter.ToUInt32(data, 0) != LinuxSymbolicLink) return null;
        // The tag and length, then a version of four bytes and the target in UTF-8.
        var length = BitConverter.ToUInt16(data, 4) - 4;
        return length > 0 && 12 + length <= read ? System.Text.Encoding.UTF8.GetString(data, 12, length) : "";
    }

    [DllImport("kernel32.dll", EntryPoint = "CreateFileW", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern SafeFileHandle CreateFile(string name, uint access, uint share, nint security, uint disposition, uint flags, nint template);

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool DeviceIoControl(SafeFileHandle device, uint code, nint input, int inputLength, [Out] byte[] output,
        int outputLength, out int returned, nint overlapped);
}

/// <summary>A contained process whose links are cleared away once it has ended, before its end is told.</summary>
internal sealed class LinkGuardedProcess : IMxcProcess
{
    private readonly IMxcProcess _inner;
    private readonly GuestLinks _links;
    private readonly object _lock = new();
    private IReadOnlyList<string>? _warnings;
    private Task<int>? _exit;

    internal LinkGuardedProcess(IMxcProcess inner, GuestLinks links) => (_inner, _links) = (inner, links);

    public int Id => _inner.Id;
    public Stream? StandardInput => _inner.StandardInput;
    public Stream? StandardOutput => _inner.StandardOutput;
    public Stream? StandardError => _inner.StandardError;
    public IReadOnlyList<string> Warnings => _warnings ?? (IReadOnlyList<string>)Array.Empty<string>();

    public bool HasExited
    {
        get
        {
            if (!_inner.HasExited) return false;
            Clear();
            return true;
        }
    }

    public Task<int> WaitForExitAsync(CancellationToken cancellationToken = default)
    {
        Task<int> exit;
        lock (_lock) exit = _exit ??= WaitAsync();
        return exit.WaitAsync(cancellationToken);
    }

    private async Task<int> WaitAsync()
    {
        try { return await _inner.WaitForExitAsync(CancellationToken.None).ConfigureAwait(false); }
        finally { if (_inner.HasExited) Clear(); }
    }

    private void Clear()
    {
        lock (_lock) _warnings ??= _links.RemoveEscaping();
    }

    public void Kill() => _inner.Kill();
    public IReadOnlyList<MxcDenial> GetDenials() => _inner.GetDenials();

    public void Dispose()
    {
        // It ends the container first.
        _inner.Dispose();
        Clear();
    }
}
