namespace Microsoft.PowerShell.Mxc.Runtime;

/// <summary>Every container this process started, whichever component asked for it. The launcher adds them all.</summary>
internal static class ContainerList
{
    internal const string Session = "Session", Warm = "Warm", Remoting = "Remoting", Process = "Process";

    private sealed class Entry
    {
        internal required IMxcProcess Process;
        internal required MxcPolicy Policy;
        internal required string CommandLine;
        internal DateTime Started = DateTime.Now;
        internal string Kind = ContainerList.Process;
    }

    private static readonly List<Entry> s_all = new();

    internal static void Add(IMxcProcess process, MxcLaunchRequest request)
    {
        lock (s_all)
        {
            s_all.RemoveAll(static e => e.Process.HasExited);
            s_all.Add(new Entry { Process = process, Policy = request.Policy, CommandLine = request.Process.CommandLine });
        }
    }

    /// <summary>Says what it is for, or what it has become.</summary>
    internal static void Describe(IMxcProcess process, string kind)
    {
        lock (s_all) if (s_all.Find(e => ReferenceEquals(e.Process, process)) is { } entry) entry.Kind = kind;
    }

    internal static List<MxcContainer> Running()
    {
        Entry[] all;
        lock (s_all) all = s_all.ToArray();
        // Asked outside the lock: it is a call into MXC for each.
        var gone = all.Where(static e => e.Process.HasExited).ToHashSet();
        if (gone.Count > 0) lock (s_all) s_all.RemoveAll(gone.Contains);
        var sessions = MxcServices.Get<IMxcSessionService>().Sessions;
        return all.Where(e => !gone.Contains(e)).Select(e =>
            new MxcContainer(e.Process, e.Policy, e.Kind, e.CommandLine, e.Started, sessions.FirstOrDefault(s => s is MxcSession own && own.Process == e.Process))).ToList();
    }
}
