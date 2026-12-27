using System.Collections;
using System.Management.Automation;

namespace Microsoft.PowerShell.Mxc;

/// <summary>
/// Runs a script block contained while MXC records what it was denied, and emits those records. The script's own
/// output goes to the information stream and its errors to warnings, so the result is only MxcDenial objects.
/// </summary>
[Cmdlet(VerbsLifecycle.Invoke, "MxcLearning")]
[OutputType(typeof(MxcDenial))]
public sealed class InvokeMxcLearningCommand : MxcRemotingCmdlet
{
    private const string OutputTag = "MxcLearningOutput";
    private MxcContainedRunspace? _contained;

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

    /// <summary>Allow and record instead of blocking. Turns containment off, so it requires -Force.</summary>
    [Parameter]
    public SwitchParameter Permissive { get; set; }

    [Parameter]
    public SwitchParameter Force { get; set; }

    // Denials are this cmdlet's output, so it has no -MxcDenialVariable.
    protected override void EndProcessing()
    {
        if (MyInvocation.BoundParameters.ContainsKey(nameof(MxcDenialVariable)))
            Fail("MxcDenialVariableNotUsed", "Invoke-MxcLearning outputs the denials; -MxcDenialVariable does not apply.",
                ErrorCategory.InvalidArgument, MxcDenialVariable);
        if (Permissive && !Force)
            Fail("MxcPermissiveRequiresForce",
                "-Permissive turns containment off: the script runs with everything it asks for. Add -Force only for code you trust.",
                ErrorCategory.InvalidOperation, null);
        if (!OperatingSystem.IsWindows())
            Fail("MxcLearningUnavailable", "Learning mode is unavailable: MXC records denials only for Windows process containers.",
                ErrorCategory.NotImplemented, null);

        var plan = Prepare(MxcPolicy);
        if (!MxcDenialCapture.IsAvailable(plan.Policy))
            Fail(new MxcException("MxcLearningUnavailable",
                $"Learning mode is unavailable for containment '{plan.Policy.Containment}': MXC records denials only for Windows process containers.",
                "containment", plan.Policy), plan.Policy);
        if (Permissive) WriteWarning("Permissive learning: containment is OFF for this script.");

        MxcDenialCapture? capture = null;
        try { capture = MxcDenialCapture.Create(plan.Policy); }
        catch (MxcException e) { Fail(e, plan.Policy); }

        _contained = OpenContained("Learning", plan, capture, Permissive);
        try
        {
            Run(_contained);
        }
        finally
        {
            _contained.Dispose();
        }
        if (_contained.CaptureFailure is { } failure) Fail(failure, plan.Policy); // Never report "nothing denied" without a report.
        WriteObject(capture!.Denials, enumerateCollection: true);
    }

    private void Run(MxcContainedRunspace contained)
    {
        var parameters = new Hashtable
        {
            ["Session"] = NewSession(contained),
            ["ScriptBlock"] = ScriptBlock,
            ["HideComputerName"] = true,
            ["ErrorAction"] = ActionPreference.Continue,
        };
        if (ArgumentList is not null) parameters["ArgumentList"] = ArgumentList;
        try
        {
            // The script catches the terminating error itself: thrown out of InvokeScript, it would take what the run
            // had already written with it.
            var wrapper = InvokeCommand.NewScriptBlock(
                "param($__mxcParameters, $__mxcCheck) " +
                "try { Microsoft.PowerShell.Core\\Invoke-Command @__mxcParameters 2>&1 6>&1 | & $__mxcCheck } catch { $_.Exception }");
            foreach (var item in InvokeCommand.InvokeScript(true, wrapper, null, new object[] { parameters, RecordCheck }))
            {
                if (item?.BaseObject is ErrorRecord error) WriteWarning(MxcTerminalText.Output($"Learning run: {error}"));
                else if (item?.BaseObject is Exception thrown) WarnEndedWithError(thrown);
                else if (item is not null) WriteInformation(new InformationRecord(MxcTerminalText.Data(item), "Invoke-MxcLearning") { Tags = { OutputTag } });
            }
        }
        // Failing is expected while a policy is being learned; what was denied up to here is still the result.
        catch (RuntimeException e) when (e is not PipelineStoppedException)
        {
            WarnEndedWithError(e);
        }
    }

    private void WarnEndedWithError(Exception e) => WriteWarning(MxcTerminalText.Output($"Learning run ended with an error: {e.Message}"));

    protected override void StopProcessing()
    {
        Cancel();
        _contained?.Process?.Kill();
    }
}
