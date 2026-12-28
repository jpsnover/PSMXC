using System.Text.RegularExpressions;

namespace Microsoft.PowerShell.Mxc;

public enum MxcPolicyScope { CurrentUser, AllUsers }

/// <summary>Named policies: <c>name.mxc.json</c> and <c>name.mxc.ps.json</c> in a per-user or per-machine folder.</summary>
internal static partial class PolicyStore
{
    private const string Extension = ".mxc.json";

    // Test seams, set by reflection. Not environment variables: nothing outside the process may move the machine store.
    internal static string? UserRootOverride { get; set; }
    internal static string? MachineRootOverride { get; set; }

    // \z, not $: '$' also matches before a final line break.
    [GeneratedRegex(@"^[A-Za-z0-9_]([A-Za-z0-9._-]{0,62}[A-Za-z0-9_-])?\z")]
    private static partial Regex ValidName();

    [GeneratedRegex(@"^(CON|PRN|AUX|NUL|COM\d|LPT\d)(\.|$)", RegexOptions.IgnoreCase)]
    private static partial Regex ReservedName();

    public static bool IsName(string text) =>
        ValidName().IsMatch(text) && !ReservedName().IsMatch(text) && !text.EndsWith(".json", StringComparison.OrdinalIgnoreCase);

    public static string Root(MxcPolicyScope scope) =>
        (scope == MxcPolicyScope.CurrentUser ? UserRootOverride : MachineRootOverride)
        ?? Root(scope, Backends.Current, Environment.GetEnvironmentVariable, Environment.GetFolderPath);

    internal static string Root(MxcPolicyScope scope, MxcPlatform platform,
        Func<string, string?> variable, Func<Environment.SpecialFolder, string> folder)
    {
        string Home() => variable("HOME") is { Length: > 0 } h ? h : folder(Environment.SpecialFolder.UserProfile);
        if (scope == MxcPolicyScope.AllUsers)
        {
            return platform switch
            {
                // Program Files is writable by administrators only; ProgramData lets any user create folders.
                MxcPlatform.Windows => Path.Combine(folder(Environment.SpecialFolder.ProgramFiles), "PowerShell", "MxcPolicies"),
                MxcPlatform.MacOS => Path.Combine("/Library", "Application Support", "PowerShell", "MxcPolicies"),
                _ => Path.Combine("/etc", "powershell", "MxcPolicies"),
            };
        }
        switch (platform)
        {
            case MxcPlatform.Windows:
                var local = variable("LOCALAPPDATA") is { Length: > 0 } l ? l : folder(Environment.SpecialFolder.LocalApplicationData);
                return Path.Combine(local, "PowerShell", "MxcPolicies");
            case MxcPlatform.MacOS:
                return Path.Combine(Home(), "Library", "Application Support", "PowerShell", "MxcPolicies");
            default:
                var config = variable("XDG_CONFIG_HOME") is { } x && x.StartsWith('/') ? x : Path.Combine(Home(), ".config");
                return Path.Combine(config, "powershell", "MxcPolicies");
        }
    }

    public static string NameOf(string file) => System.IO.Path.GetFileName(file)[..^Extension.Length];

    /// <summary>Names in one scope with their files.</summary>
    public static IEnumerable<(string Name, string Path)> List(MxcPolicyScope scope)
    {
        var root = Root(scope);
        if (!Directory.Exists(root)) return Enumerable.Empty<(string, string)>();
        string[] files;
        try { files = Directory.GetFiles(root); }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            throw new MxcException("MxcPolicyUnreadable", $"The {scope} policy store '{root}' cannot be read: {e.Message} Check that your account may list that folder.", inner: e);
        }
        return files
            .Where(f => f.EndsWith(Extension, StringComparison.OrdinalIgnoreCase))
            .Select(f => (Name: NameOf(f), Path: f))
            .Where(x => IsName(x.Name))
            .OrderBy(x => x.Name, StringComparer.OrdinalIgnoreCase);
    }

    /// <summary>Names are case-insensitive on every OS.</summary>
    public static string? Find(string name, MxcPolicyScope scope) =>
        List(scope).Where(x => string.Equals(x.Name, name, StringComparison.OrdinalIgnoreCase))
            .OrderBy(x => x.Name, StringComparer.Ordinal).Select(x => x.Path).FirstOrDefault();

    public static string PathFor(string name, MxcPolicyScope scope) => System.IO.Path.Combine(Root(scope), name + Extension);

    /// <summary>
    /// Refuses a path that a policy may not be read from or written to. Nothing goes through a link inside a store (D34):
    /// the stores are kept out of containers' reach by where they are, and nobody looks where the links in them lead. A
    /// link to a whole store is followed by that check. This and the check for a rewritable file (D43) go by the path, so
    /// a second name for a file, which a rule may not use either, is refused.
    /// </summary>
    public static void CheckPath(string path)
    {
        var other = PathRules.IsDevicePath(path) ? "is a device path; write it without the prefix"
            : PathRules.ShareProblem(System.IO.Path.GetFullPath(path));
        if (other is not null) throw new MxcException("MxcPolicyUnreadable", $"'{path}' {other}. A policy file is named by its plain local path.");

        var links = new List<string>();
        var followed = PathRules.Physical(Plain(path), links) is not null;
        foreach (var scope in new[] { MxcPolicyScope.CurrentUser, MxcPolicyScope.AllUsers })
        {
            var root = Plain(Root(scope));
            var physical = PathRules.Physical(root) ?? root;
            // In any case: the disk may ignore it (D42), and a needless refusal is the safe mistake.
            var link = links.FirstOrDefault(l => PathRules.IsUnder(Path.GetDirectoryName(l)!, physical, StringComparison.OrdinalIgnoreCase));
            if (link is not null)
                throw new MxcException("MxcPolicyLink",
                    $"'{link}' is a link inside the {scope} policy store. Where such a link leads is not checked, so a container might be able to replace what is there. Copy the file into the store instead, or make the whole store folder a link.");
            if (!followed && PathRules.IsUnder(path, root, StringComparison.OrdinalIgnoreCase))
                throw new MxcException("MxcPolicyLink", $"The links in '{path}', inside the {scope} policy store, cannot be followed. Put the file itself there in place of the link.");
        }

        // Windows resolves '..' and either separator as text. Elsewhere the walk takes them as the kernel does.
        static string Plain(string full) => OperatingSystem.IsWindows() ? System.IO.Path.GetFullPath(full) : full;
    }
}

/// <summary>Reading and writing a policy as its pair of files.</summary>
internal static class PolicyFile
{
    public static string SidecarPath(string path) =>
        (path.EndsWith(".json", StringComparison.OrdinalIgnoreCase) ? path[..^5] : path) + ".ps.json";

    public static MxcPolicy Load(string path)
    {
        using var shared = LinkLookups.Share();
        var sidecar = SidecarPath(path);
        try
        {
            // Before asking whether they exist: a link to nothing is still a link.
            PolicyStore.CheckPath(path);
            PolicyStore.CheckPath(sidecar);
            if (!File.Exists(path)) throw new MxcException("MxcPolicyNotFound", $"There is no policy file '{path}'. Check the path, or list the registered policies with Get-MxcPolicy.");
            var policy = PolicyJson.Parse(File.ReadAllText(path));
            if (File.Exists(sidecar)) PolicyJson.ReadSidecar(File.ReadAllText(sidecar), policy);
            var file = Path.GetFileName(path);
            foreach (var suffix in new[] { ".mxc.json", ".json" })
                if (file.EndsWith(suffix, StringComparison.OrdinalIgnoreCase)) { file = file[..^suffix.Length]; break; }
            policy.Name ??= file;
            return policy;
        }
        catch (MxcException e) when (e.ErrorId != "MxcPolicyNotFound")
        {
            throw new MxcException(e.ErrorId, $"Reading the MXC policy file '{path}' failed: {e.Message}", e.Field, e.Policy, e);
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            throw new MxcException("MxcPolicyUnreadable",
                $"Reading the MXC policy file '{path}' failed: {e.Message} Check that your account may read it and that no other program holds it open.", inner: e);
        }
    }

    public static void Save(MxcPolicy policy, string path)
    {
        try
        {
            PolicyValidator.Validate(policy);
            PolicyStore.CheckPath(path);
            PolicyStore.CheckPath(SidecarPath(path));
        }
        catch (MxcException e)
        {
            throw new MxcException(e.ErrorId, $"The MXC policy was not written to '{path}': {e.Message}", e.Field, e.Policy, e);
        }
        File.WriteAllText(path,PolicyJson.Write(PolicyJson.Document(policy, process: null), indented: true) + "\n");
        File.WriteAllText(SidecarPath(path), PolicyJson.Write(PolicyJson.Sidecar(policy), indented: true) + "\n");
    }
}
