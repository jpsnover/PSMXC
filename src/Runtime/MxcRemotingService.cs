using System.Management.Automation.Host;
using System.Management.Automation.Runspaces;

namespace Microsoft.PowerShell.Mxc.Runtime;

internal sealed class MxcRemotingService : IMxcRemotingService
{
    /// <summary>How long a server may take to answer. A first cold start has taken seconds.</summary>
    internal static TimeSpan OpenTimeout { get; set; } = TimeSpan.FromSeconds(60);

    // The engine's own types only: converters that the user's modules registered must not see container data.
    private static readonly Lazy<TypeTable> s_types = new(TypeTable.LoadDefaultTypeFiles);
    internal static TypeTable EngineTypes => s_types.Value;

    public Runspace OpenRunspace(MxcLaunchRequest request, PSHost? host, Action<IMxcProcess>? started = null, CancellationToken cancellationToken = default)
    {
        ArgumentNullException.ThrowIfNull(request);
        cancellationToken.ThrowIfCancellationRequested();
        var server = new MxcServerProcess(request);
        var process = server.Start();
        Runspace? runspace = null;
        try
        {
            started?.Invoke(process);
            cancellationToken.ThrowIfCancellationRequested();
            var labelled = host is null ? null : new LabelledHost(host, $"MXC {request.Policy}");
            runspace = RunspaceFactory.CreateRunspace(new MxcConnectionInfo(server), labelled, s_types.Value);
            if (labelled is not null) labelled.Contained = runspace;
            Open(runspace, server, cancellationToken);
            return runspace;
        }
        catch
        {
            process.Dispose();
            runspace?.Dispose();
            throw;
        }
    }

    internal static void Open(Runspace runspace, MxcServerProcess server, CancellationToken cancellationToken)
    {
        using var settled = new ManualResetEventSlim();
        void OnState(object? sender, RunspaceStateEventArgs e)
        {
            if (e.RunspaceStateInfo.State is RunspaceState.Opened or RunspaceState.Broken or RunspaceState.Closed) settled.Set();
        }
        runspace.StateChanged += OnState;
        try
        {
            runspace.OpenAsync();
            if (!settled.Wait(OpenTimeout, cancellationToken))
                throw ContainerFault.NotResponding(server.Request.Policy, "did not answer");
            if (runspace.RunspaceStateInfo is { State: not RunspaceState.Opened } info)
                // The transport's own message is what DescribeExit gave it.
                throw new MxcException("MxcServerFailed", info.Reason switch
                {
                    null => server.DescribeExit(),
                    System.Management.Automation.Remoting.PSRemotingTransportException e => e.Message,
                    var e => $"The contained PowerShell server for MXC policy '{server.Request.Policy}' could not be connected to. {ContainerFault.CompareStart} The reason: {e.Message}",
                }, null, server.Request.Policy, info.Reason);
        }
        finally { runspace.StateChanged -= OnState; }
    }
}
