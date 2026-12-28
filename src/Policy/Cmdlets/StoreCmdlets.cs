using System.Management.Automation;

namespace Microsoft.PowerShell.Mxc;

[Cmdlet(VerbsData.Export, "MxcPolicy", SupportsShouldProcess = true)]
[OutputType(typeof(FileInfo))]
public sealed class ExportMxcPolicyCommand : MxcPolicyCmdlet
{
    private readonly HashSet<string> _written = new(PathRules.Comparer);

    [Parameter(Mandatory = true, ValueFromPipeline = true)]
    public object Policy { get; set; } = null!;

    /// <summary>A file (name.mxc.json), or a folder to write into under the policy's name.</summary>
    [Parameter(Mandatory = true, Position = 0)]
    public string Path { get; set; } = "";

    [Parameter]
    public SwitchParameter Force { get; set; }

    [Parameter]
    public SwitchParameter PassThru { get; set; }

    protected override void ProcessRecord()
    {
        var policy = Guard(() => ResolvePolicy(Policy), Policy);
        var path = FileSystemPath(Path, "path");
        if (Directory.Exists(path))
        {
            if (policy.Name is null || !PolicyStore.IsName(policy.Name))
                Fail("MxcPolicyName", $"The policy has no name usable as a file name to write into '{path}'",
                    "Give the path of a file, such as name.mxc.json, instead of the folder.", target: policy);
            path = System.IO.Path.Combine(path, policy.Name + ".mxc.json");
        }
        else if (!path.EndsWith(".json", StringComparison.OrdinalIgnoreCase)) path += ".mxc.json";

        var sidecar = PolicyFile.SidecarPath(path);
        if (!_written.Add(path)) Fail("MxcPolicyExists", $"Two policies would be written to '{path}'",
            "Give each policy its own name, or export them one at a time to different files.", target: policy);
        if (!Force && (File.Exists(path) || File.Exists(sidecar)))
            Fail("MxcPolicyExists", $"'{path}' or its sidecar already exists", "Use -Force to replace it, or give another path.", target: policy);
        if (!ShouldProcess(path, "Write MXC policy")) return;
        Guard(() => PolicyFile.Save(policy, path), policy);
        if (PassThru)
        {
            WriteObject(new FileInfo(path));
            WriteObject(new FileInfo(sidecar));
        }
    }
}

[Cmdlet(VerbsData.Import, "MxcPolicy")]
[OutputType(typeof(MxcPolicy))]
public sealed class ImportMxcPolicyCommand : MxcPolicyCmdlet
{
    [Parameter(Mandatory = true, Position = 0, ValueFromPipeline = true, ValueFromPipelineByPropertyName = true)]
    [Alias("FullName", "PSPath")]
    public string[] Path { get; set; } = null!;

    protected override void ProcessRecord()
    {
        const string Next = "Give the path of a .mxc.json file on a drive of this machine.";
        foreach (var item in Path)
        {
            var files = new List<string>();
            MxcException? missing = null;
            try
            {
                var resolved = SessionState.Path.GetResolvedProviderPathFromPSPath(item, out var provider);
                if (provider.Name != "FileSystem") missing = Error("MxcPolicyNotFound", $"'{item}' is not a file system path", Next, target: item);
                else files.AddRange(resolved);
            }
            catch (ItemNotFoundException e) { missing = Error("MxcPolicyNotFound", $"There is no policy file '{item}'", "Check the path.", target: item, inner: e); }

            // A wildcard also matches the sidecars; they are read with their policy.
            if (WildcardPattern.ContainsWildcardCharacters(item))
                files.RemoveAll(f => f.EndsWith(".ps.json", StringComparison.OrdinalIgnoreCase));

            // One file asked for is all or nothing. Of several, one that cannot be read does not lose the others.
            if (!MyInvocation.ExpectingInput && Path.Length == 1 && files.Count <= 1)
            {
                if (missing is not null) Fail(missing, item);
                foreach (var file in files) WriteObject(Guard(() => MxcPolicyService.FromFile(file, WriteWarning), file));
            }
            else
            {
                if (missing is not null) Attempt(item, () => throw missing);
                foreach (var file in files) Attempt(file, () => WriteObject(MxcPolicyService.FromFile(file, WriteWarning)));
            }
        }
    }
}

[Cmdlet(VerbsLifecycle.Register, "MxcPolicy", SupportsShouldProcess = true)]
[OutputType(typeof(MxcPolicy))]
public sealed class RegisterMxcPolicyCommand : MxcPolicyCmdlet
{
    [Parameter(Mandatory = true, ValueFromPipeline = true)]
    public object Policy { get; set; } = null!;

    [Parameter(Position = 0)]
    public string? Name { get; set; }

    [Parameter]
    public MxcPolicyScope Scope { get; set; }

    [Parameter]
    public SwitchParameter Force { get; set; }

    [Parameter]
    public SwitchParameter PassThru { get; set; }

    protected override void ProcessRecord()
    {
        var policy = Guard(() => ResolvePolicy(Policy), Policy);
        var name = Name ?? policy.Name;
        if (name is null) Fail("MxcPolicyName", "The policy has no name", "Give -Name.", target: policy);
        if (!PolicyStore.IsName(name!))
            Fail("MxcPolicyName", $"'{name}' is not a policy name", "Use letters, digits, '.', '_' and '-' in -Name.", "name", policy);
        policy.Name = name;

        var other = Scope == MxcPolicyScope.CurrentUser ? MxcPolicyScope.AllUsers : MxcPolicyScope.CurrentUser;
        var shadow = Guard(() => PolicyStore.Find(name!, other), policy) is not null;
        if (shadow && Scope == MxcPolicyScope.CurrentUser && !Force)
            Fail("MxcPolicyExists", $"A machine policy named '{name}' exists and takes precedence",
                "Choose another -Name, or use -Force to register a user policy that name lookup will ignore.", target: policy);
        var existing = Guard(() => PolicyStore.Find(name!, Scope), policy);
        if (existing is not null && !Force)
            Fail("MxcPolicyExists", $"A {Scope} policy named '{name}' is already registered", "Use -Force to replace it, or choose another -Name.", target: policy);

        if (!ShouldProcess($"{name} ({Scope})", "Register MXC policy")) return;
        if (shadow)
            WriteWarning(Scope == MxcPolicyScope.CurrentUser
                ? $"The machine policy '{name}' takes precedence: looking up '{name}' will not return this user policy."
                : $"Your user policy '{name}' is now ignored by name lookup in favour of this machine policy.");

        var path = existing ?? PolicyStore.PathFor(name!, Scope);
        Guard(() =>
        {
            Directory.CreateDirectory(PolicyStore.Root(Scope));
            PolicyFile.Save(policy, path);
        }, policy);
        if (PassThru) WriteObject(policy);
    }
}

[Cmdlet(VerbsCommon.Get, "MxcPolicy")]
[OutputType(typeof(MxcPolicy))]
public sealed class GetMxcPolicyCommand : MxcPolicyCmdlet
{
    [Parameter(Position = 0)]
    [SupportsWildcards]
    public string[]? Name { get; set; }

    [Parameter]
    public MxcPolicyScope Scope { get; set; }

    protected override void ProcessRecord()
    {
        var scopes = MyInvocation.BoundParameters.ContainsKey(nameof(Scope))
            ? new[] { Scope }
            : new[] { MxcPolicyScope.AllUsers, MxcPolicyScope.CurrentUser };
        var patterns = (Name ?? new[] { "*" }).Select(n => (Text: n, Pattern: WildcardPattern.Get(n, WildcardOptions.IgnoreCase))).ToList();
        var matched = new HashSet<string>();

        foreach (var scope in scopes)
        {
            foreach (var (name, path) in Guard(() => PolicyStore.List(scope).ToList()))
            {
                var hits = patterns.Where(p => p.Pattern.IsMatch(name)).ToList();
                if (hits.Count == 0) continue;
                foreach (var hit in hits) matched.Add(hit.Text);
                Attempt(path, () =>
                {
                    var policy = PolicyFile.Load(path);
                    policy.Name = name;
                    var output = new PSObject(policy);
                    output.Properties.Add(new PSNoteProperty("Scope", scope));
                    output.Properties.Add(new PSNoteProperty("Path", path));
                    WriteObject(output);
                });
            }
        }

        foreach (var (text, _) in patterns)
            if (!matched.Contains(text) && !WildcardPattern.ContainsWildcardCharacters(text))
                Attempt(text, () => throw new MxcException("MxcPolicyNotFound",
                    $"There is no registered policy named '{text}'. Get-MxcPolicy without a name lists the registered ones."));
    }
}

[Cmdlet(VerbsLifecycle.Unregister, "MxcPolicy", SupportsShouldProcess = true)]
public sealed class UnregisterMxcPolicyCommand : MxcPolicyCmdlet
{
    [Parameter(Mandatory = true, Position = 0, ValueFromPipelineByPropertyName = true)]
    public string[] Name { get; set; } = null!;

    [Parameter(ValueFromPipelineByPropertyName = true)]
    public MxcPolicyScope Scope { get; set; }

    protected override void ProcessRecord()
    {
        foreach (var name in Name)
            Attempt(name, () =>
            {
                var path = (PolicyStore.IsName(name) ? PolicyStore.Find(name, Scope) : null)
                    ?? throw new MxcException("MxcPolicyNotFound",
                        $"There is no {Scope} policy named '{name}', so nothing was unregistered. Check the name and -Scope with Get-MxcPolicy.");
                if (!ShouldProcess($"{name} ({Scope})", "Unregister MXC policy")) return;
                File.Delete(path);
                File.Delete(PolicyFile.SidecarPath(path));
            });
    }
}
