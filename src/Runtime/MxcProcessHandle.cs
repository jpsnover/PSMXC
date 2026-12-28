using Sdk = Microsoft.Mxc.Sdk.V1;

namespace Microsoft.PowerShell.Mxc.Runtime;

internal sealed class MxcProcessHandle : IMxcProcess
{
    private readonly Sdk.MxcProcess _process;
    private readonly MxcLaunchRequest _request;
    private readonly IMxcPolicyService _policies;
    private readonly object _lock = new();
    private Task<int>? _exit;
    private int? _exitCode;
    private bool _disposed;
    private bool _settled;
    private MxcException? _captureError;
    private readonly IDisposable? _interrupts;

    internal MxcProcessHandle(Sdk.MxcProcess process, MxcLaunchRequest request, IMxcPolicyService policies)
    {
        _process = process; _request = request; _policies = policies;
        Id = checked((int)process.Id);
        // Taken now: the SDK drains or closes streams nobody has taken once someone waits.
        if (!request.InheritConsole)
        {
            StandardInput = process.StandardInput;
            StandardOutput = process.StandardOutput;
            StandardError = process.StandardError;
        }
        else _interrupts = InterruptForwarder.Attach(this);
    }

    public int Id { get; }
    public Stream? StandardInput { get; }
    public Stream? StandardOutput { get; }
    public Stream? StandardError { get; }

    public bool HasExited
    {
        get
        {
            lock (_lock)
            {
                if (_exitCode is not null || _disposed) return true;
                if (_exit is { IsCompleted: true }) return true;
                var code = 0;
                if (!ComThread.Run(() => _process.TryGetExitCode(out code))) return false;
                _exitCode = code;
                Settle();
                return true;
            }
        }
    }

    public Task<int> WaitForExitAsync(CancellationToken cancellationToken = default)
    {
        Task<int> exit;
        lock (_lock)
        {
            if (_exitCode is { } code) return Task.FromResult(code);
            exit = _exit ??= WaitCoreAsync();
        }
        return exit.WaitAsync(cancellationToken);
    }

    // One wait for the process's whole life: a caller that cancels abandons the wait, not the process.
    private async Task<int> WaitCoreAsync()
    {
        try
        {
            var result = await ComThread.Run(() => _process.WaitAsync(CancellationToken.None)).ConfigureAwait(false);
            lock (_lock) { _exitCode = result.ExitCode; Settle(); }
            return result.ExitCode;
        }
        catch (Sdk.MxcException e) { throw MxcLauncher.Refused(e, _request.Policy); }
    }

    public void Kill()
    {
        lock (_lock) if (_disposed || _exitCode is not null) return;
        try { ComThread.Run(_process.Kill); }
        catch (Exception) when (HasExited) { /* It ended by itself meanwhile, which is all that was wanted. */ }
    }

    /// <summary>
    /// What is left to do when it has exited. MXC adds a process id and a GUID to the report's file name and writes a raw
    /// event dump beside it. Callers were promised one report at DenialsPath. That part runs once, under the lock, while
    /// the SDK object is still alive.
    /// </summary>
    private void Settle()
    {
        _interrupts?.Dispose();
        if (_settled || _request.DenialsPath is not { } wanted) return;
        _settled = true;
        try
        {
            var metadata = ComThread.Run(() => _process.OutputMetadata);
            if (metadata?.CaptureDenials?.OutputPath is { } written)
            {
                if (!string.Equals(written, wanted, StringComparison.OrdinalIgnoreCase)) File.Move(written, wanted, overwrite: true);
                File.Delete(Path.ChangeExtension(written, ".verbose.json"));
            }
            else _captureError = new MxcException("MxcDenialCaptureFailed",
                $"The denials of process {Id} under policy '{_request.Policy}' are not known: MXC wrote no report to '{wanted}': " +
                $"{ContainerFault.Clause(metadata?.CaptureDenialsError?.Message ?? "it gave no reason")}. This does not mean that nothing was denied. Check that you can write to that folder, and run the command again.",
                null, _request.Policy);
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or Sdk.MxcException)
        {
            _captureError = Unreadable(e);
        }
    }

    /// <summary>Throws rather than report "no denials" when the report is missing.</summary>
    public IReadOnlyList<MxcDenial> GetDenials()
    {
        if (_request.DenialsPath is null) return Array.Empty<MxcDenial>();
        if (!HasExited) throw new InvalidOperationException($"The denials of contained process {Id} cannot be read while it runs, because MXC writes them when it exits. Wait for it with WaitForExitAsync or Wait-Process first.");
        if (_captureError is not null) throw _captureError;
        string report;
        try
        {
            using var file = new FileStream(_request.DenialsPath, FileMode.Open, FileAccess.Read, FileShare.Read | FileShare.Delete);
            report = ReadReport(file, _request.Policy);
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { throw Unreadable(e); }
        return _policies.ReadDenials(report);
    }

    /// <summary>Contained code decides how much is denied, and so how long the report is.</summary>
    internal static long MaxReport { get; set; } = 16L << 20;

    internal static string ReadReport(Stream file, MxcPolicy policy)
    {
        if (file.CanSeek && file.Length > MaxReport) throw TooLarge();
        using var all = new MemoryStream();
        var buffer = new byte[64 * 1024];
        for (int n; (n = file.Read(buffer, 0, buffer.Length)) > 0;)
        {
            if (all.Length + n > MaxReport) throw TooLarge();       // it can have grown since
            all.Write(buffer, 0, n);
        }
        all.Position = 0;
        using var text = new StreamReader(all);
        return text.ReadToEnd();

        MxcException TooLarge() => new("MxcDenialCaptureFailed",
            $"The denials under policy '{policy}' were not read: the report is larger than {MaxReport >> 20} MB, because the contained command was denied so often. " +
            "Run less of it at a time, or first grant what it is known to need.", null, policy);
    }

    private MxcException Unreadable(Exception e) => new("MxcDenialCaptureFailed",
        $"The denials of process {Id} under policy '{_request.Policy}' are not known: the report '{_request.DenialsPath}' could not be read: {ContainerFault.Clause(e.Message)}. " +
        "This does not mean that nothing was denied. Check that you can read and write that file, and run the command again.", null, _request.Policy, e);

    /// <summary>Ends the container and returns once it has gone.</summary>
    public void Dispose()
    {
        lock (_lock) if (_disposed) return;
        Kill();
        try { WaitForExitAsync().Wait(TimeSpan.FromSeconds(10)); }
        catch (AggregateException) { /* Whoever waits for the exit code gets this error; here only the end counts. */ }
        lock (_lock) { if (_disposed) return; _disposed = true; }
        _interrupts?.Dispose();
        ComThread.Run(_process.Dispose);
    }
}
