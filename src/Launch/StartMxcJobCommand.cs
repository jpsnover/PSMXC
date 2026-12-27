using System.Collections;
using System.Management.Automation;

namespace Microsoft.PowerShell.Mxc;

/// <summary>Start-Job whose pwsh child is contained. $using: values are taken when the job starts.</summary>
[Cmdlet(VerbsLifecycle.Start, "MxcJob")]
[OutputType(typeof(MxcJob))]
public sealed class StartMxcJobCommand : MxcRemotingCmdlet
{
    private readonly List<object?> _input = new();

    [Parameter(Mandatory = true)]
    [ValidateNotNull]
    public object MxcPolicy { get; set; } = null!;

    [Parameter(Mandatory = true, Position = 0)]
    [Alias("Command")]
    [ValidateNotNull]
    public ScriptBlock ScriptBlock { get; set; } = null!;

    [Parameter]
    [ValidateNotNullOrEmpty]
    public string? Name { get; set; }

    [Parameter]
    [Alias("Args")]
    public object?[]? ArgumentList { get; set; }

    [Parameter(ValueFromPipeline = true)]
    [AllowNull]
    public PSObject? InputObject { get; set; }

    protected override void ProcessRecord()
    {
        if (MyInvocation.BoundParameters.ContainsKey(nameof(InputObject))) _input.Add(InputObject);
    }

    protected override void EndProcessing()
    {
        var plan = Prepare(MxcPolicy);
        var capture = CreateDenialCapture(plan.Policy);
        var contained = OpenContained("Job", plan, capture);
        MxcJob? job = null;
        try
        {
            var parameters = new Hashtable
            {
                ["Session"] = NewSession(contained),
                ["ScriptBlock"] = ScriptBlock,
                ["AsJob"] = true,
                ["HideComputerName"] = true,
            };
            if (ArgumentList is not null) parameters["ArgumentList"] = ArgumentList;

            var script = _input.Count > 0 ? PipedInvokeCommandScript : InvokeCommandScript;
            var wrapper = InvokeCommand.NewScriptBlock(script);
            var started = InvokeCommand.InvokeScript(true, wrapper, _input, new object[] { parameters });
            var remote = (Job)started.Single().BaseObject;

            JobRepository.Remove(remote);
            job = new MxcJob(ScriptBlock.ToString(), Name, remote, contained, capture, plan);
            JobRepository.Add(job);
        }
        finally
        {
            if (job is null) contained.Dispose();
        }
        WriteObject(job);
    }

    protected override void StopProcessing() => Cancel();
}
