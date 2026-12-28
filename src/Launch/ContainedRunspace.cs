using System.Management.Automation;
using System.Management.Automation.Host;
using System.Management.Automation.Runspaces;

namespace Microsoft.PowerShell.Mxc;

/// <summary>A contained pwsh and the PSRP runspace to it. Disposing ends the container and collects its denials.</summary>
internal sealed class MxcContainedRunspace : IDisposable
{
    private readonly MxcDenialCapture? _capture;
    private int _disposed;

    private MxcContainedRunspace(Runspace runspace, IMxcProcess? process, MxcDenialCapture? capture)
    {
        Runspace = runspace;
        Process = process;
        _capture = capture;
    }

    public Runspace Runspace { get; }
    public IMxcProcess? Process { get; }
    /// <summary>Set by Dispose when the denials could not be read.</summary>
    public MxcException? CaptureFailure => _capture?.Failure;

    public static MxcContainedRunspace Open(MxcLaunchRequest request, PSHost? host, MxcDenialCapture? capture, CancellationToken cancellationToken,
        string? setup = null)
    {
        IMxcProcess? process = null;
        Runspace runspace;
        try
        {
            runspace = MxcServices.Get<IMxcRemotingService>().OpenRunspace(request, host, p => process = p, cancellationToken);
        }
        catch
        {
            capture?.Collect(null);
            throw;
        }

        var contained = new MxcContainedRunspace(runspace, process, capture);
        try
        {
            contained.Initialize(request, setup);
            return contained;
        }
        catch
        {
            contained.Dispose();
            throw;
        }
    }

    // The server starts in the home folder, except in a WSL container. `setup` runs while the session is still FullLanguage; the policy's
    // language mode applies to what runs from here on.
    private void Initialize(MxcLaunchRequest request, string? setup)
    {
        using var shell = System.Management.Automation.PowerShell.Create();
        shell.Runspace = Runspace;
        // A WSL container has another name for the folder, and the server was started in it.
        if (WslcLaunch.Applies(request.Policy))
            shell.AddScript("Microsoft.PowerShell.Management\\Set-Location -LiteralPath ([Environment]::CurrentDirectory) -ErrorAction Stop");
        else
            shell.AddCommand("Microsoft.PowerShell.Management\\Set-Location")
                .AddParameter("LiteralPath", request.Process.WorkingDirectory)
                .AddParameter("ErrorAction", ActionPreference.Stop);
        shell.Invoke();
        if (setup is not null)
        {
            shell.Commands.Clear();
            shell.AddScript(setup);
            InvokeOrFail(shell, request, "MxcSessionSetupFailed", "The contained session could not be prepared, so it cannot be used:",
                "Invoke-MxcCommand runs commands under the same policy and needs no such preparation.");
        }
        var mode = request.Policy.Sidecar.LanguageMode;
        if (mode == PSLanguageMode.FullLanguage) return;
        shell.Commands.Clear();
        // In its own scope, so that $ErrorActionPreference stays the session's own.
        shell.AddScript("$ErrorActionPreference = 'Stop'; $ExecutionContext.SessionState.LanguageMode = $args[0]", useLocalScope: true)
            .AddArgument(mode.ToString());
        InvokeOrFail(shell, request, "MxcLanguageModeFailed", $"The contained session could not be set to {mode}, so it was ended:",
            "Change powershell.languageMode in the policy to a mode this PowerShell can set.", "powershell.languageMode");
    }

    // Any error here ends the container: a session that is not as promised is never handed out.
    private static void InvokeOrFail(System.Management.Automation.PowerShell shell, MxcLaunchRequest request, string errorId, string message,
        string next, string? field = null)
    {
        Exception? failure = null;
        try { shell.Invoke(); }
        catch (RuntimeException e) { failure = e; }
        if (failure is null && !shell.HadErrors && shell.Streams.Error.Count == 0) return;
        var reason = failure?.Message ?? shell.Streams.Error.FirstOrDefault()?.ToString();
        throw new MxcException(errorId, $"{message} {reason ?? "PowerShell gave no reason."} (policy '{request.Policy}') {next}",
            field, request.Policy, failure);
    }

    public void Dispose()
    {
        if (Interlocked.Exchange(ref _disposed, 1) != 0) return;
        try
        {
            Runspace.Dispose();
        }
        finally
        {
            if (Process is { HasExited: false }) Process.Kill();
            _capture?.Collect(Process);
        }
    }
}

/// <summary>A launch cmdlet that runs script in a contained pwsh over PSRP.</summary>
public abstract class MxcRemotingCmdlet : MxcDenialVariableCmdlet
{
    /// <summary>Splats its argument to the real Invoke-Command. The name cannot clash with a $using: variable.</summary>
    private protected const string InvokeCommandScript =
        "param($__mxcParameters) Microsoft.PowerShell.Core\\Invoke-Command @__mxcParameters";

    private protected const string PipedInvokeCommandScript =
        "param($__mxcParameters) $input | Microsoft.PowerShell.Core\\Invoke-Command @__mxcParameters";

    private readonly CancellationTokenSource _cancel = new();

    private protected void ReportCaptureFailure(MxcContainedRunspace contained)
    {
        if (contained.CaptureFailure is { } failure) WriteError(ToErrorRecord(failure, failure.Policy));
    }

    private protected CancellationToken Cancellation => _cancel.Token;

    private protected void Cancel() => _cancel.Cancel();

    private protected MxcContainedRunspace OpenContained(string kind, MxcLaunchPlan plan, MxcDenialCapture? capture, bool permissive = false,
        string? setup = null)
    {
        var executable = ContainedPwsh(plan.Policy);
        MxcContainedRunspace? contained = null;
        try
        {
            var commandLine = ContainedCommandLine.Build(plan.Policy, executable, new[] { "-NoLogo", "-NoProfile", "-s" });
            var request = Audited(plan.Request(commandLine), kind, executable) with
            {
                DenialsPath = capture?.FilePath,
                Permissive = permissive,
            };
            contained = MxcContainedRunspace.Open(request, Host, capture, Cancellation, setup);
        }
        catch (MxcException e) { Fail(e, plan.Policy); }
        catch (OperationCanceledException) { throw new PipelineStoppedException(); }
        catch (Exception e) when (e is not PipelineStoppedException)
        {
            Fail("MxcLaunchFailed",
                $"The contained PowerShell ('{executable}', policy '{plan.Policy}') could not be started: {e.Message} " +
                "Run Get-MxcBackend -All to see whether the policy's containment is available, and Invoke-MxcNative with the same " +
                "policy to see whether any program starts under it.", ErrorCategory.OpenError, plan.Policy, e);
        }
        return contained!;
    }

    /// <summary>
    /// A PSSession for the runspace. Only a <paramref name="listed"/> one shows in Get-PSSession: PowerShell lists every
    /// session made with a cmdlet, and one that ends with its command would stay there as Closed.
    /// </summary>
    private protected PSSession NewSession(MxcContainedRunspace contained, bool listed = false) =>
        PSSession.Create(contained.Runspace, "MXC", listed ? this : null);
}
