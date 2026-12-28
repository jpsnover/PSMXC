using System.Collections;
using System.Management.Automation;
using System.Management.Automation.Language;

namespace Microsoft.PowerShell.Mxc;

/// <summary>
/// Finds the folders a module needs. It only reads: manifests are parsed and their constant values taken from the
/// syntax tree, so no module code runs in the host.
/// </summary>
internal static class ModuleLocator
{
    private sealed record Spec(string Name, Version? Minimum = null, Version? Required = null, Version? Maximum = null)
    {
        public bool Accepts(Version? v) =>
            (Required is null || v == Required) && (Minimum is null || v >= Minimum) && (Maximum is null || (v is not null && v <= Maximum));

        public bool Constrained => Minimum is not null || Required is not null || Maximum is not null;
    }

    private sealed record Found(string Grant, string? Manifest);

    private static readonly string[] s_extensions = { ".psd1", ".psm1", ".dll" };

    private static readonly string s_hostHome = Path.GetDirectoryName(typeof(PSObject).Assembly.Location) ?? "";

    /// <summary>Folders (or single files) to grant read access to, for the module and everything it requires.</summary>
    public static IReadOnlyList<string> GrantPaths(string nameOrPath, SessionState sessionState)
    {
        var result = new List<string>();
        var seen = new HashSet<string>(PathRules.Comparer);
        var queue = new Queue<(Spec Spec, string? From, bool Dependency)>();
        queue.Enqueue((new Spec(nameOrPath), null, false));
        while (queue.Count > 0)
        {
            var (spec, from, dependency) = queue.Dequeue();
            var found = Locate(spec, from, sessionState);
            if (!seen.Add(found.Manifest ?? found.Grant)) continue;
            // PowerShell's own modules come with the contained pwsh.
            if (dependency && s_hostHome.Length > 0 && PathRules.IsUnder(found.Grant, s_hostHome)) continue;
            if (!result.Contains(found.Grant, PathRules.Comparer)) result.Add(found.Grant);
            if (found.Manifest is null) continue;
            foreach (var required in RequiredModules(found.Manifest))
                queue.Enqueue((required, Path.GetDirectoryName(found.Manifest), true));
        }
        return result;
    }

    private static MxcException NotFound(Spec spec) => new("MxcModuleNotFound",
        $"The module was not added to the policy (filesystem.readonlyPaths): the module '{spec.Name}' was not found (or not at the required version{Wanted(spec)}). " +
        "Install it where PSModulePath looks (Get-Module -ListAvailable lists what is there), or give the path of its folder or manifest.",
        "filesystem.readonlyPaths");

    private static string Wanted(Spec spec)
    {
        var limits = new[] { (spec.Required, "exactly"), (spec.Minimum, "at least"), (spec.Maximum, "at most") }
            .Where(x => x.Item1 is not null).Select(x => $"{x.Item2} {x.Item1}").ToList();
        return limits.Count == 0 ? "" : ": " + string.Join(", ", limits);
    }

    private static MxcException BadManifest(string problem, Exception? inner = null) => new("MxcManifestInvalid",
        $"The module was not added to the policy (filesystem.readonlyPaths): {problem}. " +
        "Correct the manifest so that it is one hashtable of constant values; it is read without being run.",
        "filesystem.readonlyPaths", inner: inner);

    private static bool LooksLikePath(string text) =>
        text.IndexOfAny(new[] { '/', '\\' }) >= 0 || text.StartsWith('.') || text.StartsWith('~')
        || s_extensions.Any(e => text.EndsWith(e, StringComparison.OrdinalIgnoreCase) && File.Exists(text));

    private static Found Locate(Spec spec, string? from, SessionState sessionState)
    {
        if (LooksLikePath(spec.Name))
        {
            // A required module given as a path is relative to the manifest that names it.
            var path = from is null
                ? sessionState.Path.GetUnresolvedProviderPathFromPSPath(spec.Name)
                : Path.GetFullPath(spec.Name, from);
            return FromPath(Path.TrimEndingDirectorySeparator(path)) ?? throw NotFound(spec);
        }

        foreach (var root in (Environment.GetEnvironmentVariable("PSModulePath") ?? "").Split(Path.PathSeparator, StringSplitOptions.RemoveEmptyEntries))
        {
            if (!Path.IsPathFullyQualified(root) || !Directory.Exists(root)) continue;
            var folder = Child(root, spec.Name, Directory.EnumerateDirectories);
            if (folder is null) continue;
            var candidates = new List<(Version? Version, Found Found)>();
            foreach (var sub in Directory.EnumerateDirectories(folder))
                if (Version.TryParse(Path.GetFileName(sub), out var version) && Child(sub, spec.Name + ".psd1", Directory.EnumerateFiles) is { } psd1)
                    candidates.Add((version, new Found(sub, psd1)));
            foreach (var extension in s_extensions)
            {
                if (Child(folder, spec.Name + extension, Directory.EnumerateFiles) is not { } file) continue;
                var manifest = extension == ".psd1" ? file : null;
                candidates.Add((manifest is null ? null : ManifestVersion(manifest), new Found(folder, manifest)));
                break;
            }
            var best = candidates.Where(c => !spec.Constrained || spec.Accepts(c.Version))
                .OrderByDescending(c => c.Version ?? new Version(0, 0)).Select(c => c.Found).FirstOrDefault();
            if (best is not null) return best;
        }
        throw NotFound(spec);
    }

    private static Found? FromPath(string path)
    {
        if (Directory.Exists(path))
        {
            var leaf = Path.GetFileName(path);
            if (Version.TryParse(leaf, out _)) leaf = Path.GetFileName(Path.GetDirectoryName(path)) ?? leaf;
            foreach (var extension in s_extensions)
                if (Child(path, leaf + extension, Directory.EnumerateFiles) is { } file)
                    return new Found(path, extension == ".psd1" ? file : null);
            return null;
        }
        if (!File.Exists(path)) return null;
        var folder = Path.GetDirectoryName(path)!;
        if (path.EndsWith(".psd1", StringComparison.OrdinalIgnoreCase)) return new Found(folder, path);
        var name = Path.GetFileNameWithoutExtension(path);
        var parent = Path.GetFileName(folder);
        if (Version.TryParse(parent, out _)) parent = Path.GetFileName(Path.GetDirectoryName(folder)) ?? parent;
        // A loose script file is granted by itself: its folder may hold anything.
        if (!string.Equals(parent, name, PathRules.Comparison)) return new Found(path, null);
        return new Found(folder, Child(folder, name + ".psd1", Directory.EnumerateFiles));
    }

    private static string? Child(string folder, string name, Func<string, IEnumerable<string>> list) =>
        list(folder).FirstOrDefault(p => string.Equals(Path.GetFileName(p), name, StringComparison.OrdinalIgnoreCase));

    private static HashtableAst Manifest(string path)
    {
        var ast = Parser.ParseFile(path, out _, out var errors);
        var table = errors.Length == 0
            && ast.EndBlock?.Statements is [PipelineAst { PipelineElements: [CommandExpressionAst { Expression: HashtableAst h }] }]
            ? h : null;
        return table ?? throw BadManifest($"'{path}' is not a module manifest");
    }

    private static object? Value(string manifest, string key)
    {
        foreach (var (name, value) in Manifest(manifest).KeyValuePairs)
        {
            if (name is not StringConstantExpressionAst s || !s.Value.Equals(key, StringComparison.OrdinalIgnoreCase)) continue;
            var expression = value is PipelineAst { PipelineElements: [CommandExpressionAst c] } ? c.Expression : null;
            try { return (expression ?? throw new InvalidOperationException()).SafeGetValue(); }
            catch (InvalidOperationException e)
            {
                throw BadManifest($"'{manifest}': {key} is not a constant, so it cannot be read without running it", e);
            }
        }
        return null;
    }

    private static Version? ManifestVersion(string manifest) =>
        Version.TryParse(Value(manifest, "ModuleVersion")?.ToString(), out var v) ? v : null;

    private static IEnumerable<Spec> RequiredModules(string manifest)
    {
        var value = Value(manifest, "RequiredModules");
        if (value is null) yield break;
        foreach (var item in value is object[] many ? many : new[] { value })
        {
            if (item is string name) { yield return new Spec(name); continue; }
            if (item is Hashtable table && table["ModuleName"]?.ToString() is { Length: > 0 } module)
            {
                static Version? Parse(object? o) => Version.TryParse(o?.ToString()?.Replace(".*", ".999999"), out var v) ? v : null;
                yield return new Spec(module, Parse(table["ModuleVersion"]), Parse(table["RequiredVersion"]), Parse(table["MaximumVersion"]));
                continue;
            }
            throw BadManifest($"'{manifest}': RequiredModules has an entry that is not a name or a module specification");
        }
    }
}
