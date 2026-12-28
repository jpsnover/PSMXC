using System.Collections;
using System.Management.Automation;
using System.Management.Automation.Runspaces;
using System.Text.Json;

namespace Microsoft.PowerShell.Mxc.ProxyGeneration;

/// <summary>One ModuleContainment rule. Every condition in Match must hold.</summary>
internal sealed class ContainmentRule
{
    public string? NamePattern, PathPattern, Publisher;
    public bool? Signed;
    /// <summary>Null exempts the module from containment.</summary>
    public object? Policy;
    public PSLanguageMode? LanguageMode;

    public bool Matches(ModuleSource module, Func<(bool Signed, string? Publisher)> signature)
    {
        if (!MatchesNameAndPath(module)) return false;
        if (Signed is not null && signature().Signed != Signed) return false;
        return Publisher is null || (signature() is (true, { } subject) && WildcardPattern.Get(Publisher, WildcardOptions.IgnoreCase | WildcardOptions.CultureInvariant).IsMatch(subject));
    }

    private bool MatchesNameAndPath(ModuleSource module)
    {
        if (NamePattern is not null && !WildcardPattern.Get(NamePattern, WildcardOptions.IgnoreCase | WildcardOptions.CultureInvariant).IsMatch(module.Name)) return false;
        if (PathPattern is not null)
        {
            var options = ModuleSource.PathComparison == StringComparison.Ordinal ? WildcardOptions.None : WildcardOptions.IgnoreCase | WildcardOptions.CultureInvariant;
            var pattern = WildcardPattern.Get(OperatingSystem.IsWindows() ? PathPattern.Replace('/', '\\') : PathPattern, options);
            var real = RealPath(module.Path);
            // Through a link the module has two paths. A rule that contains needs one to match; one that exempts needs both.
            if (Policy is null ? !(pattern.IsMatch(module.Path) && pattern.IsMatch(real)) : !(pattern.IsMatch(module.Path) || pattern.IsMatch(real))) return false;
        }
        return true;
    }

    /// <summary>
    /// The first rule that matches, or null. Where signatures can't be checked (design D35) a module counts as unsigned,
    /// which must never free it: a rule that exempts doesn't match on a signature there. When a rule that contains was
    /// passed over for its signature condition and no later one contains the module, <paramref name="strict"/> refuses it.
    /// </summary>
    internal static ContainmentRule? Decide(IEnumerable<ContainmentRule> rules, ModuleSource module, Func<(bool Signed, string? Publisher)> signature, bool canVerify, bool strict)
    {
        ContainmentRule? decided = null;
        string? unverifiable = null;
        var number = 0;
        foreach (var rule in rules)
        {
            number++;
            if (canVerify || (rule.Signed is null && rule.Publisher is null))
            {
                if (!rule.Matches(module, signature)) continue;
            }
            else
            {
                // An unsigned module has no publisher, so the two conditions together match nothing on any system.
                if (rule.Policy is null || (rule.Signed == false && rule.Publisher is not null) || !rule.MatchesNameAndPath(module)) continue;
                if (rule.Signed != false)
                {
                    unverifiable ??= $"rule {number} ({(rule.Signed is null ? "" : "Signed: true, ")}{(rule.Publisher is null ? "" : $"Publisher: {rule.Publisher}, ")}MxcPolicy: {rule.Policy})";
                    continue;
                }
            }
            decided = rule;
            break;
        }
        if (strict && unverifiable is not null && decided?.Policy is null)
            throw new MxcException("MxcMachinePolicyUnverifiable", $"{module.Name} was not imported. The machine policy's {unverifiable} may apply to it, but only Windows can check signatures, and no later rule contains the module. An administrator can add a rule to {MachineContainment.ConfigPath} that contains it by name or path.", "ModuleContainment");
        return decided;
    }

    /// <summary>The path with every link on the way resolved, also the links inside the targets of links.</summary>
    internal static string RealPath(string path)
    {
        var root = Path.GetPathRoot(path)!;
        var rest = new Stack<string>(Split(path, root).Reverse());
        var current = root;
        var links = 0;
        while (rest.TryPop(out var part))
        {
            var next = Path.Combine(current, part);
            FileSystemInfo info = Directory.Exists(next) ? new DirectoryInfo(next) : new FileInfo(next);
            if (info.LinkTarget is null || info.ResolveLinkTarget(returnFinalTarget: false)?.FullName is not { } target) { current = next; continue; }
            if (++links > 64) throw new MxcException("MxcContainmentUndecided", $"{Names.Show(path)} was not imported: the path goes through more than 64 links, so it can't be told which module it is. Import the module by the path it really has, without links.", "Name");
            // From the top again: the target may go through links itself.
            root = current = Path.GetPathRoot(target)!;
            foreach (var p in Split(target, root).Reverse()) rest.Push(p);
        }
        return current;

        static string[] Split(string path, string root) => path[root.Length..].Split(Path.DirectorySeparatorChar, StringSplitOptions.RemoveEmptyEntries);
    }
}

/// <summary>
/// ModuleContainment in the machine's powershell.config.json (next to the engine, writable by administrators only).
/// The first matching rule decides. Anything that can't be understood is an error, never "no policy".
/// </summary>
internal sealed class MachineContainment
{
    public List<ContainmentRule> Rules { get; } = new();
    public bool AllowUserOverride { get; private set; }

    /// <summary>From the engine's own folder: a user can't redirect it with a variable or a setting.</summary>
    public static string ConfigPath => Path.Combine(Path.GetDirectoryName(typeof(PSObject).Assembly.Location)!, "powershell.config.json");

    public static MachineContainment? Load(string path)
    {
        if (!File.Exists(path)) return null;
        MxcException Bad(string why, Exception? inner = null) => new("MxcMachinePolicyInvalid", $"ModuleContainment in {path} can't be used, so no module is imported: {why}. An administrator has to correct that file.", "ModuleContainment", inner: inner);
        try
        {
            var text = File.ReadAllText(path);
            using var doc = JsonDocument.Parse(text, new JsonDocumentOptions { CommentHandling = JsonCommentHandling.Skip, AllowTrailingCommas = true });
            if (doc.RootElement.ValueKind != JsonValueKind.Object) throw Bad($"the file holds {doc.RootElement.ValueKind}, not a JSON object");
            JsonElement? found = null;
            foreach (var p in doc.RootElement.EnumerateObject())
            {
                if (!p.Name.Equals("ModuleContainment", StringComparison.OrdinalIgnoreCase)) continue;
                if (found is not null) throw Bad("it appears twice");
                found = p.Value;
            }
            if (found is null) return null;
            var result = new MachineContainment();
            var section = ToTable(found.Value) as Hashtable ?? throw Bad($"it is {Names.ShowValue(ToTable(found.Value))}, not an object");
            foreach (string key in section.Keys)
            {
                if (key.Equals("AllowUserOverride", StringComparison.OrdinalIgnoreCase)) result.AllowUserOverride = section[key] is bool b ? b : throw Bad($"AllowUserOverride is {Names.ShowValue(section[key])}, not true or false");
                else if (key.Equals("Rules", StringComparison.OrdinalIgnoreCase)) result.Rules.AddRange(ParseRules(section[key], Bad));
                else throw Bad($"{Names.Show(key)} is not a known setting; these are Rules and AllowUserOverride");
            }
            return result;
        }
        catch (Exception e) when (e is JsonException or IOException or UnauthorizedAccessException) { throw Bad(Names.Clause(e.Message), e); }
    }

    private static object? ToTable(JsonElement e) => e.ValueKind switch
    {
        JsonValueKind.Object => e.EnumerateObject().Aggregate(new Hashtable(StringComparer.OrdinalIgnoreCase), (h, p) => { h.Add(p.Name, ToTable(p.Value)); return h; }),
        JsonValueKind.Array => e.EnumerateArray().Select(ToTable).ToArray(),
        JsonValueKind.String => e.GetString(),
        JsonValueKind.True => true,
        JsonValueKind.False => false,
        JsonValueKind.Null => null,
        _ => e.GetRawText(),
    };

    /// <summary>The rules in $PSModuleMxcPolicy.</summary>
    internal static List<ContainmentRule> ParseUserRules(object? value) => ParseRules(value, static (why, e) => new MxcException("MxcDefaultPolicyInvalid",
        $"$PSModuleMxcPolicy can't be used, so no module is imported: {why}. Correct the variable: it holds one or more rules such as @{{ Match = @{{ Name = 'Contoso*' }}; MxcPolicy = 'Untrusted' }}.", "PSModuleMxcPolicy", inner: e)).ToList();

    /// <summary>Rules from JSON or from $PSModuleMxcPolicy, which has the same shape as hashtables.</summary>
    internal static IEnumerable<ContainmentRule> ParseRules(object? value, Func<string, Exception?, MxcException> bad)
    {
        value = value is PSObject o ? o.BaseObject : value;
        if (value is Hashtable single) value = new object?[] { single };
        if (value is not IEnumerable list || value is string) throw bad($"the rules are {Names.ShowValue(value)}, not a list", null);
        var number = 0;
        foreach (var raw in list)
        {
            number++;
            MxcException Wrong(string why) => bad($"rule {number}: {why}", null);
            var plain = raw is PSObject p ? p.BaseObject : raw;
            if (plain is not Hashtable t) throw Wrong($"it is {Names.ShowValue(plain)}, not an object");
            var rule = new ContainmentRule();
            var hasPolicy = false;
            foreach (string key in t.Keys)
            {
                var v = t[key] is PSObject w ? w.BaseObject : t[key];
                switch (key.ToLowerInvariant())
                {
                    case "match":
                        if (v is not Hashtable match) throw Wrong($"Match is {Names.ShowValue(v)}, not an object");
                        foreach (string condition in match.Keys)
                        {
                            var c = match[condition] is PSObject x ? x.BaseObject : match[condition];
                            switch (condition.ToLowerInvariant())
                            {
                                case "name" when c is string: rule.NamePattern = (string)c; break;
                                case "path" when c is string: rule.PathPattern = (string)c; break;
                                case "publisher" when c is string: rule.Publisher = (string)c; break;
                                case "signed" when c is bool: rule.Signed = (bool)c; break;
                                default: throw Wrong($"the condition {Names.Show(condition)} with the value {Names.ShowValue(c)} is not Name, Path or Publisher with a text, or Signed with true or false");
                            }
                        }
                        break;
                    case "mxcpolicy":
                        rule.Policy = v is null or string or MxcPolicy ? v : throw Wrong($"MxcPolicy is {Names.ShowValue(v)}, not a policy name or path");
                        if (v is "") throw Wrong("MxcPolicy is an empty text; use null to exempt modules");
                        hasPolicy = true;
                        break;
                    case "languagemode":
                        rule.LanguageMode = v switch
                        {
                            null => null,
                            PSLanguageMode m => m,
                            string s when Enum.TryParse<PSLanguageMode>(s, true, out var m) && Enum.IsDefined(m) => m,
                            _ => throw Wrong($"LanguageMode is {Names.ShowValue(v)}, not one of {string.Join(", ", Enum.GetNames<PSLanguageMode>())}"),
                        };
                        break;
                    default: throw Wrong($"{Names.Show(key)} is not a known setting; these are Match, MxcPolicy and LanguageMode");
                }
            }
            if (!hasPolicy) throw Wrong("it has no MxcPolicy; use null to exempt modules");
            yield return rule;
        }
    }
}

/// <summary>What the caller asked for on the command line. Null means not given.</summary>
internal sealed record ContainmentRequest(object? Policy, IMxcSession? Session, PSLanguageMode? LanguageMode, PSLanguageMode? EndpointLanguageMode,
    MxcStateSync? StateSync, MxcUngrantedLocation? OnUngrantedLocation, string[]? EnvironmentBackflow, bool AllowUnenforced);

/// <summary>Decides the policy a module runs under, from every source that has a say. It only ever gets stricter.</summary>
internal static class ContainmentPlanner
{
    public static MxcPolicy Plan(ModuleSource module, ContainmentRequest request, MachineContainment? machine, object? defaultRules, SessionState sessionState, Action<string> warn)
    {
        var policies = MxcServices.Get<IMxcPolicyService>();
        (bool, string?)? signature = null;
        (bool, string?) Signature() => signature ??= ModuleSignature.Check(module);

        var canVerify = OperatingSystem.IsWindows();
        var rule = machine is null ? null : ContainmentRule.Decide(machine.Rules, module, Signature, canVerify, strict: !machine.AllowUserOverride);
        // "Forced" means an administrator chose the policy and users may not loosen it.
        var forced = rule?.Policy is not null && machine!.AllowUserOverride == false;
        var given = request.Session?.Policy ?? (request.Policy is null ? null : policies.Resolve(request.Policy, sessionState));

        MxcPolicy? policy;
        PSLanguageMode? ruleMode = null, ownMode = module.Mxc?.LanguageMode;
        if (forced)
        {
            policy = policies.ResolveMachine((string)rule!.Policy!);
            ruleMode = rule.LanguageMode;
            RefuseLoosening(module, request, policy, ruleMode);
            if (given is not null) policy = policies.Intersect(policy, given);
        }
        else if (given is not null) policy = given.Clone();
        else if (rule?.Policy is string name) { policy = policies.ResolveMachine(name); ruleMode = rule.LanguageMode; }
        else
        {
            policy = null;
            if (rule is null && defaultRules is not null)
            {
                var user = ContainmentRule.Decide(MachineContainment.ParseUserRules(defaultRules), module, Signature, canVerify, strict: false);
                if (user?.Policy is not null) { policy = policies.Resolve(user.Policy, sessionState).Clone(); ruleMode = user.LanguageMode; }
            }
        }

        // Whatever the caller brings, the module's own policy narrows it further.
        if (module.Mxc?.PolicyPath is { } path)
        {
            var own = policies.Resolve(path, sessionState);
            if (ownMode is null || Strictness(own.Sidecar.LanguageMode) > Strictness(ownMode.Value)) ownMode = own.Sidecar.LanguageMode;
            policy = policy is null ? own.Clone() : policies.Intersect(policy, own);
        }
        if (policy is null)
            throw new MxcException("MxcPolicyRequired", module.Mxc?.Required == true
                ? $"{module.Name} must be contained (Required in the Mxc key of {module.Path}), but no policy applies to it. Pass one with -MxcPolicy; New-MxcPolicy -ForModule {module.Name} makes one."
                : $"{module.Name} was not imported, because no policy applies to it. Pass one with -MxcPolicy; New-MxcPolicy -ForModule {module.Name} makes one. To load the module in this process instead, use Import-Module.", "MxcPolicy");
        policy = policy.Clone();
        policy.Name ??= given?.Name ?? module.Name;

        var side = policy.Sidecar;
        var wanted = request.LanguageMode ?? side.LanguageMode;
        side.LanguageMode = Strictest(wanted, side.LanguageMode, ruleMode, ownMode, request.LanguageMode is not null && !forced);
        if (request.LanguageMode is { } asked && asked != side.LanguageMode)
            warn($"{module.Name} runs in {side.LanguageMode}, not {asked}: the module or a policy asks for the stricter mode.");
        if (request.EndpointLanguageMode is { } endpoint) side.EndpointLanguageMode = endpoint;
        if (request.StateSync is { } sync) side.StateSync = sync;
        if (request.OnUngrantedLocation is { } ungranted) side.OnUngrantedLocation = ungranted;
        if (request.EnvironmentBackflow is { } backflow) side.EnvironmentBackflow = backflow.ToList();

        if (request.Session is { } session)
        {
            // A running container can't be narrowed, so it must already be at least as strict as the result.
            var differ = new List<string>();
            if (session.Options.LanguageMode != side.LanguageMode) differ.Add($"LanguageMode is {side.LanguageMode} for the module and {session.Options.LanguageMode} in the session");
            if (session.Options.EndpointLanguageMode != side.EndpointLanguageMode) differ.Add($"EndpointLanguageMode is {side.EndpointLanguageMode} for the module and {session.Options.EndpointLanguageMode} in the session");
            if (policies.GetHash(session.Policy) != policies.GetHash(policy)) differ.Add($"the policy that applies to the module ({policy}) is not the session's ({session.Policy})");
            if (differ.Count > 0)
                throw new MxcException("MxcSessionMismatch", $"The session {session.Name} can't be used for {module.Name}: {string.Join("; ", differ)}. Import the module without -MxcSession, which starts a session that fits, or make a session with these settings.", "MxcSession", policy);
        }
        Check(module, policy, request.AllowUnenforced, warn);
        return policy;
    }

    /// <summary>
    /// The caller may choose a looser mode than the policy's default, but not looser than the machine's rule or the
    /// module's own request.
    /// </summary>
    private static PSLanguageMode Strictest(PSLanguageMode wanted, PSLanguageMode policy, PSLanguageMode? rule, PSLanguageMode? module, bool callerChose)
    {
        var result = wanted;
        foreach (var m in new[] { callerChose ? null : policy, rule, module })
            if (m is { } mode && Strictness(mode) > Strictness(result)) result = mode;
        return result;
    }

    internal static int Strictness(PSLanguageMode m) => m switch
    {
        PSLanguageMode.FullLanguage => 0, PSLanguageMode.ConstrainedLanguage => 1, PSLanguageMode.RestrictedLanguage => 2, _ => 3,
    };

    private static void RefuseLoosening(ModuleSource module, ContainmentRequest r, MxcPolicy machine, PSLanguageMode? mode)
    {
        var side = machine.Sidecar;
        var floor = mode is { } m && Strictness(m) > Strictness(side.LanguageMode) ? m : side.LanguageMode;
        // Increasing: None, HostToContainer, Bidirectional.
        static int Flow(MxcStateSync s) => s switch { MxcStateSync.None => 0, MxcStateSync.HostToContainer => 1, _ => 2 };
        var field = r.AllowUnenforced ? "AllowUnenforced"
            : r.LanguageMode is { } l && Strictness(l) < Strictness(floor) ? "LanguageMode"
            : r.EndpointLanguageMode is { } e && Strictness(e) < Strictness(side.EndpointLanguageMode) ? "EndpointLanguageMode"
            : r.StateSync is { } s && Flow(s) > Flow(side.StateSync) ? "StateSync"
            : r.EnvironmentBackflow is { } b && b.Except(side.EnvironmentBackflow, StringComparer.OrdinalIgnoreCase).Any() ? "EnvironmentBackflow"
            : r.OnUngrantedLocation is { } u && u != side.OnUngrantedLocation && u != MxcUngrantedLocation.Error ? "OnUngrantedLocation" : null;
        if (field is not null)
            throw new MxcException("MxcMachinePolicyOverride", $"{module.Name} was not imported: the machine's policy for it, {machine}, does not allow -{field} to loosen it. Leave -{field} out. Only an administrator can change the rule, in {MachineContainment.ConfigPath}.", field, machine);
    }

    /// <summary>Refusals that hold for every contained import.</summary>
    internal static void Check(ModuleSource module, MxcPolicy policy, bool allowUnenforced, Action<string> warn)
    {
        var policies = MxcServices.Get<IMxcPolicyService>();
        if (PermissiveField(policy) is { } field)
            throw new MxcException("MxcPermissivePolicy", $"The policy {policy} was refused for {module.Name}: {field} allows what it should deny. Take that setting out of the policy. To record what the module needs, use Invoke-MxcLearning.", field, policy);
        // The host loads script from the proxy cache and policies from their stores. A container that could change or
        // replace those files could run code in the host (design D34), so -AllowUnenforced doesn't lift this.
        if (policies.FindWritableHostFolder(policy) is { } trusted)
            throw new MxcException("MxcHostFolderWritable", $"The policy {policy} was refused for {module.Name}: it lets the container change or replace {trusted.Name} ({trusted.Path}), whose files this shell trusts. Grant a narrower folder instead, one that is neither above nor inside it. A deny is not enough, because the container could rename a folder above it. If that path is not a plain local path (it is not fully qualified, starts with a device prefix such as \\\\?\\, or is a share of this computer), no grant helps: change the setting it comes from to the plain local path.", "filesystem.readwritePaths", policy);
        var gaps = policies.GetEnforcementGaps(policy);
        if (gaps.Count > 0)
        {
            var list = string.Join("; ", gaps.Select(g => $"{g.Field} ({g.Backend}: {g.Reason})"));
            if (!allowUnenforced) throw new MxcException("MxcUnenforcedPolicy", $"The policy {policy} was refused for {module.Name}, because part of it would not be enforced here: {list}. Take those fields out of the policy, or accept the gaps with -AllowUnenforced.", gaps[0].Field, policy);
            warn($"{module.Name} (MXC {policy}): not enforced here: {list}.");
        }
        if (!policies.IsPathGranted(policy, module.Path, write: false))
            warn($"{module.Name} (MXC {policy}): the policy does not grant read access to {module.Base}, so the module may not load. New-MxcPolicy -ForModule adds it.");
    }

    /// <summary>The setting that turns denials into allow-and-record, wherever a policy file could hide it.</summary>
    internal static string? PermissiveField(MxcPolicy policy)
    {
        if (policy.Capabilities.Any(c => c.Contains("permissive", StringComparison.OrdinalIgnoreCase))) return "processContainer.capabilities";
        foreach (var (section, json) in policy.ExtensionJson)
        {
            try
            {
                using var doc = JsonDocument.Parse(json);
                if (Find(doc.RootElement, section) is { } field) return field;
            }
            catch (JsonException e) { throw new MxcException("MxcPolicyInvalid", $"The policy {policy} was refused: its section {section} is not valid JSON: {Names.Clause(e.Message)}. Correct that section.", section, policy, e); }
        }
        return null;

        static string? Find(JsonElement e, string path)
        {
            if (e.ValueKind == JsonValueKind.Array)
            {
                foreach (var item in e.EnumerateArray())
                    if ((item.ValueKind == JsonValueKind.String && item.GetString()!.Contains("permissive", StringComparison.OrdinalIgnoreCase) ? path : Find(item, path)) is { } hit) return hit;
                return null;
            }
            if (e.ValueKind != JsonValueKind.Object) return null;
            foreach (var p in e.EnumerateObject())
            {
                var here = path + "." + p.Name;
                if (p.Name.Contains("permissive", StringComparison.OrdinalIgnoreCase) && p.Value.ValueKind is not (JsonValueKind.False or JsonValueKind.Null)) return here;
                if (path.EndsWith("captureDenials", StringComparison.OrdinalIgnoreCase) && p.Name.Equals("mode", StringComparison.OrdinalIgnoreCase)
                    && !(p.Value.ValueKind == JsonValueKind.String && p.Value.GetString()!.Equals("block", StringComparison.OrdinalIgnoreCase))) return here;
                if (Find(p.Value, here) is { } hit) return hit;
            }
            return null;
        }
    }
}

/// <summary>Whether every file of a module carries a valid Authenticode signature, and by whom.</summary>
internal static class ModuleSignature
{
    public static (bool Signed, string? Publisher) Check(ModuleSource module)
    {
        // PowerShell checks signatures on Windows only; elsewhere nothing counts as signed.
        if (!OperatingSystem.IsWindows()) return (false, null);
        var files = module.KeyFiles().Where(f => Path.GetExtension(f).ToLowerInvariant() is ".ps1" or ".psm1" or ".psd1" or ".ps1xml" or ".dll" or ".exe" or ".cdxml").ToArray();
        // A fresh runspace, so nothing in the user's session can stand in for the real cmdlet.
        using var runspace = RunspaceFactory.CreateRunspace(InitialSessionState.CreateDefault());
        runspace.Open();
        using var ps = System.Management.Automation.PowerShell.Create(runspace);
        ps.AddCommand("Microsoft.PowerShell.Security\\Get-AuthenticodeSignature").AddParameter("LiteralPath", files);
        var results = ps.Invoke<Signature>();
        if (ps.HadErrors || files.Length == 0 || results.Count != files.Length || results.Any(r => r.Status != SignatureStatus.Valid)) return (false, null);
        var subjects = results.Select(r => r.SignerCertificate?.Subject).Distinct().ToList();
        return (true, subjects.Count == 1 ? subjects[0] : null);
    }
}
