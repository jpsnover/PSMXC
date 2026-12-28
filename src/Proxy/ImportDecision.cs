using System.Management.Automation;
using System.Text.RegularExpressions;

namespace Microsoft.PowerShell.Mxc.ProxyGeneration;

/// <summary>What a plain Import-Module, or a command that would auto-load a module, does with one name.</summary>
/// <param name="Contained">The module must run in a container.</param>
/// <param name="Path">The file to load, or null to pass the name on as it was written.</param>
internal sealed record ImportPlan(bool Contained, string? Path);

/// <summary>
/// Decides whether a module must be contained although the caller did not ask for it: by the machine's rules, by
/// $PSModuleMxcPolicy, or by Required = $true in its own manifest. Anything it can't decide is an error, and the caller
/// refuses the import.
/// </summary>
internal sealed partial class ImportDecision
{
    private readonly MachineContainment? _machine;
    private readonly List<ContainmentRule>? _user;
    private readonly SessionState _session;
    private readonly string? _modulePath = Environment.GetEnvironmentVariable("PSModulePath");

    /// <summary>Whether any rule exists. Without one, only a module's own manifest can ask for containment.</summary>
    public bool HasRules => _machine is { Rules.Count: > 0 } || _user is { Count: > 0 };

    public ImportDecision(SessionState session, MachineContainment? machine, object? userRules)
    {
        (_session, _machine) = (session, machine);
        if (userRules is not null)
            _user = MachineContainment.ParseUserRules(userRules);
    }

    public ImportPlan ForName(string name, Version? minimum = null, Version? maximum = null, Version? required = null, Guid? guid = null)
    {
        var files = ModuleLookup.Find(name, _session, _modulePath);
        if (files.Count == 0)
        {
            // The engine reports a module that doesn't exist. One that it finds and we don't can't be decided on.
            if (HasRules && EngineFinds(name)) throw Undecided($"{Names.Show(name)} was not imported: a rule may require containment for it, but which file the name means can't be determined. Use the full path of the module.");
            return new(false, null);
        }
        var contained = files.Select(MustContain).ToList();
        if (!contained.Contains(true))
        {
            foreach (var f in files) CheckLoadedWith(f);
            return new(false, null);
        }
        if (WildcardPattern.ContainsWildcardCharacters(name) && files.Select(static f => Path.ChangeExtension(f, null)).Distinct(ModuleSource.PathComparer).Count() > 1)
            throw Undecided($"{Names.Show(name)} was not imported: it matches several modules, of which {string.Join(", ", files.Where((_, i) => contained[i]).Select(static f => Path.GetFileNameWithoutExtension(f)).Distinct(StringComparer.OrdinalIgnoreCase))} must be contained. Import them one by one, by their full names.");
        // Some or all must be contained, so the file has to be certain: it is chosen here, and exactly that one is loaded.
        for (var i = 0; i < files.Count; i++)
        {
            if (!Fits(files[i], minimum, maximum, required, guid)) continue;
            if (contained[i]) return Contain(files[i]);
            CheckLoadedWith(files[i]);
            return new(false, files[i]);
        }
        throw NotFound(name, minimum, maximum, required, guid);
    }

    internal static MxcException NotFound(string name, Version? minimum, Version? maximum, Version? required, Guid? guid) =>
        ModuleSource.NotFound(name, ModuleLookup.IsRooted(name) ? name : null, null, minimum, maximum, required, guid);

    /// <summary>For a module that is known by its file, such as a PSModuleInfo.</summary>
    public ImportPlan ForFile(string path)
    {
        if (MustContain(path)) return Contain(path);
        CheckLoadedWith(path);
        return new(false, null);
    }

    // Modules this decision has contained already. They are imported before the ones decided on later.
    private readonly HashSet<string> _planned = new(StringComparer.OrdinalIgnoreCase);
    private ImportPlan Contain(string file)
    {
        _planned.Add(Path.GetFileNameWithoutExtension(file));
        // A script file whose manifest asks for containment is imported by the manifest, which has the policy.
        return new(true, AsksForContainment(file) ? Path.ChangeExtension(file, ".psd1") : file);
    }

    /// <summary>The first file a name means whose version fits, for a caller who asked for containment.</summary>
    public static string? Choose(string name, SessionState session, Version? minimum, Version? maximum, Version? required, Guid? guid) =>
        ModuleLookup.Find(name, session, Environment.GetEnvironmentVariable("PSModulePath")).FirstOrDefault(f => Fits(f, minimum, maximum, required, guid));

    private static bool Fits(string file, Version? minimum, Version? maximum, Version? required, Guid? guid)
    {
        if (minimum is null && maximum is null && required is null && guid is null) return true;
        // Only a manifest has a version or a GUID.
        if (!IsManifest(file)) return false;
        var module = ModuleSource.ForDecision(file);
        static Version Normal(Version v) => new(v.Major, v.Minor, Math.Max(v.Build, 0), Math.Max(v.Revision, 0));
        var version = Normal(module.Version);
        return (minimum is null || version >= Normal(minimum)) && (maximum is null || version <= Normal(maximum)) && (required is null || version == Normal(required))
            && (guid is null || module.Guid == guid);
    }

    private static bool IsManifest(string file) => file.EndsWith(".psd1", StringComparison.OrdinalIgnoreCase);

    private readonly Dictionary<string, bool> _decided = new(ModuleSource.PathComparer);
    private bool MustContain(string file)
    {
        if (_decided.TryGetValue(file, out var known)) return known;
        return _decided[file] = !IsOurs(file) && (AsksForContainment(file) || (HasRules && !IsInBox(file) && RuleContains(file)));
    }

    /// <summary>This module can't run in a container that it is needed to start.</summary>
    private static bool IsOurs(string file) =>
        ModuleSource.PathComparer.Equals(Path.GetDirectoryName(file), Path.GetDirectoryName(typeof(ImportDecision).Assembly.Location));

    /// <summary>
    /// A module that comes with PowerShell. No rule applies to it (design D52): D18 refuses its command names, so a rule
    /// could only make the shell unusable. Links are resolved on both sides, so that no other module can pass for one. The
    /// folder is the engine's own; $PSHOME is a variable.
    /// </summary>
    private static bool IsInBox(string file) => ModuleSource.IsUnder(ContainmentRule.RealPath(Path.GetFullPath(file)), s_engineFolder.Value);
    private static readonly Lazy<string> s_engineFolder = new(static () => ContainmentRule.RealPath(Path.GetDirectoryName(typeof(PSObject).Assembly.Location)!));

    /// <summary>Required = $true in the module's manifest, also when the import names the script file beside it.</summary>
    private static bool AsksForContainment(string file)
    {
        var manifest = IsManifest(file) ? file : Path.ChangeExtension(file, ".psd1");
               if (!File.Exists(manifest) || !ModuleMxcKey.IsMentioned(File.ReadAllText(manifest))) return false;
        return ModuleMxcKey.Read(StaticManifest.Read(manifest), ModuleSource.ForDecision(manifest))?.Required == true;
    }

    private bool RuleContains(string file)
    {
        var module = ModuleSource.ForDecision(file);
        (bool, string?)? signature = null;
        (bool, string?) Signature() => signature ??= module.Unreadable is { } why ? throw why : ModuleSignature.Check(module);
        var canVerify = OperatingSystem.IsWindows();
        if (_machine is not null && ContainmentRule.Decide(_machine.Rules, module, Signature, canVerify, strict: !_machine.AllowUserOverride) is { } rule) return rule.Policy is not null;
        return _user is not null && ContainmentRule.Decide(_user, module, Signature, canVerify, strict: false)?.Policy is not null;
    }

    // The engine loads these itself, without asking this command, so they are checked with the module that names them.
    [GeneratedRegex(@"^[^#\n]*\b(RequiredModules|NestedModules|RootModule|ModuleToProcess)\b", RegexOptions.IgnoreCase | RegexOptions.Multiline | RegexOptions.CultureInvariant)]
    private static partial Regex LoadsModules();

    private readonly HashSet<string> _checked = new(ModuleSource.PathComparer);
    private void CheckLoadedWith(string file)
    {
        if (!IsManifest(file) || IsOurs(file) || !_checked.Add(file) || !LoadsModules().IsMatch(File.ReadAllText(file))) return;
        var module = ModuleSource.ForDecision(file);
        if (HasRules && !IsInBox(file) && (module.HasComputedModules || module.Unreadable is not null))
            throw Undecided($"{module.Name} was not imported: a rule may require containment for the modules it loads, but {file} does not name them as constant data. Write RequiredModules, NestedModules and RootModule there as constants, or import {module.Name} with -MxcPolicy.");
        foreach (var name in module.Outside)
        {
            var from = name.StartsWith('.') ? Path.Combine(module.Base, name) : name;
            foreach (var needed in ModuleLookup.Find(from, _session, _modulePath))
            {
                if (!MustContain(needed)) { CheckLoadedWith(needed); continue; }
                var neededName = Path.GetFileNameWithoutExtension(needed);
                if (_planned.Contains(neededName) || Run(s_getModule, neededName).Count > 0) continue;
                throw new MxcException("MxcRequiredModuleContained", $"{module.Name} was not imported: it loads {neededName}, which must be contained, and PowerShell would load that in this process. Import {neededName} first, or import {module.Name} with -MxcPolicy.", "RequiredModules");
            }
        }
    }

    private bool EngineFinds(string name) => Run(s_listModule, name).Count > 0;

    private static readonly ScriptBlock s_getModule = ScriptBlock.Create("Microsoft.PowerShell.Core\\Get-Module -Name $args[0]"),
        s_listModule = ScriptBlock.Create("Microsoft.PowerShell.Core\\Get-Module -ListAvailable -Name $args[0] -ErrorAction Ignore");
    private ICollection<PSObject> Run(ScriptBlock script, string name) => _session.InvokeCommand.InvokeScript(_session, script, new object[] { name });

    private static MxcException Undecided(string message) => new("MxcContainmentUndecided", message, "Name");
}
