using System.Management.Automation;
using System.Management.Automation.Host;
using System.Management.Automation.Runspaces;
using System.Reflection;

namespace Microsoft.PowerShell.Mxc;

/// <summary>An interactive contained session. "exit" or Exit-PSSession returns and ends the container.</summary>
[Cmdlet(VerbsCommon.Enter, "MxcSession")]
public sealed class EnterMxcSessionCommand : MxcRemotingCmdlet
{
    // Exit-PSSession first checks for WS-Management in the registry, which a Windows process container cannot read, so
    // it fails there and the user cannot leave. The console runs it for "exit" too. This does what it does after the check.
    internal const string ExitFunction ="function global:Exit-PSSession { [CmdletBinding()] param() $Host.PopRunspace() }";

    [Parameter(Mandatory = true, Position = 0)]
    [ValidateNotNull]
    public object MxcPolicy { get; set; } = null!;

    protected override void EndProcessing()
    {
        if (Host is not IHostSupportsInteractiveSession host)
        {
            Fail("MxcInteractiveUnsupported", $"The host '{Host.Name}' does not support interactive sessions.",
                ErrorCategory.NotImplemented, Host);
            return;
        }
        bool pushed;
        try { pushed = host.IsRunspacePushed; }
        catch (NotImplementedException) { pushed = false; }
        if (pushed)
            Fail("MxcSessionAlreadyEntered", "A session is already entered. Exit it first.", ErrorCategory.InvalidOperation, Host);

        var plan = Prepare(MxcPolicy);
        var contained = OpenContained("Session", plan, CreateDenialCapture(plan.Policy),
            setup: OperatingSystem.IsWindows() ? ExitFunction : null);
        var ui = Host.UI;
        var entered = false;
        try
        {
            contained.Runspace.StateChanged += (_, e) =>
            {
                if (e.RunspaceStateInfo.State is RunspaceState.Closed or RunspaceState.Broken)
                    ThreadPool.QueueUserWorkItem(_ =>
                    {
                        contained.Dispose();
                        // No cmdlet is running any more, so the host is told directly.
                        if (contained.CaptureFailure is { } failure) ui.WriteWarningLine(failure.Message);
                    });
            };
            CloseWhenExited(contained.Runspace);
            host.PushRunspace(contained.Runspace);
            entered = true;
        }
        catch (Exception e) when (e is PSNotSupportedException or NotImplementedException or PSInvalidOperationException or ArgumentException)
        {
            Fail("MxcInteractiveUnsupported", $"The session could not be entered: {e.Message}", ErrorCategory.NotImplemented, plan.Policy, e);
        }
        finally
        {
            if (!entered) contained.Dispose();
        }
    }

    protected override void StopProcessing() => Cancel();

    // The host closes a pushed runspace on exit only when this is set, as Enter-PSSession -ComputerName does.
    private void CloseWhenExited(Runspace runspace)
    {
        var property = runspace.GetType().GetProperty("ShouldCloseOnPop", BindingFlags.Instance | BindingFlags.NonPublic | BindingFlags.Public);
        if (property is null)
            WriteWarning("This PowerShell version keeps the contained session running after exit, until PowerShell ends.");
        else
            property.SetValue(runspace, true);
    }
}
