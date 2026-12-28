using System.Management.Automation;
using Microsoft.PowerShell.Mxc.Runtime;

namespace Microsoft.PowerShell.Mxc;

/// <summary>A session of its own for Import-MxcModule -MxcSession, so that several modules can share a container.</summary>
[Cmdlet(VerbsCommon.New, "MxcSession")]
[OutputType(typeof(IMxcSession))]
public sealed class NewMxcSessionCommand : MxcRuntimeCmdlet
{
    [Parameter(Mandatory = true, Position = 0)] [ValidateNotNullOrEmpty] public object MxcPolicy { get; set; } = null!;
    [Parameter] public MxcStart MxcStart { get; set; }
    /// <summary>What the contained modules run in; the policy's own setting when omitted.</summary>
    [Parameter] public PSLanguageMode LanguageMode { get; set; }
    /// <summary>What script the caller sends runs in; the policy's own setting when omitted.</summary>
    [Parameter] public PSLanguageMode EndpointLanguageMode { get; set; }
    [Parameter] [ValidateNotNullOrEmpty] public string[]? ShareVariable { get; set; }
    [Parameter] public SwitchParameter NoHostPrompt { get; set; }
    [Parameter] public SwitchParameter AllowUnenforced { get; set; }

    protected override void EndProcessing()
    {
        var policy = Resolve(MxcPolicy);
        var options = new MxcSessionOptions
        {
            Start = MxcStart, AllowUnenforced = AllowUnenforced, NoHostPrompt = NoHostPrompt, Dedicated = true,
            LanguageMode = MyInvocation.BoundParameters.ContainsKey(nameof(LanguageMode)) ? LanguageMode : policy.Sidecar.LanguageMode,
            EndpointLanguageMode = MyInvocation.BoundParameters.ContainsKey(nameof(EndpointLanguageMode)) ? EndpointLanguageMode : policy.Sidecar.EndpointLanguageMode,
        };
        if (ShareVariable is not null) options.ShareVariable.AddRange(ShareVariable);
        try { WriteObject(MxcServices.Get<IMxcSessionService>().GetOrCreate(policy, options)); }
        catch (MxcException e) { throw Terminate(e, policy); }
    }
}

/// <summary>Keeps started PowerShells ready for a policy, so that a first call does not wait for a container.</summary>
[Cmdlet(VerbsCommon.Set, "MxcWarmPool", SupportsShouldProcess = true)]
public sealed class SetMxcWarmPoolCommand : MxcRuntimeCmdlet
{
    [Parameter(Mandatory = true, Position = 0, ValueFromPipeline = true)] [ValidateNotNullOrEmpty] public object MxcPolicy { get; set; } = null!;
    /// <summary>0 ends the pool.</summary>
    [Parameter(Mandatory = true, Position = 1)] [ValidateRange(0, 10)] public int Count { get; set; }
    [Parameter] public SwitchParameter AllowUnenforced { get; set; }

    protected override void ProcessRecord()
    {
        var policy = Resolve(MxcPolicy);
        if (!ShouldProcess(policy.ToString(), Count == 0 ? "Stop the warm pool" : $"Keep {Count} contained PowerShell(s) started")) return;
        try { MxcLauncher.RefuseSession(policy); WarmPool.Set(policy, Count, AllowUnenforced); }
        catch (MxcException e) { throw Terminate(e, policy); }
    }
}
