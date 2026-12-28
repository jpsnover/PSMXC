using System.Collections;
using System.Management.Automation;
using System.Security.Cryptography;
using System.Text;
using System.Text.RegularExpressions;

namespace Microsoft.PowerShell.Mxc.ProxyGeneration;

/// <summary>A real module on disk, described without running any of its code.</summary>
public sealed class ModuleSource
{
    internal static readonly StringComparison PathComparison = OperatingSystem.IsLinux() ? StringComparison.Ordinal : StringComparison.OrdinalIgnoreCase;
    internal static readonly StringComparer PathComparer = OperatingSystem.IsLinux() ? StringComparer.Ordinal : StringComparer.OrdinalIgnoreCase;
    public const string ShippedFolder = "MxcProxy";

    public string Name { get; }
    public Version Version { get; private set; } = new(0, 0);
    public Guid Guid { get; private set; }
    /// <summary>The file the container imports: the manifest, or the .psm1 or .dll of a module without one.</summary>
    public string Path { get; }
    public string Base { get; }
    public bool IsBinary { get; private set; }
    public List<string> FormatFiles { get; } = new();
    public List<string> TypeFiles { get; } = new();
    /// <summary>Names or paths from RequiredModules.</summary>
    public List<string> RequiredModules { get; } = new();
    /// <summary>The Mxc manifest key, or null.</summary>
    public ModuleMxcKey? Mxc { get; private set; }
    private readonly HashSet<string> _listed;
    private readonly bool _lenient;
    /// <summary>Modules the manifest loads from outside its folder: RequiredModules, and root or nested modules that are not in it.</summary>
    internal List<string> Outside { get; } = new();
    /// <summary>Part of what the manifest loads is computed, so <see cref="Outside"/> may be incomplete.</summary>
    internal bool HasComputedModules { get; private set; }
    /// <summary>Why the manifest could not be read; only for a module made by <see cref="ForDecision"/>.</summary>
    internal MxcException? Unreadable { get; }

    /// <summary>
    /// Enough of a module to decide whether it must be contained. A module we could not run contained is no error here:
    /// a plain import of it must keep working when nothing asks for containment.
    /// </summary>
    internal static ModuleSource ForDecision(string path) => new(path, lenient: true);

    private ModuleSource(string path, bool lenient = false)
    {
        _lenient = lenient;
        Path = path;
        Base = System.IO.Path.GetDirectoryName(path)!;
        Name = System.IO.Path.GetFileNameWithoutExtension(path);
        if (!lenient && !Names.Module.IsMatch(Name)) throw new MxcException("MxcModuleNameInvalid", $"{path} can't be imported contained: the name of a contained module has {Names.Module}. Rename the file, and the folder of the same name.");
        _listed = new(PathComparer) { path };
        if (path.EndsWith(".psd1", StringComparison.OrdinalIgnoreCase))
        {
            try { ReadManifest(path, StaticManifest.Read(path), root: true, depth: 0); }
            catch (MxcException e) when (lenient) { Unreadable = e; }
        }
        else IsBinary = IsAssembly(path);
    }

    private static bool IsAssembly(string path) => path.EndsWith(".dll", StringComparison.OrdinalIgnoreCase) || path.EndsWith(".exe", StringComparison.OrdinalIgnoreCase);

    private void ReadManifest(string path, Hashtable data, bool root, int depth)
    {
        var folder = System.IO.Path.GetDirectoryName(path)!;
        if (root)
        {
            if (!_lenient && data["ModuleVersion"] is { } v && (ReferenceEquals(v, StaticManifest.Unknown) || !Version.TryParse(v.ToString(), out _)))
                throw new MxcException("MxcManifestInvalid", $"{Name} can't be used: ModuleVersion in {path} is {Names.ShowValue(v)}, not a constant version. Write it as a text such as '1.2.0'.");
            if (data["ModuleVersion"] is { } version && Version.TryParse(version.ToString(), out var parsed)) Version = parsed;
            if (data["GUID"] is string g && Guid.TryParse(g, out var guid)) Guid = guid;
            if (!_lenient) Mxc = ModuleMxcKey.Read(data, this);
            foreach (var r in Values(data["RequiredModules"]))
                if ((r is Hashtable h ? h["ModuleName"] : r) is string required) { RequiredModules.Add(required); Outside.Add(required); }
                else HasComputedModules = true;
        }
        foreach (var key in new[] { "RootModule", "ModuleToProcess", "NestedModules" })
        {
            foreach (var item in Values(data[key]))
            {
                if (ReferenceEquals(item, StaticManifest.Unknown)) HasComputedModules = true;
                if (!_lenient && ReferenceEquals(item, StaticManifest.Unknown) && key != "NestedModules") throw new MxcException("MxcManifestInvalid", $"{Name} can't be used: {key} in {path} is computed, so it can't be told what the module loads without running it. Write it as a constant file name.");
                if ((item is Hashtable h ? h["ModuleName"] : item) is not string name || name.Length == 0) continue;
                var file = Inside(folder, name) ?? Inside(folder, name + ".psd1") ?? Inside(folder, name + ".psm1") ?? Inside(folder, name + ".dll")
                    ?? Inside(folder, System.IO.Path.Combine(name, name + ".psd1")) ?? Inside(folder, System.IO.Path.Combine(name, name + ".psm1"));
                if (file is null) Outside.Add(name);
                if (file is null || !_listed.Add(file)) continue;
                IsBinary |= IsAssembly(file);
                if (file.EndsWith(".psd1", StringComparison.OrdinalIgnoreCase) && depth < 8) ReadManifest(file, StaticManifest.Read(file), root: false, depth + 1);
            }
        }
        AddFiles(folder, data["FormatsToProcess"], FormatFiles);
        AddFiles(folder, data["TypesToProcess"], TypeFiles);
        AddFiles(folder, data["RequiredAssemblies"], null);
        AddFiles(folder, data["ScriptsToProcess"], null);
    }

    private void AddFiles(string folder, object? value, List<string>? into)
    {
        foreach (var item in Values(value))
            if (item is string s && Inside(folder, s) is { } file && _listed.Add(file)) into?.Add(file);
    }

    private static IEnumerable<object?> Values(object? v) => v switch { null => Array.Empty<object?>(), object?[] a => a, _ => new[] { v } };

    /// <summary>An existing file below the module folder, or null.</summary>
    internal string? Inside(string folder, string relative)
    {
        string full;
        try { full = System.IO.Path.GetFullPath(System.IO.Path.Combine(folder, relative.Replace('\\', System.IO.Path.DirectorySeparatorChar))); }
        catch (ArgumentException) { return null; } // Not a path, so not a file of the module either.
        return IsUnder(full, Base) && File.Exists(full) ? full : null;
    }

    internal static bool IsUnder(string path, string folder) =>
        path.StartsWith(System.IO.Path.TrimEndingDirectorySeparator(folder) + System.IO.Path.DirectorySeparatorChar, PathComparison);

    /// <summary>
    /// The files that decide what the module exports: everything the manifest lists, plus every script, data and XML
    /// file in its folder, because a root module commonly dot-sources files the manifest does not name.
    /// </summary>
    internal List<string> KeyFiles()
    {
        var files = new HashSet<string>(_listed, PathComparer);
        var shipped = System.IO.Path.Combine(Base, ShippedFolder);
        var options = new EnumerationOptions { RecurseSubdirectories = true, AttributesToSkip = FileAttributes.ReparsePoint, IgnoreInaccessible = false };
        foreach (var f in Directory.EnumerateFiles(Base, "*", options))
        {
            var ext = System.IO.Path.GetExtension(f).ToLowerInvariant();
            var included = ext is ".ps1" or ".psm1" or ".psd1" or ".ps1xml" or ".cdxml" or ".xml" or ".json" || f.EndsWith(".help.txt", StringComparison.OrdinalIgnoreCase);
            if (included && !IsUnder(f, shipped)) files.Add(f);
        }
        var list = files.ToList();
        list.Sort(StringComparer.Ordinal);
        return list;
    }

    private string? _filesHash;
    /// <summary>SHA-256 over the relative path and content of <see cref="KeyFiles"/>.</summary>
    public string FilesHash => _filesHash ??= _hashing is null ? HashFiles() : _hashing.GetAwaiter().GetResult();

    private Task<string>? _hashing;
    /// <summary>Starts computing <see cref="FilesHash"/> on another thread; reading it waits for the result.</summary>
    internal void StartHashing() => _hashing ??= Task.Run(HashFiles);

    private string HashFiles()
    {
        var files = KeyFiles();
        var hashes = new byte[files.Count][];
        void One(int i) { using var f = File.OpenHandle(files[i], share: FileShare.ReadWrite | FileShare.Delete); hashes[i] = FileHasher.Hash(f); }
        if (files.Count > 16) Parallel.For(0, files.Count, One); else for (var i = 0; i < files.Count; i++) One(i);
        using var all = IncrementalHash.CreateHash(HashAlgorithmName.SHA256);
        for (var i = 0; i < files.Count; i++)
        {
            // The length keeps a file name from running into the hash beside it.
            var name = Encoding.UTF8.GetBytes(System.IO.Path.GetRelativePath(Base, files[i]).Replace('\\', '/'));
            all.AppendData(BitConverter.GetBytes(name.Length)); all.AppendData(name); all.AppendData(hashes[i]);
        }
        return Convert.ToHexString(all.GetHashAndReset());
    }

    /// <param name="path">Where it was looked for, or null for the folders of PSModulePath.</param>
    /// <param name="found">The version of the module that is there but doesn't fit.</param>
    internal static MxcException NotFound(string name, string? path, Version? found, Version? minimum, Version? maximum, Version? required, Guid? guid = null)
    {
        var asked = new List<string>();
        if (required is not null) asked.Add($"version {required}");
        if (minimum is not null) asked.Add($"version {minimum} or later");
        if (maximum is not null) asked.Add($"version {maximum} or earlier");
        if (guid is not null) asked.Add($"GUID {guid}");
        var wanted = string.Join(" and ", asked);
        var with = asked.Count == 0 ? "" : " with " + wanted;
        return new("MxcModuleNotFound", found is not null ? $"'{name}' was not imported: the module in {path} has version {found}, and {wanted} was asked for. Ask for that version, or give the path of another one."
            : path is not null ? $"No module '{name}'{with} was found at {path}. Give the path of a module's folder, or of its .psd1, .psm1 or .dll file."
            : $"No module '{name}'{with} was found in the folders of $env:PSModulePath. Get-Module -ListAvailable shows the modules and versions there; for a module elsewhere, give its path.");
    }

    /// <summary>Resolves a module name or an already resolved path.</summary>
    public static ModuleSource Resolve(string nameOrPath, string? fullPath, string? modulePath, Version? minimum = null, Version? maximum = null, Version? required = null)
    {
        if (fullPath is not null)
        {
            ModuleSource? found = null;
            var file = Directory.Exists(fullPath) ? FromVersions(fullPath, Any) ?? FromFolder(fullPath, System.IO.Path.GetFileName(System.IO.Path.TrimEndingDirectorySeparator(fullPath)), Any, out found)
                : File.Exists(fullPath) ? fullPath : null;
            if (file is null) throw Missing(null);
            var source = found ?? new ModuleSource(System.IO.Path.GetFullPath(file));
            return Fits(source.Version) ? source : throw Missing(source.Version);
        }
        if (Names.Module.IsMatch(nameOrPath))
        {
            foreach (var root in (modulePath ?? "").Split(System.IO.Path.PathSeparator, StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries))
            {
                if (!System.IO.Path.IsPathFullyQualified(root)) continue;
                var folder = System.IO.Path.Combine(root, nameOrPath);
                if (!Directory.Exists(folder))
                {
                    // Module names ignore case, also where folders don't.
                    if (!OperatingSystem.IsLinux() || !Directory.Exists(root)) continue;
                    folder = Directory.EnumerateDirectories(root).FirstOrDefault(d => System.IO.Path.GetFileName(d).Equals(nameOrPath, StringComparison.OrdinalIgnoreCase));
                    if (folder is null) continue;
                }
                ModuleSource? found = null;
                if ((FromVersions(folder, Fits) ?? FromFolder(folder, System.IO.Path.GetFileName(folder), Fits, out found)) is { } file) return found ?? new ModuleSource(System.IO.Path.GetFullPath(file));
            }
        }
        throw Missing(null);

        bool Any(Version v) => true;
        bool Fits(Version v) => (minimum is null || Normal(v) >= Normal(minimum)) && (maximum is null || Normal(v) <= Normal(maximum)) && (required is null || Normal(v) == Normal(required));
        static Version Normal(Version v) => new(v.Major, v.Minor, Math.Max(v.Build, 0), Math.Max(v.Revision, 0));
        MxcException Missing(Version? found) => NotFound(nameOrPath, fullPath, found, minimum, maximum, required);

        static string? FromVersions(string folder, Func<Version, bool> fits)
        {
            var name = System.IO.Path.GetFileName(System.IO.Path.TrimEndingDirectorySeparator(folder));
            return Directory.EnumerateDirectories(folder).Select(d => (Dir: d, Version: Version.TryParse(System.IO.Path.GetFileName(d), out var v) ? v : null))
                .Where(d => d.Version is not null && fits(d.Version)).OrderByDescending(d => d.Version)
                .Select(d => File_(d.Dir, name, ".psd1")).FirstOrDefault(f => f is not null);
        }

        static string? FromFolder(string folder, string name, Func<Version, bool> fits, out ModuleSource? source)
        {
            source = null;
            foreach (var ext in new[] { ".psd1", ".psm1", ".dll" })
                if (File_(folder, name, ext) is { } f) return fits((source = new ModuleSource(System.IO.Path.GetFullPath(f))).Version) ? f : null;
            return null;
        }

        static string? File_(string folder, string name, string ext)
        {
            var path = System.IO.Path.Combine(folder, name + ext);
            if (File.Exists(path)) return path;
            return OperatingSystem.IsLinux() ? Directory.EnumerateFiles(folder).FirstOrDefault(f => System.IO.Path.GetFileName(f).Equals(name + ext, StringComparison.OrdinalIgnoreCase)) : null;
        }
    }
}

/// <summary>The PrivateData.PSData.Mxc key: a module's own request for containment.</summary>
public sealed partial class ModuleMxcKey
{
    // Not just the three letters: they also occur by chance in the signature at the end of a manifest.
    [GeneratedRegex(@"(?<![\w+/])Mxc[""']?\s*=", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant)]
    private static partial Regex Key();
    /// <summary>Whether a manifest may have the key. Most do not, and then it need not be parsed.</summary>
    internal static bool IsMentioned(string manifestText) => Key().IsMatch(manifestText);

    /// <summary>Full path of the policy file inside the module, or null.</summary>
    public string? PolicyPath { get; private init; }
    public PSLanguageMode? LanguageMode { get; private init; }
    public bool Required { get; private init; }

    internal static ModuleMxcKey? Read(Hashtable manifest, ModuleSource module)
    {
        MxcException Bad(string why) => new("MxcManifestKeyInvalid", $"{module.Name} was refused, because the Mxc key in {module.Path} can't be used: {why}. Correct PrivateData.PSData.Mxc there.", "PrivateData.PSData.Mxc");
        // An unreadable level might hide a request for containment, so it is an error, not "no key".
        if (ReferenceEquals(manifest["PrivateData"], StaticManifest.Unknown)) throw Bad("PrivateData is computed, not constant data");
        if (manifest["PrivateData"] is not Hashtable priv) return null;
        if (ReferenceEquals(priv["PSData"], StaticManifest.Unknown)) throw Bad("PSData is computed, not constant data");
        if (priv["PSData"] is not Hashtable ps || !ps.ContainsKey("Mxc")) return null;
        if (ps["Mxc"] is not Hashtable mxc) throw Bad($"it is {Names.ShowValue(ps["Mxc"])}, not a hashtable");
        foreach (string key in mxc.Keys)
            if (!new[] { "Policy", "LanguageMode", "Required" }.Contains(key, StringComparer.OrdinalIgnoreCase)) throw Bad($"{Names.Show(key)} is not a known setting; these are Policy, LanguageMode and Required");
        string? path = null;
        if (mxc.ContainsKey("Policy"))
        {
            if (mxc["Policy"] is not string p) throw Bad($"Policy is {Names.ShowValue(mxc["Policy"])}, not a file name");
            path = module.Inside(module.Base, p) ?? throw Bad($"the policy file {Names.Show(p)} is not in the module's folder {module.Base}");
        }
        PSLanguageMode? mode = null;
        if (mxc.ContainsKey("LanguageMode"))
            mode = mxc["LanguageMode"] is string m && Enum.TryParse<PSLanguageMode>(m, true, out var parsed) && Enum.IsDefined(parsed) ? parsed : throw Bad($"LanguageMode is {Names.ShowValue(mxc["LanguageMode"])}, not one of {string.Join(", ", Enum.GetNames<PSLanguageMode>())}");
        if (mxc.ContainsKey("Required") && mxc["Required"] is not bool) throw Bad($"Required is {Names.ShowValue(mxc["Required"])}, not $true or $false");
        return new() { PolicyPath = path, LanguageMode = mode, Required = mxc["Required"] is true };
    }
}
