using System.Management.Automation;

namespace Microsoft.PowerShell.Mxc;

/// <summary>What Runtime's cmdlets share: how a policy argument is read and how a refusal is reported.</summary>
public abstract class MxcRuntimeCmdlet : PSCmdlet
{
    private protected MxcPolicy Resolve(object policy)
    {
        var input = policy is PSObject wrapped && wrapped.BaseObject is not PSCustomObject ? wrapped.BaseObject : policy;
        try { return MxcServices.Get<IMxcPolicyService>().Resolve(input, SessionState); }
        catch (MxcException e) { throw Terminate(e, policy); }
    }

    /// <summary>Never returns; the result lets the caller write <c>throw</c>.</summary>
    private protected Exception Terminate(MxcException e, object? target)
    {
        ThrowTerminatingError(ToErrorRecord(e, target));
        return e;
    }

    private protected static ErrorRecord ToErrorRecord(MxcException e, object? target)
    {
        var record = new ErrorRecord(e, e.ErrorId, ErrorCategory.SecurityError, (object?)e.Policy ?? target);
        if (e.Field is { } field && !e.Message.Contains(field, StringComparison.Ordinal)) record.ErrorDetails = new ErrorDetails($"{e.Message} (policy field: {field})");
        return record;
    }
}
