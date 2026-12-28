using System.Management.Automation;
using System.Runtime.ExceptionServices;
using System.Text;
using Policy = Microsoft.PowerShell.Mxc.MxcPolicy;

namespace Microsoft.PowerShell.Mxc;

/// <summary>What Start-MxcProcess -PassThru returns: the members of Process that make sense across the boundary.</summary>
public sealed class MxcProcessHandle
{
    private readonly IMxcProcess _process;
    private readonly Task<int> _completion;
    private readonly MxcDenialCapture? _capture;

    internal MxcProcessHandle(IMxcProcess process, Task<int> completion, MxcDenialCapture? capture, MxcLaunchPlan plan, string fileName)
    {
        _process = process;
        _completion = completion;
        _capture = capture;
        Id = process.Id;
        FileName = fileName;
        PolicyName = plan.Policy.Name;
        PolicyHash = plan.Hash;
    }

    public int Id { get; }
    public string FileName { get; }
    public string? PolicyName { get; }
    public string PolicyHash { get; }
    /// <summary>True once the process has ended and its redirected output is written.</summary>
    public bool HasExited => _completion.IsCompleted;
    public int? ExitCode => _completion.IsCompletedSuccessfully ? _completion.Result : null;
    /// <summary>The run's denials, when -MxcDenialVariable was given. Throws if MXC recorded no report.</summary>
    public IReadOnlyList<MxcDenial> GetDenials()
    {
        // As it was thrown, with the stack it had where the report could not be read.
        if (_capture?.Failure is { } failure) ExceptionDispatchInfo.Throw(failure);
        return _capture?.Denials ?? (IReadOnlyList<MxcDenial>)Array.Empty<MxcDenial>();
    }

    /// <summary>What to know about how the run ended, such as links that were removed. Filled once it has ended.</summary>
    public IReadOnlyList<string> Warnings => _process.Warnings;

    public void WaitForExit() => _completion.GetAwaiter().GetResult();
    public bool WaitForExit(int milliseconds) => Task.WaitAny(new Task[] { _completion }, milliseconds) == 0;

    /// <summary>Kills the whole contained tree.</summary>
    public void Kill()
    {
        if (!_completion.IsCompleted) _process.Kill();
    }

    public override string ToString() => $"{Path.GetFileName(FileName)} ({Id})";
}

[Cmdlet(VerbsLifecycle.Start, "MxcProcess", SupportsShouldProcess = true)]
[OutputType(typeof(MxcProcessHandle))]
public sealed class StartMxcProcessCommand : MxcDenialVariableCmdlet
{
    private IMxcProcess? _waiting;
    private volatile bool _stopping;

    [Parameter(Mandatory = true)]
    [ValidateNotNull]
    public object MxcPolicy { get; set; } = null!;

    [Parameter(Mandatory = true, Position = 0)]
    [Alias("Path", "PSPath")]
    [ValidateNotNullOrEmpty]
    public string FilePath { get; set; } = "";

    /// <summary>Each element is exactly one argument of the program; nothing needs quoting by the caller.</summary>
    [Parameter(Position = 1)]
    [Alias("Args")]
    [AllowEmptyString]
    [AllowEmptyCollection]
    public string[]? ArgumentList { get; set; }

    [Parameter]
    public SwitchParameter Wait { get; set; }

    [Parameter]
    public SwitchParameter PassThru { get; set; }

    /// <summary>Accepted for Start-Process compatibility: a contained process always uses the caller's console.</summary>
    [Parameter]
    [Alias("nnw")]
    public SwitchParameter NoNewWindow { get; set; }

    [Parameter]
    [Alias("RSI")]
    [ValidateNotNullOrEmpty]
    public string? RedirectStandardInput { get; set; }

    [Parameter]
    [Alias("RSO")]
    [ValidateNotNullOrEmpty]
    public string? RedirectStandardOutput { get; set; }

    [Parameter]
    [Alias("RSE")]
    [ValidateNotNullOrEmpty]
    public string? RedirectStandardError { get; set; }

    /// <summary>For Start-Process -MxcPolicy: the list is joined with spaces, and split again, as Start-Process does.</summary>
    [Parameter(DontShow = true)]
    public SwitchParameter JoinArgumentList { get; set; }

    /// <summary>For pwsh -MxcPolicy: on this console, with $LASTEXITCODE and $? as for a program.</summary>
    [Parameter(DontShow = true)]
    public SwitchParameter AsNativeProgram { get; set; }

    [Parameter]
    public string? Verb { get; set; }

    [Parameter]
    public object? Credential { get; set; }

    protected override void EndProcessing()
    {
        foreach (var name in new[] { nameof(Verb), nameof(Credential) })
        {
            if (MyInvocation.BoundParameters.ContainsKey(name))
                Fail("MxcUnsupportedParameter",
                    $"'{FilePath}' was not started: -{name} cannot be used with a contained process, because ShellExecute and alternate " +
                    $"credentials bypass the MXC launch path. Remove -{name}.",
                    ErrorCategory.InvalidArgument, name);
        }
        // Without either, nobody could tell "nothing was denied" from "the run has not ended" or a lost report.
        if (MxcDenialVariable is not null && !Wait && !PassThru)
            Fail("MxcDenialVariableNeedsWait",
                $"'{FilePath}' was not started: -MxcDenialVariable '{MxcDenialVariable}' needs -Wait or -PassThru to show when the denials " +
                "are in. Add -Wait, or -PassThru and call WaitForExit() on what it returns.",
                ErrorCategory.InvalidArgument, MxcDenialVariable);

        var plan = Prepare(MxcPolicy);
        var pipesOnly = WslcLaunch.Applies(plan.Policy);
        if (pipesOnly && AsNativeProgram)
            Fail(new MxcException("MxcConsoleNotSupported",
                $"'{FilePath}' was not started: a {WslcLaunch.Name(plan.Policy)} cannot take this console, so no interactive shell can be started in one this way. " +
                (WslcLaunch.TakesNoInput(plan.Policy) ? "Give pwsh -Command or -File." : "Use Enter-MxcSession -MxcPolicy, or give pwsh -Command or -File."),
                null, plan.Policy), plan.Policy);
        if (RedirectStandardInput is not null && WslcLaunch.TakesNoInput(plan.Policy)) Fail(WslcLaunch.NoInput(plan.Policy), plan.Policy);
        var executable = ResolveExecutable(FilePath, plan.Policy);
        string commandLine = "";
        var arguments = ArgumentList ?? Array.Empty<string>();
        string? raw = null;
        if (AsNativeProgram) arguments = WithoutHistory(arguments, plan.Policy);
        if (JoinArgumentList)
        {
            raw = string.Join(' ', arguments);
            arguments = ContainedCommandLine.Split(raw);
            if (raw.Length == 0) raw = null;
        }
        try { commandLine = ContainedCommandLine.BuildAsPassed(plan.Policy, executable, arguments, raw); }
        catch (MxcException e) { Fail(e, plan.Policy); }

        var input = RedirectPath(RedirectStandardInput, nameof(RedirectStandardInput), plan.Policy);
        var output = RedirectPath(RedirectStandardOutput, nameof(RedirectStandardOutput), plan.Policy);
        var error = RedirectPath(RedirectStandardError, nameof(RedirectStandardError), plan.Policy);
        RequireDistinct(input, output, error, plan.Policy);

        if (!ShouldProcess($"{executable} (MXC policy {plan.Policy})", "Start contained process")) return;

        // Where there is no console to hand over, what the program writes is copied to this one, and it reads nothing.
        var redirected = pipesOnly || input is not null || output is not null || error is not null;
        var streams = new Stream?[3];
        MxcDenialCapture? capture = null;
        IMxcProcess? process = null;
        try
        {
            // The files are opened by the host before the launch, so the contained process cannot redirect them.
            streams[0] = Open(input, FileMode.Open, FileAccess.Read, nameof(RedirectStandardInput), plan.Policy);
            streams[1] = Open(output, FileMode.Create, FileAccess.Write, nameof(RedirectStandardOutput), plan.Policy);
            streams[2] = Open(error, FileMode.Create, FileAccess.Write, nameof(RedirectStandardError), plan.Policy);
            capture = CreateDenialCapture(plan.Policy);
            var request = plan.Request(commandLine) with { InheritConsole = !redirected, DenialsPath = capture?.FilePath };
            process = Launch("Process", plan, request, executable);
        }
        finally
        {
            if (process is null)
            {
                foreach (var stream in streams) stream?.Dispose();
                capture?.Collect(null);
            }
        }

        // The host then leaves the console and Ctrl+C to the program, as it does for one it starts itself.
        if (AsNativeProgram) Host.NotifyBeginApplication();
        var completion = RunAsync(process, redirected, streams, capture, utf8: pipesOnly);
        if (PassThru) WriteObject(new MxcProcessHandle(process, completion, capture, plan, executable));
        if (!Wait) return;

        _waiting = process;
        if (_stopping) Stop();
        try { completion.GetAwaiter().GetResult(); }
        catch (Exception e) when (e is IOException or MxcException)
        {
            // MXC's own refusal keeps its ErrorId.
            if (e is MxcException refused) WriteError(ToErrorRecord(refused, plan.Policy));
            else WriteError(new ErrorRecord(e, "MxcProcessFailed", ErrorCategory.OperationStopped, plan.Policy)
            {
                ErrorDetails = new ErrorDetails($"The contained '{executable}' (process {process.Id}) could not be followed to its end, " +
                    $"and its container was ended: {e.Message} Check that the files given to -RedirectStandardOutput and " +
                    "-RedirectStandardError can be written and that their disk has room."),
            });
        }
        foreach (var warning in process.Warnings) WriteWarning(MxcTerminalText.Output(warning));
        if (capture?.Failure is { } failure) WriteError(ToErrorRecord(failure, plan.Policy));
        if (!AsNativeProgram) return;
        Host.NotifyEndApplication();
        if (!completion.IsCompletedSuccessfully) return;
        SessionState.PSVariable.Set("global:LASTEXITCODE", completion.Result);
        if (completion.Result != 0) ReportExitCode("pwsh", completion.Result, capture?.Failure is not null);
    }

    protected override void StopProcessing()
    {
        _stopping = true;
        Stop();
    }

    // Ctrl+C at a contained shell is for the shell, which gets it from the console itself. PowerShell leaves a program
    // that has its console running in the same way, and stops the pipeline when it ends.
    private void Stop()
    {
        if (!AsNativeProgram) _waiting?.Kill();
    }

    /// <summary>
    /// PSReadLine of a shell that may not write its history file reports that at the first line typed, over what is
    /// typed. Such a shell is told not to save history, unless the arguments leave no room to tell it.
    /// </summary>
    private static string[] WithoutHistory(string[] arguments, Policy policy)
    {
        var noExit = arguments.Where(a => a.Length >= 4 && "-noexit".StartsWith(a, StringComparison.OrdinalIgnoreCase)).ToArray();
        if (!MxcRedirectedProgram.IsInteractive(arguments.Except(noExit).ToArray())) return arguments;
        var data = OperatingSystem.IsWindows()
            ? Path.Combine(System.Environment.GetFolderPath(System.Environment.SpecialFolder.ApplicationData), "Microsoft", "Windows", "PowerShell")
            : Path.Combine(System.Environment.GetEnvironmentVariable("XDG_DATA_HOME") is { Length: > 0 } xdg ? xdg
                : Path.Combine(System.Environment.GetFolderPath(System.Environment.SpecialFolder.UserProfile), ".local", "share"), "powershell");
        if (PolicyService.IsPathGranted(policy, Path.Combine(data, "PSReadLine"), write: true)) return arguments;
        return arguments.Except(noExit).Concat(new[]
        {
            "-NoExit", "-Command", "Set-PSReadLineOption -HistorySaveStyle SaveNothing -ErrorAction Ignore",
        }).ToArray();
    }

    /// <summary>Feeds and drains the pipes, then releases everything. Runs on after the cmdlet without -Wait.</summary>
    private static async Task<int> RunAsync(IMxcProcess process, bool redirected, Stream?[] files, MxcDenialCapture? capture, bool utf8)
    {
        try
        {
            var drains = new List<Task>();
            Task feed = Task.CompletedTask;
            if (redirected)
            {
                feed = Task.Run(() => FeedAsync(files[0], process.StandardInput));
                // A console shows bytes in its own code page, so text known to be UTF-8 (a Linux program's) is written as text.
                drains.Add(Task.Run(() => utf8 && files[1] is null && !Console.IsOutputRedirected
                    ? DrainTextAsync(process.StandardOutput, Console.Out)
                    : DrainAsync(process.StandardOutput, files[1], Console.OpenStandardOutput)));
                drains.Add(Task.Run(() => utf8 && files[2] is null && !Console.IsErrorRedirected
                    ? DrainTextAsync(process.StandardError, Console.Error)
                    : DrainAsync(process.StandardError, files[2], Console.OpenStandardError)));
            }
            var exitCode = await process.WaitForExitAsync().ConfigureAwait(false);
            await Task.WhenAll(drains).ConfigureAwait(false);
            // A child that never read its input leaves the feeder blocked; closing the pipe releases it.
            if (!feed.IsCompleted) await Task.WhenAny(feed, Task.Delay(1000)).ConfigureAwait(false);
            capture?.Collect(process);
            return exitCode;
        }
        finally
        {
            foreach (var file in files) file?.Dispose();
            capture?.Collect(process);
            process.Dispose();
        }
    }

    private static async Task FeedAsync(Stream? source, Stream? pipe)
    {
        if (pipe is null) return;
        try
        {
            if (source is not null) await source.CopyToAsync(pipe).ConfigureAwait(false);
            pipe.Dispose();
        }
        catch (Exception e) when (e is IOException or ObjectDisposedException) { /* The child stopped reading. */ }
    }

    private static async Task DrainAsync(Stream? pipe, Stream? file, Func<Stream> console)
    {
        if (pipe is null) return;
        var target = file ?? console();
        var buffer = new byte[8192];
        int read;
        while ((read = await pipe.ReadAsync(buffer).ConfigureAwait(false)) > 0)
        {
            await target.WriteAsync(buffer.AsMemory(0, read)).ConfigureAwait(false);
            await target.FlushAsync().ConfigureAwait(false);
        }
    }

    private static async Task DrainTextAsync(Stream? pipe, TextWriter console)
    {
        if (pipe is null) return;
        using var reader = new StreamReader(pipe, Encoding.UTF8, detectEncodingFromByteOrderMarks: false, 4096, leaveOpen: true);
        var buffer = new char[4096];
        int read;
        while ((read = await reader.ReadAsync(buffer.AsMemory()).ConfigureAwait(false)) > 0)
        {
            console.Write(buffer, 0, read);
            console.Flush();
        }
    }

    private Stream? Open(string? path, FileMode mode, FileAccess access, string parameterName, Policy policy)
    {
        if (path is null) return null;
        try { return new FileStream(path, mode, access, FileShare.Read); }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            var use = access == FileAccess.Read ? "read" : "write";
            Fail("MxcRedirectFailed",
                $"'{FilePath}' was not started: -{parameterName} '{path}' could not be opened to {use} it: {e.Message} " +
                $"Give a file in an existing folder that you can {use} and that no other program holds open.",
                ErrorCategory.OpenError, policy, e);
            throw;
        }
    }

    /// <summary>
    /// A link in a folder the container can write could point the host's read or write anywhere, so it is refused.
    /// </summary>
    private string? RedirectPath(string? path, string parameterName, Policy policy)
    {
        if (path is null) return null;
        var full = ResolveFilePath(path, parameterName, policy);
        for (var current = full; current is not null; current = Path.GetDirectoryName(current))
        {
            var parent = Path.GetDirectoryName(current);
            if (parent is not null && new FileInfo(current).LinkTarget is not null && PolicyService.IsPathGranted(policy, parent, write: true))
                Fail("MxcRedirectThroughLink",
                    $"'{FilePath}' was not started: -{parameterName} '{full}' goes through the link '{current}', which the contained process " +
                    "could have created. Give a path that goes through no link, or one in a folder the policy does not let it write.",
                    ErrorCategory.SecurityError, policy);
        }
        return full;
    }

    private void RequireDistinct(string? input, string? output, string? error, Policy policy)
    {
        var comparison = PathComparison;
        var twice = input is not null && (input.Equals(output, comparison) || input.Equals(error, comparison)) ? input
            : output is not null && output.Equals(error, comparison) ? output : null;
        if (twice is not null)
            Fail("MxcDuplicateRedirect",
                $"'{FilePath}' was not started: standard input, output and error must be redirected to different files, and '{twice}' " +
                "is given twice. Give each -RedirectStandard parameter its own file.", ErrorCategory.InvalidArgument, policy);
    }
}
