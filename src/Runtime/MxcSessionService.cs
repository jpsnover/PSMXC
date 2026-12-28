using System.Management.Automation;

namespace Microsoft.PowerShell.Mxc.Runtime;

internal sealed class MxcSessionService : IMxcSessionService
{
    private readonly Dictionary<(string Hash, PSLanguageMode, PSLanguageMode, bool, bool), MxcSession> _shared = new();
    private readonly List<MxcSession> _sessions = new();

    public IReadOnlyList<IMxcSession> Sessions { get { lock (_sessions) return _sessions.ToArray(); } }

    public IMxcSession GetOrCreate(MxcPolicy policy, MxcSessionOptions options)
    {
        ArgumentNullException.ThrowIfNull(policy);
        ArgumentNullException.ThrowIfNull(options);
        MxcLauncher.RefuseSession(policy);
        var key = (MxcServices.Get<IMxcPolicyService>().GetHash(policy), options.LanguageMode, options.EndpointLanguageMode, options.AllowUnenforced, options.NoHostPrompt);
        MxcSession session;
        lock (_sessions)
        {
            if (options.Dedicated || !_shared.TryGetValue(key, out session!) || session.State is MxcSessionState.Closed or MxcSessionState.Broken)
            {
                // The caller may change its objects later, or use them for another session; this one keeps what they say now.
                session = new MxcSession(policy.Clone(), Copy(options), Remove);
                _sessions.Add(session);
                if (!options.Dedicated) _shared[key] = session;
            }
        }
        if (options.Start != MxcStart.Lazy)
            _ = Task.Run(() =>
            {
                try { session.EnsureStarted(); }
                catch (MxcException) { /* The first call reports it. */ }
            });
        return session;
    }

    private static MxcSessionOptions Copy(MxcSessionOptions o)
    {
        var copy = new MxcSessionOptions
        {
            Start = o.Start, LanguageMode = o.LanguageMode, EndpointLanguageMode = o.EndpointLanguageMode,
            AllowUnenforced = o.AllowUnenforced, NoHostPrompt = o.NoHostPrompt, Dedicated = o.Dedicated,
        };
        copy.ShareVariable.AddRange(o.ShareVariable);
        return copy;
    }

    private void Remove(MxcSession session)
    {
        lock (_sessions)
        {
            _sessions.Remove(session);
            foreach (var key in _shared.Where(p => p.Value == session).Select(static p => p.Key).ToArray()) _shared.Remove(key);
        }
    }

    internal void DisposeAll()
    {
        foreach (var session in Sessions) session.Dispose();
    }
}
