using System.Globalization;
using System.Management.Automation;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;

namespace Microsoft.PowerShell.Mxc;

/// <summary>Registers the policy service when the module is imported.</summary>
public sealed class MxcPolicyModuleInitializer : IModuleAssemblyInitializer
{
    public void OnImport()
    {
        MxcServices.Register<IMxcPolicyService>(new MxcPolicyService());
        // Three places, so that the executor, what it loads beside it and any link to it are all out of reach.
        MxcHostFolders.Register("the MXC executor", Executor.Protected);
        MxcHostFolders.Register("the MXC executor's folder", () => Path.GetDirectoryName(Executor.Protected()));
        MxcHostFolders.Register("the folder the MXC executor links to", Executor.LinkedFolder);
        MxcHostFolders.Register("the search path of the programs MXC runs", () =>
        {
            var search = HostPrograms.Search();
            return search.Found.Concat(search.Programs);
        });
        // A refusal gives only the registered name and the folder, so each program that may be missing has its own.
        foreach (var program in HostPrograms.Names)
        {
            MxcHostFolders.Register($"a PATH folder, trusted while {program} is not on PATH because MXC would run one put there", () =>
            {
                var search = HostPrograms.Search();
                return search.Missing.Contains(program) ? search.Beyond : Enumerable.Empty<string>();
            });
        }
        // Where later WSL containers get their image from, which they run with their own policy's grants.
        MxcHostFolders.Register("the WSL container image store", () => OperatingSystem.IsWindows() ? WslcRules.ProtectedStore() : null);
        // Before it exists too, so that no container can put one there for the first session.
        MxcHostFolders.Register("the WSL session image store", () => OperatingSystem.IsWindows() ? WslcRules.SessionStores : null);
        // What later microVMs are started from. What the host runs for one is beside the module, which is protected.
        MxcHostFolders.Register("the microVM template store", () => OperatingSystem.IsWindows() ? MicroVmRules.Store : null);
        // A runtime the user keeps elsewhere holds programs the host runs, so no container may write it either.
        MxcHostFolders.Register("the microVM runtime (ACI_EDGE_SANDBOXES_AGENT_ARTIFACTS_DIR)", () => OperatingSystem.IsWindows() ? MicroVmRules.RuntimeOverride : null);
        MxcHostFolders.Register("the per-user policy store",() => PolicyStore.Root(MxcPolicyScope.CurrentUser));
        MxcHostFolders.Register("the per-machine policy store", () => PolicyStore.Root(MxcPolicyScope.AllUsers));
    }
}

internal sealed class MxcPolicyService : IMxcPolicyService
{
    public MxcPolicy Resolve(object policy, SessionState? sessionState)
    {
        // Runs in the caller's own scope, so it must declare nothing, not even a parameter (D38).
        Action<string>? warn = sessionState is null ? null : message =>
            sessionState.InvokeCommand.InvokeScript(false, ScriptBlock.Create("Write-Warning $args[0]"), null, message);
        return Resolve(policy, sessionState, warn);
    }

    /// <summary>A cmdlet passes its own WriteWarning, so -WarningVariable and -WarningAction apply.</summary>
    internal MxcPolicy Resolve(object policy, SessionState? sessionState, Action<string>? warn)
    {
        var value = policy is PSObject o ? o.BaseObject : policy;
        switch (value)
        {
            case MxcPolicy p:
                using (LinkLookups.Share()) PolicyValidator.Validate(p);
                return p.Clone();
            case FileInfo file:
                return FromFile(file.FullName, warn);
            case string text when !string.IsNullOrWhiteSpace(text):
                if (PolicyStore.IsName(text)) return ByName(text, warn);
                return FromFile(FilePath(text, sessionState), warn);
            default:
                throw new MxcException("MxcPolicyNotFound",
                    $"No MXC policy was found: a policy is an MxcPolicy object, a registered name or a path to MXC JSON, not {(value is null ? "null" : value is string ? "a blank string" : $"a {value.GetType().Name}")}. " +
                    "Pass what New-MxcPolicy or Get-MxcPolicy returns, or a name that Get-MxcPolicy lists.");
        }
    }

    public MxcPolicy ResolveMachine(string nameOrPath)
    {
        if (string.IsNullOrWhiteSpace(nameOrPath))
            throw new MxcException("MxcPolicyNotFound",
                "The machine policy was not loaded: no name or path was given. Set it to the name of a policy registered with Register-MxcPolicy -Scope AllUsers, or to the full path of its .mxc.json file.");
        if (PolicyStore.IsName(nameOrPath))
        {
            var file = PolicyStore.Find(nameOrPath, MxcPolicyScope.AllUsers)
                ?? throw new MxcException("MxcPolicyNotFound",
                    $"The machine policy was not loaded: the machine policy store '{PolicyStore.Root(MxcPolicyScope.AllUsers)}' has no policy named '{nameOrPath}'. " +
                    "Register it from an elevated shell with Register-MxcPolicy -Scope AllUsers, or correct the name; Get-MxcPolicy -Scope AllUsers lists them.");
            return Machine(Named(file), file);
        }
        var problem = PathRules.Problem(nameOrPath, out var full);
        if (problem is not null)
            throw new MxcException("MxcMachinePolicyPath",
                $"The machine policy was not loaded: the machine policy path '{nameOrPath}' {problem}. Give the full local path of its .mxc.json file.");
        return Machine(PolicyFile.Load(full), full);
    }

    /// <summary>A policy read from a path the user gave, which may be where the policy lets a container write (D43).</summary>
    internal static MxcPolicy FromFile(string path, Action<string>? warn)
    {
        var policy = PolicyFile.Load(path);
        if (warn is not null && Rewritable(policy, path) is { } file)
            warn($"The policy lets contained code change, replace or create '{file}', which it is read from: the next launch that reads it may grant more than this one. Register it with Register-MxcPolicy, or keep it outside the folders it grants.");
        return policy;
    }

    private static MxcPolicy Machine(MxcPolicy policy, string path) =>
        Rewritable(policy, path) is not { } file ? policy
        : throw new MxcException("MxcPolicyRewritable",
            $"The machine policy '{policy}' is refused: it lets contained code change, replace or create '{file}', which it is read from (filesystem.readwritePaths). Move it outside the folders it grants.",
            "filesystem.readwritePaths", policy);

    /// <summary>The policy's file or sidecar, there or not, that a container under it could write; or null.</summary>
    private static string? Rewritable(MxcPolicy policy, string path)
    {
        using var shared = LinkLookups.Share();
        var rules = new FileRuleSet(policy, grantsInAnyCase: true);
        return new[] { path, PolicyFile.SidecarPath(path) }.FirstOrDefault(f => HostFolders.Exposes(policy, rules, f));
    }

    private static MxcPolicy ByName(string name, Action<string>? warn)
    {
        var machine = PolicyStore.Find(name, MxcPolicyScope.AllUsers);
        var user = PolicyStore.Find(name, MxcPolicyScope.CurrentUser);
        if (machine is not null)
        {
            if (user is not null) warn?.Invoke($"The machine policy '{name}' takes precedence over your user policy of the same name.");
            return Named(machine);
        }
        return Named(user ?? throw new MxcException("MxcPolicyNotFound",
            $"There is no registered policy named '{name}'. To use a file, give its path. Get-MxcPolicy lists the registered ones."));
    }

    /// <summary>A registered policy is known by its name in the store, whatever its sidecar says.</summary>
    private static MxcPolicy Named(string file)
    {
        var policy = PolicyFile.Load(file);
        policy.Name = PolicyStore.NameOf(file);
        return policy;
    }

    private static string FilePath(string text, SessionState? sessionState)
    {
        if (sessionState is null)
        {
            return Path.IsPathFullyQualified(text) ? text
                : throw new MxcException("MxcPolicyNotFound",
                    $"The MXC policy was not loaded: '{text}' is not a registered name or a fully qualified path. Give a name that Get-MxcPolicy lists, or the full path of a .mxc.json file.");
        }
        try
        {
            var path = sessionState.Path.GetUnresolvedProviderPathFromPSPath(text, out var provider, out _);
            return provider.Name == "FileSystem" ? path
                : throw new MxcException("MxcPolicyNotFound",
                    $"The MXC policy was not loaded: '{text}' is not a file system path. Give the path of a .mxc.json file on a drive.");
        }
        catch (Exception e) when (e is System.Management.Automation.DriveNotFoundException or ProviderNotFoundException)
        {
            throw new MxcException("MxcPolicyNotFound",
                $"The MXC policy was not loaded from '{text}': {e.Message} Give the path of a .mxc.json file on a drive that exists, or a registered name.", inner: e);
        }
    }

    public string ToMxcJson(MxcPolicy policy, MxcProcessSpec? process)
    {
        using var shared = LinkLookups.Share();
        PolicyValidator.Validate(policy);
        var platform = Backends.Current;
        var backend = Backends.Resolve(policy.Containment, platform);
        if (Backends.PlatformOf(backend) != platform)
            throw PolicyValidator.Invalid("containment", $"'{policy.Containment}' is not available on {platform}", policy,
                next: $"Use containment 'process', which picks this system's backend, or run the policy on {Backends.PlatformOf(backend)}.");
        // The executor refuses sections that belong to another backend; say which field before it does.
        if (backend != Backends.ProcessContainer && (policy.Capabilities.Count > 0 || policy.ExtensionJson.ContainsKey("processContainer")))
            throw PolicyValidator.Invalid(policy.Capabilities.Count > 0 ? "processContainer.capabilities" : "processContainer",
                $"applies only to the Windows process container, not {backend}", policy,
                next: "Remove it (the Capabilities property, or the processContainer section of the file), or use containment 'processcontainer' on Windows.");
        // What the backend itself cannot take.
        MxcException NotTaken(string field, string reason) => PolicyValidator.Invalid(field, reason, policy,
            next: $"Change {field} to what {backend} supports, or choose another backend with New-MxcPolicy -Containment; Get-MxcBackend shows what each enforces.");
        if (backend == Backends.IsolationSession && Enforcement.SessionRefusals(policy).FirstOrDefault() is { Field: { } field } refused)
            throw NotTaken(field, refused.Reason);
        if (backend == Backends.Wslc && WslcRules.Refusals(policy, local: true).FirstOrDefault() is { Field: { } wslField } wsl)
            throw NotTaken(wslField, wsl.Reason);
        if (backend == Backends.MicroVm && MicroVmRules.Refusals(policy, local: true).FirstOrDefault() is { Field: { } vmField } vm)
            throw NotTaken(vmField, vm.Reason);
        if (backend == Backends.MicroVm && process is not null && OperatingSystem.IsWindows()
            && RuntimeInformation.OSArchitecture == Architecture.X64 && MicroVmRules.Missing(policy) is { } missing)
            throw new MxcException("MxcBackendUnavailable", missing, "containment", policy);
        if (process is not null) ValidateProcess(policy, process, backend);
        LaunchRules.RefuseWritableLinks(policy);
        // What is changed here depends on this machine's files, so it is not part of the policy or its hash.
        var request = LaunchRules.WithoutRepeatedGrants(policy);
        if (backend is Backends.Wslc or Backends.MicroVm)
        {
            request = request.Clone();
            Respell(request.ReadOnlyPaths);
            Respell(request.ReadWritePaths);
            if (!string.IsNullOrEmpty(process?.WorkingDirectory) && PathRules.Problem(process.WorkingDirectory, out var folder, allowRoot: true) is null)
                process = process with { WorkingDirectory = WslcRules.DiskSpelling(folder) };
        }
        if (DisplaySockets.Analyze(policy).Deny is { Count: > 0 } sockets)
        {
            request = request.Clone();
            request.DeniedPaths.AddRange(sockets);
        }
        var document = PolicyJson.Document(request, process);
        if (backend == Backends.IsolationSession)
        {
            // MXC refuses any ui section here. What the policy restricts in it is an enforcement gap, as elsewhere.
            document.Remove("ui");
            // And it refuses variables unless they are added to those the agent user starts with, never the host's.
            if (document["process"] is { } started) started["inheritDefaultEnv"] = true;
        }
        if (backend == Backends.Wslc)
        {
            // As above: MXC refuses the section, and what it restricts is an enforcement gap.
            document.Remove("ui");
            // The image's own PATH and HOME, without which no command is found. Nothing of the host's is added.
            if (document["process"] is { } started) started["inheritDefaultEnv"] = true;
        }
        if (backend == Backends.MicroVm) MicroVmRules.Shape(document);
        return PolicyJson.Write(document, indented: false);
    }

    private static void Respell(List<string> paths)
    {
        for (var i = 0; i < paths.Count; i++)
            if (PathRules.Problem(paths[i], out var normalized, allowRoot: true) is null)
                paths[i] = WslcRules.DiskSpelling(normalized);
    }

    private static void ValidateProcess(MxcPolicy policy, MxcProcessSpec process, string backend)
    {
        if (string.IsNullOrWhiteSpace(process.CommandLine) || process.CommandLine.Contains('\0'))
            throw PolicyValidator.Invalid("process.commandLine", "is empty or has a null character", policy);
        if (!string.IsNullOrEmpty(process.WorkingDirectory))
        {
            var problem = backend is Backends.Wslc or Backends.MicroVm
                ? WslcRules.WorkingDirectoryProblem(policy, process.WorkingDirectory, backend == Backends.Wslc ? "a WSL container" : "a microVM")
                : PathRules.Problem(process.WorkingDirectory, out _, allowRoot: true);
            if (problem is not null) throw PolicyValidator.Invalid("process.cwd", $"'{process.WorkingDirectory}' {problem}", policy,
                next: "Name a folder the policy grants with -WorkingDirectory, or grant this one with Add-MxcFileRule.");
        }
        if (process.TimeoutMilliseconds < 0) throw PolicyValidator.Invalid("process.timeout", $"{process.TimeoutMilliseconds} ms is negative", policy,
            next: "Give a timeout of zero or more.");
        foreach (var (name, value) in process.Environment)
        {
            if (name.Length == 0 || name.Contains('=') || name.Contains('\0') || value is null || value.Contains('\0'))
                throw PolicyValidator.Invalid("process.env", $"'{name}' is not a usable variable", policy,
                    next: "Remove that variable from the environment, or deny it with Set-MxcEnvironmentRule -Deny.");
        }
        if (Backends.PlatformOf(backend) == MxcPlatform.Windows && backend is not (Backends.Wslc or Backends.MicroVm or Backends.IsolationSession))
        {
            var missing = new[] { "SYSTEMROOT", "LOCALAPPDATA" }
                .Where(n => !process.Environment.Keys.Contains(n, StringComparer.OrdinalIgnoreCase)).ToList();
            if (missing.Count > 0)
                throw PolicyValidator.Invalid("process.env", $"a Windows process container needs {string.Join(" and ", missing)}", policy,
                    next: "Pass the environment through IMxcPolicyService.FilterEnvironment, which adds them.");
        }
    }

    public string GetHash(MxcPolicy policy)
    {
        using var shared = LinkLookups.Share();
        PolicyValidator.Validate(policy);
        var text = PolicyJson.Write(PolicyJson.Document(policy, process: null, canonical: true), indented: false)
            + "\n" + PolicyJson.Write(PolicyJson.Sidecar(policy, canonical: true), indented: false);
        return Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(text))).ToLowerInvariant();
    }

    public IReadOnlyList<MxcEnforcementGap> GetEnforcementGaps(MxcPolicy policy)
    {
        using var shared = LinkLookups.Share();
        PolicyValidator.Validate(policy);
        var platform = Backends.Current;
        var backend = Backends.Resolve(policy.Containment, platform);
        var gaps = Enforcement.Analyze(policy, backend);
        if (Backends.PlatformOf(backend) != platform)
            gaps.Insert(0, new MxcEnforcementGap(backend, "containment", $"{backend} is not available on {platform}"));
        return gaps;
    }

    private static readonly string[] s_windowsPlaces =
    {
        "PATH", "PATHEXT", "HOME", "HOMEDRIVE", "HOMEPATH", "TEMP", "TMP", "TMPDIR", "PSModulePath", "ComSpec", "OS",
        "SystemRoot", "SystemDrive", "windir", "DriverData", "LOCALAPPDATA", "APPDATA", "USERPROFILE", "ALLUSERSPROFILE",
        "PUBLIC", "ProgramData", "ProgramFiles", "ProgramFiles(x86)", "ProgramW6432", "CommonProgramFiles",
        "CommonProgramFiles(x86)", "CommonProgramW6432",
    };

    // And who the user is, which a session container has of its own. So are the OneDrive* folders.
    private static readonly string[] s_windowsUser =
        { "USERNAME", "USERDOMAIN", "USERDOMAIN_ROAMINGPROFILE", "HOMESHARE", "LOGONSERVER" };

    public IReadOnlyDictionary<string, string> FilterEnvironment(MxcPolicy policy, IReadOnlyDictionary<string, string> environment) =>
        FilterEnvironment(policy, environment, Backends.Current, Environment.GetEnvironmentVariable);

    internal static IReadOnlyDictionary<string, string> FilterEnvironment(MxcPolicy policy,
        IReadOnlyDictionary<string, string> environment, MxcPlatform platform, Func<string, string?> host)
    {
        var comparer = platform == MxcPlatform.Windows ? StringComparer.OrdinalIgnoreCase : StringComparer.Ordinal;
        // Invariant: under tr-TR, 'i' and 'I' are different letters and '*CREDENTIAL*' would miss 'aws_credential_file'.
        const WildcardOptions AnyCase = WildcardOptions.IgnoreCase | WildcardOptions.CultureInvariant;
        var allowOptions = platform == MxcPlatform.Windows ? AnyCase : WildcardOptions.CultureInvariant;
        var allow = policy.Sidecar.EnvironmentAllow.Select(p => WildcardPattern.Get(p, allowOptions)).ToList();
        // Deny ignores case everywhere, so '*TOKEN*' also catches 'github_token'.
        var deny = policy.Sidecar.EnvironmentDeny.Select(p => WildcardPattern.Get(p, AnyCase)).ToList();

        var result = new SortedDictionary<string, string>(comparer);
        foreach (var (name, value) in environment)
        {
            // Names starting with '=' are Windows' hidden per-drive directories.
            if (name.Length == 0 || name.Contains('=') || name.Contains('\0') || value is null || value.Contains('\0')) continue;
            if (allow.Any(p => p.IsMatch(name)) && !deny.Any(p => p.IsMatch(name))) result[name] = value;
        }

        var other = platform == MxcPlatform.Windows ? Backends.Resolve(policy.Containment, platform) : null;
        if (other is Backends.Wslc or Backends.MicroVm or Backends.IsolationSession)
        {
            // Neither a Linux container nor another user has a use for what says where things are here: Windows' PATH
            // would leave the one finding no command, and the host's profile folders would replace the other's own.
            // Nothing is added. A value that is not the host's was asked for, and stays.
            IEnumerable<string> hosts = s_windowsPlaces;
            if (other == Backends.IsolationSession)
                hosts = hosts.Concat(s_windowsUser)
                    .Concat(result.Keys.Where(n => n.StartsWith("OneDrive", StringComparison.OrdinalIgnoreCase)));
            foreach (var name in hosts.ToList())
                if (result.TryGetValue(name, out var value) && value == host(name)) result.Remove(name);
            return result;
        }

        foreach (var name in platform == MxcPlatform.Windows ? new[] { "SYSTEMROOT", "LOCALAPPDATA" } : new[] { "PATH", "HOME" })
        {
            if (result.ContainsKey(name)) continue;
            var value = environment.FirstOrDefault(e => comparer.Equals(e.Key, name)).Value ?? host(name) ?? name switch
            {
                "SYSTEMROOT" => Environment.GetFolderPath(Environment.SpecialFolder.Windows),
                "LOCALAPPDATA" => Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
                "PATH" => "/usr/local/bin:/usr/bin:/bin",
                _ => "/tmp",
            };
            result[name] = value;
        }

        const string Runtime = "XDG_RUNTIME_DIR";
        if (platform == MxcPlatform.Linux && result.TryGetValue(Runtime, out var folder) && !CanWriteThere(policy, folder))
            result.Remove(Runtime);
        return result;
    }

    /// <summary>
    /// Linux programs create files in their runtime folder, pwsh its named mutexes among them, and fail where they
    /// cannot. A container that is not told of the folder does without it.
    /// </summary>
    private static bool CanWriteThere(MxcPolicy policy, string folder) =>
        // Both, because only the question about reading asks whether the path, links and all, works in the container.
        Granted(policy, folder, write: false) && Granted(policy, folder, write: true)
        // A display socket folder that a broad grant covers is denied in the request (D19).
        && !DisplaySockets.Analyze(policy).Deny.Any(d => PathRules.Physical(Path.GetFullPath(folder)) is { } real && PathRules.IsUnder(real, d));

    /// <summary>
    /// Callers ask two questions, and each is answered on the safe side. Read (may I rely on the container having
    /// this path?): the path must work there. Write (could the container change what this path refers to?): only where
    /// the path leads counts, so a link the container lacks does not hide a writable folder from the host.
    /// </summary>
    public bool IsPathGranted(MxcPolicy policy, string fullPath, bool write) => Granted(policy, fullPath, write);

    private static bool Granted(MxcPolicy policy, string fullPath, bool write)
    {
        using var shared = LinkLookups.Share();
        if (PathRules.Problem(fullPath, out var normalized, allowRoot: true) is not null) return false;
        var physical = PathRules.Physical(normalized);
        if (physical is null) return false;
        var rules = new FileRuleSet(policy);
        var (level, _) = rules.Evaluate(physical);
        if (level < (write ? FileAccessLevel.Write : FileAccessLevel.Read)) return false;
        return write || !rules.HasOwnMounts || rules.Reaches(normalized);
    }

    public MxcHostFolder? FindWritableHostFolder(MxcPolicy policy)
    {
        using var shared = LinkLookups.Share();
        return HostFolders.FindWritable(policy);
    }

    public MxcPolicy Intersect(MxcPolicy left, MxcPolicy right)
    {
        using var shared = LinkLookups.Share();
        return PolicyMerge.Merge(left, right, MxcMergeMode.Intersect);
    }

    public IReadOnlyList<MxcDenial> ReadDenials(string json)
    {
        static MxcException Bad(string reason, Exception? inner = null) => new("MxcDenialsInvalid",
            $"The denials could not be read: the denial report {reason.TrimEnd('.')}. Record it again with Invoke-MxcLearning or -MxcDenialVariable, and keep contained code from writing where it is kept.", inner: inner);
        JsonDocument document;
        try { document = JsonDocument.Parse(json); }
        catch (Exception e) when (e is JsonException or ArgumentException) { throw Bad("is not valid JSON: " + e.Message, e); }
        using (document)
        {
            // A string may escape half a surrogate pair, which parses and only fails when it is read or compared.
            try { return Records(document); }
            catch (InvalidOperationException e) { throw Bad("has text that is not valid Unicode", e); }
        }

        static List<MxcDenial> Records(JsonDocument document)
        {
            if (document.RootElement.ValueKind != JsonValueKind.Object
                || !document.RootElement.TryGetProperty("denials", out var denials) || denials.ValueKind != JsonValueKind.Array)
                throw Bad("has no 'denials' array");
            var result = new List<MxcDenial>();
            foreach (var item in denials.EnumerateArray())
            {
                string Text(string name) => item.ValueKind == JsonValueKind.Object && item.TryGetProperty(name, out var v) && v.ValueKind == JsonValueKind.String
                    ? v.GetString()! : throw Bad($"has a record without a '{name}' string");
                var pid = item.ValueKind == JsonValueKind.Object && item.TryGetProperty("pid", out var p) && p.ValueKind == JsonValueKind.Number && p.TryGetInt32(out var n) ? n : 0;
                DateTime? time = null;
                // A Windows FILETIME written as a decimal string.
                if (item.ValueKind == JsonValueKind.Object && item.TryGetProperty("filetime", out var f) && f.ValueKind == JsonValueKind.String
                    && long.TryParse(f.GetString(), NumberStyles.None, CultureInfo.InvariantCulture, out var ticks)
                    && ticks > 0 && ticks <= DateTime.MaxValue.ToFileTimeUtc())
                    time = DateTime.FromFileTimeUtc(ticks);
                result.Add(new MxcDenial(Text("resource"), Text("resourceType"), Text("accessType"), pid, time));
            }
            return result;
        }
    }
}
