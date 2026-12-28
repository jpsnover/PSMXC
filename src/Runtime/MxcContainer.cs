namespace Microsoft.PowerShell.Mxc;

/// <summary>A container this PowerShell process started, as Get-MxcContainer shows it.</summary>
public sealed class MxcContainer
{
    private readonly IMxcProcess _process;

    internal MxcContainer(IMxcProcess process, MxcPolicy policy, string kind, string commandLine, DateTime startTime, IMxcSession? session)
    {
        _process = process;
        MxcPolicy = policy; Kind = kind; CommandLine = commandLine; StartTime = startTime; Session = session;
    }

    /// <summary>Process id on this machine; 0 for a WSL container, which has none.</summary>
    public int Id => _process.Id;
    public string? PolicyName => MxcPolicy.Name;
    public string Backend => Runtime.MxcSession.Backend(MxcPolicy);
    /// <summary>Session, Warm (waiting in a pool), Remoting (a job, a command or an entered session) or Process.</summary>
    public string Kind { get; }
    public DateTime StartTime { get; }
    public bool HasExited => _process.HasExited;
    /// <summary>The session that runs in it, if it is one's.</summary>
    public IMxcSession? Session { get; }
    public MxcPolicy MxcPolicy { get; }
    public string CommandLine { get; }

    public override string ToString() => $"{(Id != 0 ? Id : "WSL container")} ({PolicyName ?? "unnamed policy"}, {Kind})";

    /// <summary>Ends the container and waits until it has gone. Whoever started it still owns the process object.</summary>
    /// <returns>False when it is still there after ten seconds.</returns>
    internal bool Stop()
    {
        if (Session is not null) Session.Dispose();
        else _process.Kill();
        for (var end = Environment.TickCount64 + 10000; !_process.HasExited; Thread.Sleep(20)) if (Environment.TickCount64 > end) return false;
        return true;
    }
}
