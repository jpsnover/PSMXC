using System.Management.Automation;

namespace Microsoft.PowerShell.Mxc.ProxyGeneration;

/// <summary>
/// The files a name given to Import-Module could mean, the likeliest first. The engine's own search has many special
/// cases, so this returns every file that may be meant: a decision that holds for all of them doesn't depend on
/// predicting the engine.
/// </summary>
internal static class ModuleLookup
{
    private static readonly string[] s_extensions = { ".psd1", ".psm1", ".cdxml", ".dll", ".exe", ".ps1" };

    public static List<string> Find(string name, SessionState session, string? modulePath)
    {
        var found = new List<string>();
        void Add(string file) { if (!found.Contains(file, ModuleSource.PathComparer)) found.Add(file); }
        if (IsRooted(name))
            foreach (var path in Expand(name, session)) At(path, Add);
        else
        {
            var relative = OperatingSystem.IsWindows() ? name.Replace('/', '\\') : name.Replace('\\', '/');
            foreach (var root in (modulePath ?? "").Split(Path.PathSeparator, StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries))
            {
                if (!Path.IsPathFullyQualified(root) || !Directory.Exists(root)) continue;
                foreach (var path in Below(root, relative)) At(path, Add);
                // "Name.psm1" also finds Name/Name.psm1.
                if (Extension(relative) is { } ext)
                    foreach (var path in Below(root, relative[..^ext.Length])) At(path, Add);
            }
        }
        return found;
    }

    /// <summary>The engine's rule for a path, as opposed to a name to look for on PSModulePath.</summary>
    internal static bool IsRooted(string name) => Path.IsPathRooted(name) || name.Contains(':') || name is "~"
        || new[] { "./", ".\\", "../", "..\\", "~/", "~\\" }.Any(p => name.StartsWith(p, StringComparison.Ordinal));

    private static IEnumerable<string> Expand(string name, SessionState session)
    {
        var paths = new List<string>();
        try
        {
            var all = session.Path.GetResolvedProviderPathFromPSPath(name, out var provider);
            if (IsFileSystem(provider)) paths.AddRange(all);
        }
        catch (Exception e) when (e is RuntimeException or ArgumentException or NotSupportedException)
        {
            // Nothing there: only the literal path is left.
        }
        try
        {
            var literal = session.Path.GetUnresolvedProviderPathFromPSPath(name, out var provider, out _);
            if (IsFileSystem(provider)) paths.Add(literal);
        }
        catch (Exception e) when (e is RuntimeException or ArgumentException or NotSupportedException)
        {
            // Not a path at all, such as one on a drive that doesn't exist. The caller gets no file and decides: it refuses the
            // name when a rule may apply, and otherwise the engine reports it.
        }
        return paths.Select(Path.TrimEndingDirectorySeparator);
    }

    private static bool IsFileSystem(ProviderInfo p) => p.Name.Equals("FileSystem", StringComparison.OrdinalIgnoreCase);

    /// <summary>Paths below a folder that match a relative name. Module names ignore case, and may hold wildcards.</summary>
    private static IEnumerable<string> Below(string root, string relative)
    {
        var parts = relative.Split(Path.DirectorySeparatorChar, StringSplitOptions.RemoveEmptyEntries);
        IEnumerable<string> current = new[] { root };
        for (var i = 0; i < parts.Length; i++)
        {
            var part = parts[i];
            var last = i == parts.Length - 1;
            if (!WildcardPattern.ContainsWildcardCharacters(part) && (!OperatingSystem.IsLinux() || part is "." or ".."))
                current = current.Select(c => Path.GetFullPath(Path.Combine(c, part)));
            else
            {
                var pattern = WildcardPattern.Get(part, WildcardOptions.IgnoreCase | WildcardOptions.CultureInvariant);
                current = current.Where(Directory.Exists).SelectMany(c => Directory.EnumerateDirectories(c).Where(d => pattern.IsMatch(Path.GetFileName(d)))
                    .Concat(last ? Directory.EnumerateFiles(c).Where(f => pattern.IsMatch(Path.GetFileName(f)) || (Extension(f) is not null && pattern.IsMatch(Path.GetFileNameWithoutExtension(f)))) : Array.Empty<string>()));
            }
        }
        return current.ToList();
    }

    /// <summary>What importing this path may load: the file, the module in a folder (newest version first), or the file without its extension.</summary>
    private static void At(string path, Action<string> add)
    {
        if (File.Exists(path)) { add(path); return; }
        if (Directory.Exists(path))
        {
            var leaf = Path.GetFileName(path);
            foreach (var (folder, _) in Directory.EnumerateDirectories(path).Select(d => (d, Version.TryParse(Path.GetFileName(d), out var v) ? v : null)).Where(d => d.Item2 is not null).OrderByDescending(d => d.Item2))
                Files(folder, leaf, add);
            Files(path, leaf, add);
        }
        else if (Path.GetDirectoryName(path) is { } parent && Directory.Exists(parent)) Files(parent, Path.GetFileName(path), add);
    }

    private static void Files(string folder, string leaf, Action<string> add)
    {
        foreach (var ext in s_extensions)
        {
            var file = Path.Combine(folder, leaf + ext);
            if (File.Exists(file)) add(file);
            else if (OperatingSystem.IsLinux())
                foreach (var f in Directory.EnumerateFiles(folder)) if (Path.GetFileName(f).Equals(leaf + ext, StringComparison.OrdinalIgnoreCase)) add(f);
        }
    }

    private static string? Extension(string name) => s_extensions.FirstOrDefault(e => name.EndsWith(e, StringComparison.OrdinalIgnoreCase));
}
