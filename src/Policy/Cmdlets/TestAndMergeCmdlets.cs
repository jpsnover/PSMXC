using System.Management.Automation;

namespace Microsoft.PowerShell.Mxc;

/// <summary>What one backend would make of a policy.</summary>
public sealed class MxcPolicyTestResult
{
    public string? Name { get; init; }
    public string Backend { get; init; } = "";
    /// <summary>False when this module's checks, or the MXC executor, refuse the policy; gaps do not matter.</summary>
    public bool IsValid { get; init; }
    public string? Error { get; init; }
    public string? ErrorField { get; init; }
    public MxcEnforcementGap[] Gaps { get; init; } = Array.Empty<MxcEnforcementGap>();
    public string[] Warnings { get; init; } = Array.Empty<string>();
    /// <summary>True only when MXC itself checked the request. Otherwise IsValid and Gaps are this module's view.</summary>
    public bool CheckedByMxc { get; init; }
    /// <summary>How MXC checked the policy, or why it did not.</summary>
    public string MxcCheck { get; init; } = "";
    public bool IsEnforced => IsValid && Gaps.Length == 0;
}

[Cmdlet(VerbsDiagnostic.Test, "MxcPolicy")]
[OutputType(typeof(MxcPolicyTestResult))]
public sealed class TestMxcPolicyCommand : MxcPolicyCmdlet
{
    [Parameter(Mandatory = true, ValueFromPipeline = true, Position = 0)]
    public object Policy { get; set; } = null!;

    [Parameter]
    [ValidateSet("ProcessContainer", "Bubblewrap", "Seatbelt", "Lxc", "IsolationSession", "Wslc", "MicroVm", "All")]
    public string[]? Backend { get; set; }

    protected override void ProcessRecord()
    {
        var value = Policy is PSObject o ? o.BaseObject : Policy;
        // A broken object is a result to report; a name or path that cannot be loaded is an error.
        // What is wrong with where the policy was read from is part of the result too.
        var read = new List<string>();
        var policy = value as MxcPolicy
            ?? Guard(() => ResolvePolicy(value, w => { read.Add(w); WriteWarning(w); }), Policy);

        IEnumerable<string> backends;
        if (Backend is null) backends = new[] { Backends.Resolve(policy.Containment ?? "process", Backends.Current) };
        else if (Backend.Contains("All", StringComparer.OrdinalIgnoreCase)) backends = Backends.All;
        else backends = Backend.Select(b => b.Equals("IsolationSession", StringComparison.OrdinalIgnoreCase) ? Backends.IsolationSession : b.ToLowerInvariant());

        var profile = SessionState.PSVariable.GetValue("PROFILE");
        var results = backends.Distinct().Select(b => Check(policy, b, profile, read)).ToList();
        // A refused policy already says so; the warning is for one that would otherwise look checked.
        foreach (var group in results.Where(r => !r.CheckedByMxc && r.IsValid).GroupBy(r => r.MxcCheck))
            WriteWarning($"{group.Key} (backend: {string.Join(", ", group.Select(r => r.Backend))})");
        foreach (var result in results) WriteObject(result);
    }

    private static MxcPolicyTestResult Check(MxcPolicy policy, string backend, object? profile, List<string> read)
    {
        try
        {
            PolicyValidator.Validate(policy);
            LaunchRules.RefuseWritableLinks(policy);
        }
        catch (MxcException e)
        {
            return new MxcPolicyTestResult
            {
                Name = policy.Name, Backend = backend, Error = e.Message, ErrorField = e.Field,
                MxcCheck = "Not checked by MXC: this module already refuses the policy.",
            };
        }

        var gaps = Enforcement.Analyze(policy, backend);
        string? error = null;
        var checkedByMxc = false;
        var local = Backends.PlatformOf(backend) == Backends.Current;
        var executor = local ? Executor.Find() : null;
        var mxcCheck = !local
            ? "Not checked by MXC: the backend does not run on this OS."
            : $"Not checked by MXC: its executor ({Executor.FileName}) was not found (set MXC_EXEC_PATH to check). MXC still refuses a bad policy at launch.";
        if (executor is not null)
        {
            var clone = policy.Clone();
            clone.Containment = backend;
            try
            {
                var environment = Service.FilterEnvironment(clone, new Dictionary<string, string>());
                var command = OperatingSystem.IsWindows() ? "cmd.exe /c exit 0" : "/bin/sh -c true";
                var json = Service.ToMxcJson(clone, new MxcProcessSpec(command, null, environment));
                error = Executor.DryRun(executor, json);
                checkedByMxc = true;
                mxcCheck = $"Checked by MXC ({executor}).";
                if (error is null && backend == Backends.ProcessContainer && Executor.ProbeRequest(executor, json) is { } refusal)
                    gaps.Add(new MxcEnforcementGap(backend, "containment", "this Windows build cannot enforce the request: " + refusal));
            }
            catch (MxcException e)
            {
                error = e.Message;
                mxcCheck = "Not checked by MXC: this module already refuses the request.";
            }
        }

        return new MxcPolicyTestResult
        {
            Name = policy.Name, Backend = backend, IsValid = error is null, Error = error,
            Gaps = gaps.ToArray(), Warnings = read.Concat(Enforcement.Warnings(policy, backend, profile)).ToArray(), CheckedByMxc = checkedByMxc, MxcCheck = mxcCheck,
        };
    }
}

[Cmdlet(VerbsData.Merge, "MxcPolicy")]
[OutputType(typeof(MxcPolicy))]
public sealed class MergeMxcPolicyCommand : MxcPolicyCmdlet
{
    private readonly List<object> _policies = new();

    [Parameter(Mandatory = true, ValueFromPipeline = true, Position = 0)]
    public object[] Policy { get; set; } = null!;

    [Parameter]
    public MxcMergeMode Mode { get; set; } = MxcMergeMode.Intersect;

    [Parameter]
    public string? Name { get; set; }

    protected override void ProcessRecord() => _policies.AddRange(Policy);

    protected override void EndProcessing()
    {
        MxcPolicy? result = null;
        foreach (var item in _policies)
        {
            var next = Guard(() => ResolvePolicy(item), item);
            result = result is null ? next : Guard(() => PolicyMerge.Merge(result, next, Mode), next);
        }
        if (result is null) return;
        if (Name is not null) result.Name = Name;
        WriteObject(result);
    }
}
