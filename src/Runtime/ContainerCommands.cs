using System.Management.Automation;
using Microsoft.PowerShell.Mxc.Runtime;

namespace Microsoft.PowerShell.Mxc;

/// <summary>What Get- and Stop-MxcContainer share: finding containers by id or by policy name.</summary>
public abstract class MxcContainerCmdlet : MxcRuntimeCmdlet
{
    private protected IEnumerable<MxcContainer> Find(int[]? ids, string[]? policyNames)
    {
        var all = ContainerList.Running();
        foreach (var id in ids ?? Array.Empty<int>())
        {
            var found = all.Find(c => c.Id == id && id != 0);
            if (found is not null) yield return found; else NotFound($"This PowerShell started no container with the process id {id} that is still running.", id);
        }
        foreach (var name in policyNames ?? Array.Empty<string>())
        {
            var pattern = WildcardPattern.Get(name, WildcardOptions.IgnoreCase);
            var found = all.Where(c => pattern.IsMatch(c.PolicyName ?? "")).ToArray();
            if (found.Length == 0 && !WildcardPattern.ContainsWildcardCharacters(name)) NotFound($"This PowerShell runs no container under a policy named '{name}'.", name);
            foreach (var c in found) yield return c;
        }
        if (ids is null && policyNames is null) foreach (var c in all) yield return c;
    }

    private void NotFound(string message, object target) =>
        WriteError(new ErrorRecord(new ItemNotFoundException(message), "MxcContainerNotFound", ErrorCategory.ObjectNotFound, target));
}

/// <summary>Lists the running containers this PowerShell started, for whatever purpose.</summary>
[Cmdlet(VerbsCommon.Get, "MxcContainer", DefaultParameterSetName = "PolicyName")]
[OutputType(typeof(MxcContainer))]
public sealed class GetMxcContainerCommand : MxcContainerCmdlet
{
    [Parameter(Position = 0, ParameterSetName = "PolicyName")] [SupportsWildcards] [ValidateNotNullOrEmpty] public string[]? PolicyName { get; set; }
    [Parameter(Mandatory = true, ParameterSetName = "Id", ValueFromPipelineByPropertyName = true)] public int[]? Id { get; set; }

    protected override void ProcessRecord() => WriteObject(Find(Id, PolicyName).OrderBy(static c => c.StartTime), enumerateCollection: true);
}

/// <summary>
/// Ends containers at once. A session whose container is stopped is over; a pool starts another only when it is next used.
/// </summary>
[Cmdlet(VerbsLifecycle.Stop, "MxcContainer", SupportsShouldProcess = true, DefaultParameterSetName = "Id")]
public sealed class StopMxcContainerCommand : MxcContainerCmdlet
{
    [Parameter(Mandatory = true, Position = 0, ParameterSetName = "Id")] public int[]? Id { get; set; }
    [Parameter(Mandatory = true, ParameterSetName = "PolicyName")] [SupportsWildcards] [ValidateNotNullOrEmpty] public string[]? PolicyName { get; set; }
    [Parameter(Mandatory = true, ValueFromPipeline = true, ParameterSetName = "InputObject")] [ValidateNotNull] public MxcContainer[]? InputObject { get; set; }

    protected override void ProcessRecord()
    {
        foreach (var c in InputObject ?? Find(Id, PolicyName))
        {
            if (c.HasExited || !ShouldProcess(c.ToString())) continue;
            string? failure = null;
            try { if (!c.Stop()) failure = "it is still running"; }
            catch (Exception e) when (e is not PipelineStoppedException) { failure = e.Message; }
            if (failure is not null)
                WriteError(new ErrorRecord(new InvalidOperationException($"The container {c} could not be stopped: {failure}."), "MxcStopFailed", ErrorCategory.CloseError, c));
        }
    }
}
