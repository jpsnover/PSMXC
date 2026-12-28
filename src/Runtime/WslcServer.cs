using System.Collections.Concurrent;
using System.Text.Json.Nodes;
using Sdk = Microsoft.Mxc.Sdk.V1;

namespace Microsoft.PowerShell.Mxc.Runtime;

/// <summary>
/// A PowerShell server in a WSL container of its own, made with MXC's lifecycle: provision, start, exec, deprovision. A
/// create-and-run container would keep its image store, and with it every other WSL container, for as long as the
/// session lives. The container goes with the server, whatever else runs in it.
/// </summary>
internal sealed class WslcServer : IMxcProcess
{
    private const int Killed = 137;
    private static readonly ConcurrentDictionary<WslcServer, bool> s_running = new();

    /// <summary>
    /// Other backends end a container with the process that started it. Here one would run on for about a minute, and
    /// that is what is left for a host that is killed.
    /// </summary>
    static WslcServer() => AppDomain.CurrentDomain.ProcessExit += static (_, _) =>
        Task.WaitAll(s_running.Keys.Select(static s => Task.Run(() => { s.Kill(); s._end.Wait(ExitLimit); })).ToArray(), ExitLimit);

    private const int ExitLimit = 3000;

    private readonly WslcCalls _calls;
    private readonly Sdk.IMxcProcess _server;
    private readonly string _id;
    private readonly string _marker;
    private readonly MxcPolicy _policy;
    private readonly CancellationTokenSource _ended = new();
    private readonly Task<int> _end;
    private volatile bool _killed;

    /// <param name="json">The request for a create-and-run container.</param>
    /// <param name="folder">Where the server starts, as the container names it.</param>
    internal static WslcServer Start(MxcLaunchRequest request, string json, string? folder, WslcCalls calls)
    {
        // An empty folder that only this container gets. By it WSL tells which container is ours.
        var marker = Path.Combine(Path.GetTempPath(), $"mxc-wslc-{Guid.NewGuid():n}");
        var provision = Provision(json, marker, request.Policy);
        Directory.CreateDirectory(marker);
        string? id = null;
        try
        {
            id = ContainerId(calls.Provision(provision));
            calls.Start(Phase("start", json, id).ToJsonString());
            return new WslcServer(calls, calls.Execute(Execute(json, id, folder)), id, marker, request);
        }
        catch (Exception)
        {
            // The first failure is the one to report.
            try { Remove(calls, json, id, marker); }
            catch (Sdk.MxcException) { /* What failed first is thrown below, and is what the caller needs. */ }
            throw;
        }
    }

    private WslcServer(WslcCalls calls, Sdk.IMxcProcess server, string id, string marker, MxcLaunchRequest request)
    {
        _calls = calls; _server = server; _id = id; _marker = marker; _policy = request.Policy;
        // Taken before anyone waits, because MXC then closes what nobody has taken.
        StandardInput = server.StandardInput;
        StandardOutput = server.StandardOutput;
        StandardError = server.StandardError;
        s_running[this] = true;
        _end = Task.Run(EndAsync);
        // Not left to MXC, whose way of ending a program takes long.
        if (request.Process.TimeoutMilliseconds is > 0 and var limit)
            _ = Task.Delay(limit, _ended.Token).ContinueWith(_ => Kill(), CancellationToken.None, TaskContinuationOptions.OnlyOnRanToCompletion, TaskScheduler.Default);
    }

    /// <summary>None: the server is a process of the WSL virtual machine.</summary>
    public int Id => 0;
    public Stream? StandardInput { get; }
    public Stream? StandardOutput { get; }
    public Stream? StandardError { get; }
    public bool HasExited => _end.IsCompleted;
    public Task<int> WaitForExitAsync(CancellationToken cancellationToken = default) => _end.WaitAsync(cancellationToken);
    public IReadOnlyList<MxcDenial> GetDenials() => Array.Empty<MxcDenial>();       // the launcher refuses to record any here

    /// <summary>Over when the container is, not only its server.</summary>
    private async Task<int> EndAsync()
    {
        var code = Killed;
        Sdk.MxcException? failure = null;
        try { code = (await _server.WaitAsync(CancellationToken.None).ConfigureAwait(false)).ExitCode; }
        catch (Sdk.MxcException e) { failure = e; }
        _ended.Cancel();
        try { Remove(_calls, null, _id, _marker); }
        catch (Sdk.MxcException e) { throw MxcLauncher.Refused(e, _policy); }
        finally { s_running.TryRemove(this, out _); }
        // MXC cannot say how a program ended that was ended from outside, and the container has gone.
        return failure is null || _killed ? code : throw MxcLauncher.Refused(failure, _policy);
    }

    private static void Remove(WslcCalls calls, string? json, string? id, string marker)
    {
        try { if (id is not null) calls.Deprovision(Phase("deprovision", json, id).ToJsonString()); }
        catch (Sdk.MxcException e) when (e.Code is Sdk.ErrorCode.NotProvisioned or Sdk.ErrorCode.StaleId) { /* MXC has removed it already. */ }
        finally
        {
            try { Directory.Delete(marker); }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException) { /* An empty folder in the temporary one stays. */ }
        }
    }

    public void Kill()
    {
        if (_end.IsCompleted) return;
        _killed = true;
        if (_calls.Kill(Path.GetFileName(_marker))) return;
        // Slower, by up to a minute. There is no way to warn from here, and the container ends all the same.
        try { ComThread.Run(_server.Kill); }
        catch (Exception) when (_end.IsCompleted) { /* It ended by itself meanwhile. */ }
    }

    public void Dispose()
    {
        Kill();
        try { _end.Wait(TimeSpan.FromSeconds(10)); }
        catch (AggregateException) { /* Whoever waits for the exit code gets this error. */ }
        // Not before the end: letting go of a server that still runs would not end it sooner.
        _end.ContinueWith(_ => _server.Dispose(), CancellationToken.None, TaskContinuationOptions.None, TaskScheduler.Default);
    }

    // ---- MXC's requests ----

    /// <summary>The part of a create-and-run request that makes the container. What the lifecycle can't do is refused.</summary>
    internal static string Provision(string json, string marker, MxcPolicy? policy)
    {
        var from = JsonNode.Parse(json)!.AsObject();
        var to = new JsonObject { ["version"] = (string?)from["version"], ["phase"] = "provision", ["containment"] = "wslc" };
        var own = new JsonObject();
        var newer = false;
        foreach (var (name, value) in from)
            switch (name)
            {
                case "version" or "containment" or "process": break;
                case "filesystem" or "network": to[name] = value?.DeepClone(); break;
                case "runtimeConfig": to[name] = value?.DeepClone(); newer = true; break;
                case "lifecycle" when value is JsonObject o && o.All(static p => p is { Key: "destroyOnExit", Value: JsonValue v } && v.TryGetValue(out bool yes) && yes): break;
                case "wslc":
                    foreach (var (setting, x) in value!.AsObject())
                        switch (setting)
                        {
                            case "image" or "imageTarPath": own[setting] = x?.DeepClone(); break;
                            case "portMappings": own[setting] = x?.DeepClone(); newer = true; break;
                            case "targetOs" when (string?)x == "linux": break;
                            default: throw Unsupported("wslc." + setting);
                        }
                    break;
                default: throw Unsupported(name);
            }
        // The published contract has neither of these.
        if (newer) to["version"] = "1.1.0-alpha";
        var files = to["filesystem"] as JsonObject;
        if (files is null) to["filesystem"] = files = new JsonObject();
        if (files["readonlyPaths"] is not JsonArray readable) files["readonlyPaths"] = readable = new JsonArray();
        readable.Add((JsonNode?)marker);
        to["wslc"] = new JsonObject { ["provision"] = own };
        return to.ToJsonString();

        MxcException Unsupported(string field) => new("MxcNotSupportedInSession",
            $"MXC policy '{policy}' sets {field}, which MXC cannot apply to the WSL container of a session, a job or a contained command block. " +
            "Remove it from the policy, or run a program with Start-MxcProcess or Invoke-MxcNative.", field, policy);
    }

    internal static string Execute(string json, string id, string? folder)
    {
        var process = JsonNode.Parse(json)!["process"]!.DeepClone().AsObject();
        process.Remove("timeout");
        process.Remove("cwd");
        if (folder is not null) process["cwd"] = folder;
        var request = Phase("exec", json, id);
        request["process"] = process;
        return request.ToJsonString();
    }

    private static JsonObject Phase(string phase, string? json, string id) => new()
    {
        ["version"] = json is null ? "1.0.0" : (string?)JsonNode.Parse(json)!["version"], ["phase"] = phase, ["sandboxId"] = id,
    };

    private static string ContainerId(string answer) => (string?)JsonNode.Parse(answer)?["result"]?["sandboxId"]
        ?? throw new Sdk.MxcException(Sdk.ErrorCode.BackendError, $"MXC made a WSL container and did not say which: it answered '{answer}'.");
}
