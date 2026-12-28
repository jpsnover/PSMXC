using System.Diagnostics;
using System.Management.Automation.Runspaces;

namespace Microsoft.PowerShell.Mxc.Runtime;

/// <summary>How long the parts of a start took, in milliseconds.</summary>
/// <param name="Launch">Checking the policy and starting the container.</param>
/// <param name="Connect">Until the contained PowerShell answered.</param>
/// <param name="Load">Loading the module's own server there.</param>
internal sealed record StartTimes(double Launch, double Connect, double Load);

/// <summary>A contained PowerShell with the module's server loaded, ready to become a session's.</summary>
internal sealed class ServerConnection : IDisposable
{
    private ServerConnection(MxcServerProcess server, Runspace runspace, StartTimes times) { Server = server; Runspace = runspace; Times = times; }

    internal MxcServerProcess Server { get; }
    internal Runspace Runspace { get; }
    internal StartTimes Times { get; }
    internal bool IsAlive => Runspace.RunspaceStateInfo.State == RunspaceState.Opened && Server.Process is { HasExited: false };

    /// <param name="started">Told about the container as soon as there is one, so that it can be ended before this returns.</param>
    internal static ServerConnection Open(MxcLaunchRequest request, string kind, Action<MxcServerProcess, Runspace?>? started = null)
    {
        var clock = Stopwatch.StartNew();
        double Lap() { var ms = clock.Elapsed.TotalMilliseconds; clock.Restart(); return ms; }
        var server = new MxcServerProcess(request) { MaxUnread = MxcSession.MaxUnread, Kind = kind };
        Runspace? runspace = null;
        try
        {
            server.Start();
            started?.Invoke(server, null);
            var launch = Lap();
            // No host: the engine's own host calls are not used, so contained code reaches the user only through messages.
            runspace = RunspaceFactory.CreateRunspace(new MxcConnectionInfo(server), null, MxcRemotingService.EngineTypes);
            started?.Invoke(server, runspace);
            MxcRemotingService.Open(runspace, server, CancellationToken.None);
            var connect = Lap();
            using (var import = System.Management.Automation.PowerShell.Create())
            {
                import.Runspace = runspace;
                import.AddCommand("Microsoft.PowerShell.Core\\Import-Module").AddParameter("Name", ServerLaunch.Assembly(request.Policy)).AddParameter("ErrorAction", "Stop");
                var done = import.BeginInvoke();
                if (!done.AsyncWaitHandle.WaitOne(MxcRemotingService.OpenTimeout))
                    throw ContainerFault.NotResponding(request.Policy, "did not become ready");
                import.EndInvoke(done);
            }
            return new ServerConnection(server, runspace, new StartTimes(launch, connect, Lap()));
        }
        catch
        {
            server.Process?.Dispose();
            runspace?.Dispose();
            throw;
        }
    }

    public void Dispose()
    {
        try { Server.Process?.Dispose(); }
        catch (Exception) { /* Dispose must not throw. A container that could not be ended is still in Get-MxcContainer. */ }
        // The process is gone already, so this only lets go of the client's half.
        ThreadPool.QueueUserWorkItem(_ =>
        {
            try { Runspace.Dispose(); }
            catch (Exception) { /* On a pool thread, where it would end the host. */ }
        });
    }
}
