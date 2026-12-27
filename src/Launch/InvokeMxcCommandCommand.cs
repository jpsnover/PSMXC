using System.Collections;
using System.Management.Automation;

namespace Microsoft.PowerShell.Mxc;

/// <summary>
/// Runs a script block in a contained pwsh through the real Invoke-Command, so streaming, pipeline input,
/// -ArgumentList and $using: behave as in remoting.
/// </summary>
[Cmdlet(VerbsLifecycle.Invoke, "MxcCommand")]
public sealed class InvokeMxcCommandCommand : MxcRemotingCmdlet, IDisposable
{
    private MxcContainedRunspace? _contained;
    private SteppablePipeline? _pipeline;

    [Parameter(Mandatory = true)]
    [ValidateNotNull]
    public object MxcPolicy { get; set; } = null!;

    [Parameter(Mandatory = true, Position = 0)]
    [Alias("Command")]
    [ValidateNotNull]
    public ScriptBlock ScriptBlock { get; set; } = null!;

    [Parameter]
    [Alias("Args")]
    public object?[]? ArgumentList { get; set; }

    [Parameter(ValueFromPipeline = true)]
    [AllowNull]
    public PSObject? InputObject { get; set; }

    protected override void BeginProcessing()
    {
        var plan = Prepare(MxcPolicy);
        _contained = OpenContained("Command", plan, CreateDenialCapture(plan.Policy));

        var parameters = new Hashtable
        {
            ["Session"] = NewSession(_contained),
            ["ScriptBlock"] = ScriptBlock,
            ["HideComputerName"] = true,
        };
        if (ArgumentList is not null) parameters["ArgumentList"] = ArgumentList;
        if (!MyInvocation.ExpectingInput && MyInvocation.BoundParameters.ContainsKey(nameof(InputObject)))
            parameters["InputObject"] = InputObject;
        foreach (var name in new[] { "ErrorAction", "WarningAction", "InformationAction", "Verbose", "Debug" })
            if (MyInvocation.BoundParameters.TryGetValue(name, out var value)) parameters[name] = value;

        // Created in the caller's session state, where Invoke-Command looks up $using: variables.
        var wrapper = InvokeCommand.NewScriptBlock(InvokeCommandScript);
        _pipeline = wrapper.GetSteppablePipeline(CommandOrigin.Internal, new object[] { parameters });
        _pipeline.Begin(this);
        // Before any record can arrive: the script's records are written while input is processed and at the end.
        if (!ContainedRecord.TryCheckInformation(_pipeline, this))
            Fail("MxcRecordCheckUnavailable",
                "This PowerShell version does not let the information records of a contained command be checked, so it is not run.",
                ErrorCategory.NotImplemented, plan.Policy);
    }

    protected override void ProcessRecord()
    {
        if (MyInvocation.ExpectingInput) _pipeline!.Process(InputObject);
    }

    protected override void EndProcessing()
    {
        _pipeline!.End();
        _contained!.Dispose();
        ReportCaptureFailure(_contained);
    }

    protected override void StopProcessing()
    {
        Cancel();
        _contained?.Process?.Kill();
    }

    public void Dispose()
    {
        _pipeline?.Dispose();
        _pipeline = null;
        _contained?.Dispose();
    }
}
