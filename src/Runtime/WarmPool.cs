using System.Management.Automation;

namespace Microsoft.PowerShell.Mxc.Runtime;

/// <summary>
/// Contained PowerShells that were started ahead, per policy. Each becomes one session's and is never used again; another
/// is started in its place. One that is gone or no longer fits is dropped, and the session starts its own.
/// </summary>
internal static class WarmPool
{
    private sealed class Pool
    {
        internal required MxcPolicy Policy;
        internal int Count;
        internal bool AllowUnenforced;
        internal readonly Queue<ServerConnection> Idle = new();
        internal bool Filling;
        internal int Waiting;
        internal bool Removed;
    }

    private static readonly Dictionary<(string Hash, string? Name), Pool> s_pools = new();

    private static (string, string?) Key(MxcPolicy policy) => (MxcServices.Get<IMxcPolicyService>().GetHash(policy), policy.Name);

    /// <summary>Refuses at once what the launcher would refuse; the containers themselves start in the background.</summary>
    internal static void Set(MxcPolicy policy, int count, bool allowUnenforced)
    {
        if (count > 0) MxcLauncher.Check(ServerLaunch.Request(policy, allowUnenforced, ContainerList.Warm));
        var key = Key(policy);
        var over = new List<ServerConnection>();
        lock (s_pools)
        {
            if (!s_pools.TryGetValue(key, out var pool))
            {
                if (count == 0) return;
                s_pools[key] = pool = new Pool { Policy = policy.Clone() };
            }
            pool.Count = count;
            pool.AllowUnenforced = allowUnenforced;
            if (count == 0) Remove(key, pool);
            while (pool.Idle.Count > count) over.Add(pool.Idle.Dequeue());
            Fill(pool);
        }
        foreach (var connection in over) connection.Dispose();
    }

    private static void Remove((string, string?) key, Pool pool)
    {
        s_pools.Remove(key);
        pool.Removed = true;
        Monitor.PulseAll(s_pools);
    }

    /// <summary>One at a time, so that a large pool does not take the whole machine. Call with the lock held.</summary>
    private static void Fill(Pool pool)
    {
        if (pool.Filling || pool.Removed || pool.Idle.Count >= pool.Count) return;
        pool.Filling = true;
        _ = Task.Factory.StartNew(() =>
        {
            while (true)
            {
                ServerConnection? connection = null;
                try { connection = ServerConnection.Open(ServerLaunch.Request(pool.Policy, pool.AllowUnenforced, ContainerList.Warm), ContainerList.Warm); }
                catch (Exception)
                {
                    // Nobody waits here to be warned. A session that starts its own container meets it too and reports it, and
                    // Get-MxcContainer shows how many are warm. It is not tried again before the pool is next used or set.
                }
                var keep = false;
                lock (s_pools)
                {
                    if (connection is not null && !pool.Removed && pool.Idle.Count < Math.Max(pool.Count, pool.Waiting)) { pool.Idle.Enqueue(connection); keep = true; }
                    var more = connection is not null && !pool.Removed && pool.Idle.Count < pool.Count;
                    if (!more) pool.Filling = false;
                    Monitor.PulseAll(s_pools);
                    if (more) continue;
                }
                if (!keep) connection?.Dispose();
                return;
            }
        }, CancellationToken.None, TaskCreationOptions.LongRunning, TaskScheduler.Default);
    }

    /// <summary>A started server for this launch, or null when there is none.</summary>
    internal static ServerConnection? Take(MxcLaunchRequest request)
    {
        Pool? pool;
        lock (s_pools) if (s_pools.Count == 0) return null;
        var key = Key(request.Policy);
        lock (s_pools) if (!s_pools.TryGetValue(key, out pool)) return null;
        // What would refuse this launch now refuses it here as well, whatever was true when the pool was filled.
        MxcLauncher.Check(request);
        while (true)
        {
            ServerConnection? connection;
            lock (s_pools)
            {
                // The one that is being started will be there sooner than one started now; for a second caller it would not.
                while (pool.Idle.Count == 0 && pool is { Filling: true, Removed: false, Waiting: 0 })
                {
                    pool.Waiting++;
                    try { Monitor.Wait(s_pools); } finally { pool.Waiting--; }
                }
                pool.Idle.TryDequeue(out connection);
                Fill(pool);
            }
            if (connection is null) return null;
            if (connection.IsAlive && Fits(connection.Server.Request, request)) return connection;
            connection.Dispose();
        }
    }

    private static bool Fits(MxcLaunchRequest had, MxcLaunchRequest wanted) =>
        had.Process.CommandLine == wanted.Process.CommandLine && had.Process.WorkingDirectory == wanted.Process.WorkingDirectory
        // It decides whether modules load, and a session can load them before it sends what has changed.
        && had.Process.Environment.GetValueOrDefault(HostExecutionPolicy.Variable) == wanted.Process.Environment.GetValueOrDefault(HostExecutionPolicy.Variable)
        // Otherwise the session sends what has changed.
        && (wanted.Policy.Sidecar.StateSync != MxcStateSync.None
            || (had.Process.Environment.Count == wanted.Process.Environment.Count
                && had.Process.Environment.All(e => wanted.Process.Environment.TryGetValue(e.Key, out var value) && value == e.Value)));

    internal static void Clear()
    {
        var all = new List<ServerConnection>();
        lock (s_pools)
        {
            foreach (var (key, pool) in s_pools.ToArray()) { Remove(key, pool); all.AddRange(pool.Idle); pool.Idle.Clear(); }
        }
        foreach (var connection in all) connection.Dispose();
    }
}
