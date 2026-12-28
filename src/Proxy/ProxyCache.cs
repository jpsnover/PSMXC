using System.Buffers;
using System.Diagnostics.CodeAnalysis;
using System.IO.Enumeration;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using Microsoft.Win32.SafeHandles;

namespace Microsoft.PowerShell.Mxc.ProxyGeneration;

/// <summary>Everything besides the module's files that decides which proxy fits.</summary>
public sealed record ProxyKeyInputs(string FilesHash, string PolicyHash, string LanguageMode, string EndpointLanguageMode, string PSVersion)
{
    /// <summary>Types the host claims (design D17). Empty for most imports.</summary>
    public IReadOnlyList<string> ExcludedTypes { get; init; } = Array.Empty<string>();

    public string ComputeKey()
    {
        var sb = new StringBuilder();
        var os = OperatingSystem.IsWindows() ? "windows" : OperatingSystem.IsMacOS() ? "macos" : "linux";
        void Add(string part) => sb.Append(part.Length).Append(':').Append(part).Append(';');
        foreach (var part in new[] { "mxc-proxy", ProxyGenerator.Version.ToString(), os, FilesHash, PolicyHash, LanguageMode, EndpointLanguageMode, PSVersion }) Add(part);
        foreach (var type in ExcludedTypes) Add(type);
        return Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(sb.ToString())).AsSpan(0, 20)).ToLowerInvariant();
    }
}

/// <summary>SHA-256 of an open file. SHA256.HashData(Stream) reads 4 KB at a time, which shows in every import.</summary>
internal static class FileHasher
{
    public static byte[] Hash(SafeFileHandle file)
    {
        using var hash = IncrementalHash.CreateHash(HashAlgorithmName.SHA256);
        var buffer = ArrayPool<byte>.Shared.Rent((int)Math.Clamp(RandomAccess.GetLength(file) + 1, 4096, 1 << 20));
        try
        {
            int read;
            for (long at = 0; (read = RandomAccess.Read(file, buffer, at)) > 0; at += read) hash.AppendData(buffer, 0, read);
            return hash.GetHashAndReset();
        }
        finally { ArrayPool<byte>.Shared.Return(buffer); }
    }
}

internal sealed record FileHash(string File, string Hash);

/// <summary>One generated proxy on disk.</summary>
public sealed class ProxyCacheEntry
{
    public string Name { get; internal init; } = "";
    public Version Version { get; internal init; } = new(0, 0);
    public string Key { get; internal init; } = "";
    public string PolicyName { get; internal init; } = "";
    public string PolicyHash { get; internal init; } = "";
    public string LanguageMode { get; internal init; } = "";
    public string EndpointLanguageMode { get; internal init; } = "";
    public string PSVersion { get; internal init; } = "";
    public int GeneratorVersion { get; internal init; }
    public DateTime Created { get; internal init; }
    public string Path { get; internal init; } = "";
    public IReadOnlyList<string> Commands { get; internal init; } = Array.Empty<string>();
    public IReadOnlyList<string> Aliases { get; internal init; } = Array.Empty<string>();
    /// <summary>Format expressions the container evaluates.</summary>
    public IReadOnlyList<MxcComputedMember> ComputedMembers { get; internal init; } = Array.Empty<MxcComputedMember>();
    /// <summary>What the module has that the proxy can't offer.</summary>
    public IReadOnlyList<string> Dropped { get; internal init; } = Array.Empty<string>();
    internal string FilesHash { get; init; } = "";
    internal IReadOnlyList<string> TypeNames { get; init; } = Array.Empty<string>();
    internal IReadOnlyList<string> ForeignTypes { get; init; } = Array.Empty<string>();
    internal IReadOnlyList<FileHash> Files { get; init; } = Array.Empty<FileHash>();
    internal string ManifestPath => System.IO.Path.Combine(Path, Name + ".psd1");
    public override string ToString() => $"{Name} {Version} ({PolicyName})";

    /// <summary>
    /// Reads mxc.json. Returns null when it is missing or not readable as such, or when a link leads to any part of a
    /// cache entry. Every reader of the cache comes through here first.
    /// </summary>
    internal static ProxyCacheEntry? TryRead(string folder) => TryRead(folder, out _);

    /// <param name="why">For null: what is wrong, as the end of a sentence.</param>
    internal static ProxyCacheEntry? TryRead(string folder, out string why)
    {
        why = "";
        try
        {
            if (CacheLinks.Find(folder) is { } link) { why = $"{link} is a link"; return null; }
            using var doc = JsonDocument.Parse(File.ReadAllBytes(System.IO.Path.Combine(folder, ProxyCache.InfoFile)), new JsonDocumentOptions { MaxDepth = 8 });
            var r = doc.RootElement;
            string S(string n) => r.GetProperty(n).GetString() ?? "";
            List<string> L(string n) { var l = new List<string>(); foreach (var x in r.GetProperty(n).EnumerateArray()) l.Add(x.GetString() ?? ""); return l; }
            var computed = new List<MxcComputedMember>();
            foreach (var m in r.GetProperty("computedMembers").EnumerateArray()) computed.Add(new(m.GetProperty("typeName").GetString()!, m.GetProperty("name").GetString()!, m.GetProperty("script").GetString()!));
            var files = new List<FileHash>();
            foreach (var f in r.GetProperty("files").EnumerateObject()) files.Add(new(f.Name, f.Value.GetString() ?? ""));
            var name = S("name");
            if (!Names.Module.IsMatch(name)) { why = $"{ProxyCache.InfoFile} names the module {Names.Show(name)}"; return null; }
            return new ProxyCacheEntry
            {
                Path = folder, Name = name, Version = Version.Parse(S("version")), Key = S("key"), PolicyName = S("policyName"), PolicyHash = S("policyHash"),
                LanguageMode = S("languageMode"), EndpointLanguageMode = S("endpointLanguageMode"), PSVersion = S("psVersion"),
                GeneratorVersion = r.GetProperty("generatorVersion").GetInt32(), Created = r.GetProperty("created").GetDateTime().ToLocalTime(), FilesHash = S("filesHash"),
                Commands = L("commands"), Aliases = L("aliases"), Dropped = L("dropped"), TypeNames = L("typeNames"), ForeignTypes = L("foreignTypes"),
                ComputedMembers = computed, Files = files,
            };
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or JsonException or KeyNotFoundException or InvalidOperationException or FormatException or ArgumentException or OverflowException)
        {
            why = $"{ProxyCache.InfoFile} can't be read ({Names.Clause(e.Message)})";
            return null;
        }
    }
}

/// <summary>
/// Links inside the cache (design D34). Policies are checked against the cache folder itself, so a link in it could lead
/// to a folder that a container may write. The cache folder may be a link: that one is followed by the policy check.
/// </summary>
internal static class CacheLinks
{
    /// <summary>The first link on the way from the cache folder to an entry, or anywhere in the entry. Null outside the cache.</summary>
    public static string? Find(string entry)
    {
        if (OnPath(entry) is { } link) return link;
        if (!ModuleSource.IsUnder(Path.GetFullPath(entry), ProxyCache.Root) || !Directory.Exists(entry)) return null;
        // The whole tree, not only the files mxc.json lists: PowerShell looks for help files by itself.
        return new FileSystemEnumerable<string>(entry, (ref FileSystemEntry e) => e.ToFullPath(), new EnumerationOptions { RecurseSubdirectories = true, AttributesToSkip = 0, IgnoreInaccessible = false })
        {
            ShouldIncludePredicate = (ref FileSystemEntry e) => (e.Attributes & FileAttributes.ReparsePoint) != 0,
            ShouldRecursePredicate = (ref FileSystemEntry e) => (e.Attributes & FileAttributes.ReparsePoint) == 0,
        }.FirstOrDefault();
    }

    /// <summary>The first link among <paramref name="path"/> and the folders between it and the cache folder.</summary>
    private static string? OnPath(string path)
    {
        var root = ProxyCache.Root;
        path = Path.GetFullPath(path);
        if (!ModuleSource.IsUnder(path, root)) return null;
        // From the top, so that nothing is looked up through a link.
        var current = root;
        foreach (var part in Path.GetRelativePath(root, path).Split(Path.DirectorySeparatorChar))
            if (IsLink(current = Path.Combine(current, part))) return current;
        return null;
    }

    /// <summary>On Windows every reparse point counts, junctions and mounted volumes included.</summary>
    public static bool IsLink(string path)
    {
        try { return (File.GetAttributes(path) & FileAttributes.ReparsePoint) != 0; }
        catch (Exception e) when (e is FileNotFoundException or DirectoryNotFoundException) { return false; }
    }

    /// <summary>Call before writing or deleting an entry: neither may happen through a link.</summary>
    public static void RefuseAbove(string entry)
    {
        if (OnPath(Path.GetDirectoryName(Path.GetFullPath(entry))!) is { } link)
            throw new MxcException("MxcProxyCacheLink", $"{link} is a link inside the proxy cache. A container might change what it leads to, so the cache is not used through it. Remove the link; to keep the cache elsewhere, make {ProxyCache.Root} itself the link.", inner: null);
    }

    /// <summary>Deletes what is at the path. Of a link, or a link inside, only the link itself goes.</summary>
    public static void Delete(string path)
    {
        if (!IsLink(path)) { if (Directory.Exists(path)) Directory.Delete(path, recursive: true); }
        else if (OperatingSystem.IsWindows() && Directory.Exists(path)) Directory.Delete(path);
        else File.Delete(path);
    }
}

/// <summary>The on-disk proxy cache: &lt;root&gt;/&lt;Name&gt;/&lt;Version&gt;/&lt;Key&gt;.</summary>
public static class ProxyCache
{
    internal const string InfoFile = "mxc.json", MetadataFile = "metadata.json", CompletersFile = "completers.json";

    /// <summary>LOCALAPPDATA on Windows, the XDG cache folder on Linux, ~/Library/Caches on macOS. Without "..", so that paths compare.</summary>
    public static string Root
    {
        get
        {
            if (OperatingSystem.IsWindows())
            {
                var local = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData, Environment.SpecialFolderOption.DoNotVerify);
                return Path.GetFullPath(Path.Combine(Environment.GetEnvironmentVariable("LOCALAPPDATA") is { Length: > 0 } v && Path.IsPathFullyQualified(v) ? v : local, "PowerShell", "MxcProxyCache"));
            }
            return Path.GetFullPath(UnixRoot(OperatingSystem.IsMacOS(), Environment.GetEnvironmentVariable("XDG_CACHE_HOME"), Environment.GetFolderPath(Environment.SpecialFolder.UserProfile, Environment.SpecialFolderOption.DoNotVerify)));
        }
    }

    internal static string UnixRoot(bool isMacOS, string? xdg, string home)
    {
        if (isMacOS) return Path.Combine(home, "Library", "Caches", "powershell", "MxcProxyCache");
        // The XDG specification says to ignore a relative path.
        return Path.Combine(xdg is { Length: > 0 } && xdg[0] == '/' ? xdg : Path.Combine(home, ".cache"), "powershell", "MxcProxyCache");
    }

    public static string FolderFor(ModuleSource module, string key) => Path.Combine(Root, module.Name, module.Version.ToString(), key);

    /// <summary>
    /// Opens an entry for loading: every file is checked against its recorded hash and stays open, so it cannot change
    /// between the check and the load. False when there is no entry or any file differs.
    /// </summary>
    /// <param name="why">For false: what is wrong, as the end of a sentence.</param>
    internal static bool TryOpen(string folder, string key, [NotNullWhen(true)] out LockedEntry? locked, out string why)
    {
        locked = null;
        var entry = ProxyCacheEntry.TryRead(folder, out why);
        if (entry is null) return false;
        if (entry.Key != key || entry.GeneratorVersion != ProxyGenerator.Version) { why = $"{InfoFile} belongs to another proxy"; return false; }
        var files = new List<SafeFileHandle>();
        try
        {
            var names = new HashSet<string>(StringComparer.Ordinal);
            foreach (var f in entry.Files) names.Add(f.File);
            if (!names.Contains(entry.Name + ".psd1") || !names.Contains(entry.Name + ".proxy.psm1") || !names.Contains(MetadataFile)) { why = $"{InfoFile} does not list all of its files"; return false; }
            foreach (var (file, hash) in entry.Files)
            {
                var path = Path.GetFullPath(Path.Combine(folder, file));
                if (!ModuleSource.IsUnder(path, folder)) { why = $"{InfoFile} lists {Names.Show(file)}, which is outside the folder"; return false; }
                var f = File.OpenHandle(path);
                files.Add(f);
                if (Convert.ToHexString(FileHasher.Hash(f)) != hash) { why = $"{Names.Show(file)} was changed"; return false; }
            }
            locked = new LockedEntry(entry, files);
            return true;
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or ArgumentException) { why = $"a file can't be read ({Names.Clause(e.Message)})"; return false; }
        finally { if (locked is null) foreach (var f in files) f.Dispose(); }
    }

    /// <summary>The metadata document of an entry whose other files may be damaged, or of a folder shipped by a module author, or null when that is damaged too.</summary>
    internal static string? TryReadMetadata(string folder, string? expectedFilesHash = null, string? languageMode = null) => ReadMetadata(folder, expectedFilesHash, languageMode, out _);

    /// <param name="why">For null: what is wrong, as the end of a sentence.</param>
    internal static string? ReadMetadata(string folder, string? expectedFilesHash, string? languageMode, out string why)
    {
        try
        {
            var entry = ProxyCacheEntry.TryRead(folder, out why);
            if (entry is null) return null;
            if (expectedFilesHash is not null && entry.FilesHash != expectedFilesHash) { why = "the module's files are not the ones it was made from"; return null; }
            if (languageMode is not null && entry.LanguageMode != languageMode) { why = $"it was made for {Names.Show(entry.LanguageMode)}, not {languageMode}"; return null; }
            var path = Path.Combine(folder, MetadataFile);
            if (new FileInfo(path).Length > ProxyMetadata.MaxDocumentChars) { why = $"{MetadataFile} is larger than {ProxyMetadata.MaxDocumentChars} bytes"; return null; }
            var bytes = File.ReadAllBytes(path);
            if (entry.Files.FirstOrDefault(f => f.File == MetadataFile)?.Hash != Convert.ToHexString(SHA256.HashData(bytes))) { why = $"{MetadataFile} was changed"; return null; }
            var json = Encoding.UTF8.GetString(bytes);
            ProxyMetadata.Parse(json); // throws when it is not valid
            return json;
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or MxcException) { why = $"{MetadataFile} can't be used ({Names.Clause(e.Message)})"; return null; }
    }

    /// <summary>
    /// Generates every artifact from the metadata and the module's own data files, and writes them to
    /// <paramref name="folder"/>. Readers never see a half-written entry.
    /// </summary>
    internal static void Write(string folder, ModuleSource module, string metadataJson, ProxyKeyInputs inputs, string policyName, bool isPrivate = true)
    {
        ProxyMetadata metadata;
        try { metadata = ProxyMetadata.Parse(metadataJson); }
        catch (MxcException e) { throw new MxcException(e.ErrorId, $"No proxy was made for {module.Name} {module.Version} ({module.Path}). {e.Message}", e.Field, e.Policy, e); }
        if (!metadata.Name.Equals(module.Name, StringComparison.OrdinalIgnoreCase) || metadata.Version != module.Version)
            throw new MxcException("MxcMetadataInvalid", $"No proxy was made for {module.Name} {module.Version}: in its container the module says that it is {metadata.Name} {metadata.Version}. Check the file name and the ModuleVersion of {module.Path}.", "module");
        var xml = DeclarativeData.Split(module.FormatFiles, module.TypeFiles, inputs.ExcludedTypes.ToHashSet(StringComparer.OrdinalIgnoreCase));
        var help = HelpFiles.Build(module.Base, metadata);

        var files = new SortedDictionary<string, string>(StringComparer.Ordinal)
        {
            [metadata.Name + ".proxy.psm1"] = ProxyGenerator.GenerateScript(metadata, help.Commands),
            [metadata.Name + ".psd1"] = ProxyGenerator.GenerateManifest(metadata, xml.FormatXml is not null, xml.TypesXml is not null),
            [MetadataFile] = metadataJson,
            [CompletersFile] = Completers(metadata),
        };
        if (xml.FormatXml is not null) files[metadata.Name + ".format.ps1xml"] = xml.FormatXml;
        if (xml.TypesXml is not null) files[metadata.Name + ".types.ps1xml"] = xml.TypesXml;
        foreach (var (file, text) in help.Files) files[file.Replace('\\', '/')] = text;

        CacheLinks.RefuseAbove(folder);
        var parent = Path.GetDirectoryName(folder)!;
        Action<string> create = isPrivate ? CreatePrivate : f => Directory.CreateDirectory(f);
        create(parent);
        var temp = Path.Combine(parent, ".tmp-" + Guid.NewGuid().ToString("n"));
        create(temp);
        try
        {
            var hashes = new SortedDictionary<string, string>(StringComparer.Ordinal);
            foreach (var (file, text) in files)
            {
                var path = Path.Combine(temp, file);
                Directory.CreateDirectory(Path.GetDirectoryName(path)!);
                var bytes = Encoding.UTF8.GetBytes(text);
                File.WriteAllBytes(path, bytes);
                hashes[file] = Convert.ToHexString(SHA256.HashData(bytes));
            }
            File.WriteAllBytes(Path.Combine(temp, InfoFile), Info(module, metadata, inputs, policyName, xml, help, hashes));
            Publish(temp, folder);
        }
        finally { if (Directory.Exists(temp)) Directory.Delete(temp, recursive: true); }
    }

    private static void Publish(string temp, string folder)
    {
        for (var attempt = 0; ; attempt++)
        {
            try
            {
                // Only reached for a missing or damaged entry; another process may be repairing it as well.
                CacheLinks.Delete(folder);
                Directory.Move(temp, folder);
                return;
            }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException)
            {
                if (ProxyCacheEntry.TryRead(folder) is { } other && TryOpen(folder, other.Key, out var locked, out _) && Path.GetFileName(folder) == other.Key) { locked.Dispose(); return; }
                if (attempt == 20) throw new MxcException("MxcProxyCacheWrite", $"The proxy could not be written to {folder} in {attempt + 1} attempts: {Names.Clause(e.Message)}. Check that you may write there and that no other program has a file in that folder open.", inner: e);
                Thread.Sleep(25);
            }
        }
    }

    internal static void CreatePrivate(string folder)
    {
        if (OperatingSystem.IsWindows()) Directory.CreateDirectory(folder); // LOCALAPPDATA is already private to the user
        else Directory.CreateDirectory(folder, UnixFileMode.UserRead | UnixFileMode.UserWrite | UnixFileMode.UserExecute);
    }

    private static byte[] Json(Action<Utf8JsonWriter> write)
    {
        using var ms = new MemoryStream();
        using (var w = new Utf8JsonWriter(ms, new JsonWriterOptions { Indented = true })) { w.WriteStartObject(); write(w); w.WriteEndObject(); }
        return ms.ToArray();
    }

    private static void List(Utf8JsonWriter w, string name, IEnumerable<string> values)
    {
        w.WriteStartArray(name);
        foreach (var v in values) w.WriteStringValue(v);
        w.WriteEndArray();
    }

    private static string Completers(ProxyMetadata m) => Encoding.UTF8.GetString(Json(w =>
    {
        foreach (var c in m.Commands)
        {
            var parameters = c.Parameters.Where(p => p.ValidateSet.Count + p.EnumNames.Count > 0).ToList();
            if (parameters.Count == 0) continue;
            w.WriteStartObject(c.Name);
            foreach (var p in parameters) List(w, p.Name, p.ValidateSet.Count > 0 ? p.ValidateSet : p.EnumNames);
            w.WriteEndObject();
        }
    }));

    private static byte[] Info(ModuleSource module, ProxyMetadata m, ProxyKeyInputs inputs, string policyName, DeclarativeData xml, HelpFiles help, IDictionary<string, string> hashes) => Json(w =>
    {
        w.WriteNumber("generatorVersion", ProxyGenerator.Version);
        w.WriteString("key", inputs.ComputeKey());
        w.WriteString("name", m.Name);
        w.WriteString("version", m.Version.ToString());
        w.WriteString("created", DateTime.UtcNow);
        w.WriteString("policyName", policyName);
        w.WriteString("policyHash", inputs.PolicyHash);
        w.WriteString("filesHash", inputs.FilesHash);
        w.WriteString("languageMode", inputs.LanguageMode);
        w.WriteString("endpointLanguageMode", inputs.EndpointLanguageMode);
        w.WriteString("psVersion", inputs.PSVersion);
        List(w, "commands", m.Commands.Select(c => c.Name));
        List(w, "aliases", m.Commands.SelectMany(c => c.CommandAliases));
        List(w, "typeNames", xml.TypeNames);
        List(w, "foreignTypes", xml.Foreign);
        List(w, "dropped", m.Skipped.Concat(xml.Dropped).Concat(help.Dropped).Distinct());
        w.WriteStartArray("computedMembers");
        foreach (var c in xml.Computed) { w.WriteStartObject(); w.WriteString("typeName", c.TypeName); w.WriteString("name", c.Name); w.WriteString("script", c.Script); w.WriteEndObject(); }
        w.WriteEndArray();
        w.WriteStartArray("scriptProperties");
        foreach (var s in m.ScriptProperties) { w.WriteStartObject(); w.WriteString("typeName", s.TypeName); w.WriteString("name", s.Name); w.WriteEndObject(); }
        w.WriteEndArray();
        w.WriteStartObject("files");
        foreach (var (file, hash) in hashes) w.WriteString(file, hash);
        w.WriteEndObject();
    });

    /// <summary>Every readable entry, plus folders whose mxc.json is damaged (as an entry with only a path).</summary>
    public static IEnumerable<ProxyCacheEntry> Entries()
    {
        if (!Directory.Exists(Root)) yield break;
        var options = new EnumerationOptions { AttributesToSkip = FileAttributes.ReparsePoint };
        foreach (var module in Directory.EnumerateDirectories(Root, "*", options))
            foreach (var version in Directory.EnumerateDirectories(module, "*", options))
                foreach (var folder in Directory.EnumerateDirectories(version, "*", options))
                {
                    if (Path.GetFileName(folder).StartsWith(".tmp-", StringComparison.Ordinal)) continue;
                    yield return ProxyCacheEntry.TryRead(folder) ?? new ProxyCacheEntry
                    {
                        Path = folder, Name = Path.GetFileName(module), Key = Path.GetFileName(folder), PolicyName = "(damaged)",
                        Version = Version.TryParse(Path.GetFileName(version), out var v) ? v : new(0, 0),
                    };
                }
    }

    /// <summary>Deletes one entry and any folder that leaves empty. The path must be an entry folder of this cache.</summary>
    public static void Remove(string folder)
    {
        folder = Path.GetFullPath(folder);
        if (!ModuleSource.IsUnder(folder, Root) || Path.GetRelativePath(Root, folder).Split(Path.DirectorySeparatorChar).Length != 3)
            throw new MxcException("MxcProxyCachePath", $"Nothing was deleted: {folder} is not an entry of the proxy cache in {Root}. Get-MxcProxyCache lists the entries.");
        CacheLinks.RefuseAbove(folder);
        CacheLinks.Delete(folder);
        for (var parent = Path.GetDirectoryName(folder)!; ModuleSource.IsUnder(parent, Root); parent = Path.GetDirectoryName(parent)!)
        {
            if (Directory.EnumerateFileSystemEntries(parent).Any()) break;
            try { Directory.Delete(parent); }
            catch (IOException) { break; } // Another process has just put an entry there, so the folder is needed.
        }
    }
}

/// <summary>A verified entry whose files are held open until it is loaded.</summary>
internal sealed class LockedEntry : IDisposable
{
    private readonly List<SafeFileHandle> _files;
    public ProxyCacheEntry Entry { get; }
    public LockedEntry(ProxyCacheEntry entry, List<SafeFileHandle> files) { Entry = entry; _files = files; }
    public void Dispose() { foreach (var f in _files) f.Dispose(); }
}

/// <summary>
/// ProxyCache.TryOpen on another thread, so that hashing the files overlaps with the import's other work. The result is
/// used only by the import that started it.
/// </summary>
internal sealed class OpeningEntry : IDisposable
{
    private readonly Task<(LockedEntry? Entry, string Why)> _task;
    private bool _taken;
    public OpeningEntry(string folder, string key) => _task = Task.Run(() => { ProxyCache.TryOpen(folder, key, out var entry, out var why); return (entry, why); });

    /// <summary>Waits for the checks. Null when there is no entry or any file differs. The caller disposes the entry.</summary>
    /// <param name="why">For null: what is wrong, as the end of a sentence.</param>
    public LockedEntry? Take(out string why)
    {
        _taken = true;
        (var entry, why) = _task.GetAwaiter().GetResult();
        return entry;
    }

    public void Dispose()
    {
        if (_taken) return;
        try { _task.GetAwaiter().GetResult().Entry?.Dispose(); }
        catch (Exception)
        {
            // Nobody asked for the result: the import ended before it needed the entry, and reports its own error.
        }
    }
}
