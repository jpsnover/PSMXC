using System.Management.Automation;
using System.Management.Automation.Host;
using System.Management.Automation.Runspaces;

namespace Microsoft.PowerShell.Mxc;

/// <param name="CommandLine">Build it with <see cref="MxcCommandLine.Join"/>; its parsing differs per OS.</param>
public sealed record MxcProcessSpec(
    string CommandLine,
    string? WorkingDirectory,
    IReadOnlyDictionary<string, string> Environment,
    int TimeoutMilliseconds = 0);

public sealed record MxcLaunchRequest(MxcPolicy Policy, MxcProcessSpec Process)
{
    /// <summary>Record denials (blocked and logged) to this file.</summary>
    public string? DenialsPath { get; init; }
    /// <summary>Allow-and-record. Turns containment off; callers must have required -Force.</summary>
    public bool Permissive { get; init; }
    /// <summary>Attach the child to the caller's console instead of redirecting pipes.</summary>
    public bool InheritConsole { get; init; }
    public bool AllowUnenforced { get; init; }
    /// <summary>What the launch is for, as the audit record names it.</summary>
    public string? Kind { get; init; }
    /// <summary>The program for the audit record. Never its arguments, because they can carry secrets.</summary>
    public string? Executable { get; init; }
    /// <summary>Told why the audit record could not be written, on the thread that called Start. The launch goes on.</summary>
    public Action<string>? AuditFailed { get; init; }
}

/// <summary>
/// Starts a contained process. Implementations never fall back to an uncontained launch, and write an audit record with
/// the policy hash for every process they start.
/// </summary>
public interface IMxcLauncher
{
    IMxcProcess Start(MxcLaunchRequest request);
    /// <summary>Unpackaged pwsh usable in a container (MXC refuses MSIX builds on Windows).</summary>
    string ResolveContainedPwsh();
}

/// <summary>Plain PSRP runspaces on contained pwsh servers, for jobs, commands and interactive sessions.</summary>
public interface IMxcRemotingService
{
    /// <summary>
    /// Starts <paramref name="request"/> through <see cref="IMxcLauncher"/> and returns an opened remote runspace over
    /// the process's pipes (FullLanguage, no module bootstrap). The caller builds Process.CommandLine as a pwsh
    /// server-mode command line; InheritConsole is refused, because the pipes carry PSRP. Disposing the runspace ends
    /// the container and returns after it has exited. Throws <see cref="MxcException"/> when the launch is refused or
    /// the server does not answer; on any failure or cancellation the container is ended first.
    /// </summary>
    /// <param name="host">Receives host calls. Prompts are labelled as coming from a container.</param>
    /// <param name="started">Receives the process; its GetDenials() stays valid after the runspace is disposed.</param>
    Runspace OpenRunspace(MxcLaunchRequest request, PSHost? host, Action<IMxcProcess>? started = null,
        CancellationToken cancellationToken = default);
}

public interface IMxcProcess : IDisposable
{
    int Id { get; }
    Stream? StandardInput { get; }
    Stream? StandardOutput { get; }
    Stream? StandardError { get; }
    bool HasExited { get; }
    Task<int> WaitForExitAsync(CancellationToken cancellationToken = default);
    /// <summary>Kills the whole contained tree.</summary>
    void Kill();
    /// <summary>Denials recorded by the run, available after exit when DenialsPath was set.</summary>
    IReadOnlyList<MxcDenial> GetDenials();
    /// <summary>What the user should be told about how the run ended, available after exit.</summary>
    IReadOnlyList<string> Warnings => Array.Empty<string>();
}

public sealed class MxcSessionOptions
{
    public MxcStart Start { get; set; }
    public PSLanguageMode LanguageMode { get; set; } = PSLanguageMode.FullLanguage;
    public PSLanguageMode EndpointLanguageMode { get; set; } = PSLanguageMode.NoLanguage;
    public bool AllowUnenforced { get; set; }
    public bool NoHostPrompt { get; set; }
    /// <summary>Force a new session instead of sharing the one for this policy.</summary>
    public bool Dedicated { get; set; }
    /// <summary>Host variables copied by value in each envelope.</summary>
    public List<string> ShareVariable { get; } = new();
}

public enum MxcSessionState { NotStarted, Starting, Open, Broken, Closed }

/// <summary>
/// A note property the container adds when it serializes an object of TypeName: the result of Script with $_ as the
/// object, or null if it throws. Script comes from the module's own format files. It runs only in the container, in
/// the module's LanguageMode; the host passes it on as opaque text and never compiles it.
/// </summary>
public sealed record MxcComputedMember(string TypeName, string Name, string Script);

/// <summary>
/// Sessions are shared per (policy hash, LanguageMode, EndpointLanguageMode, AllowUnenforced, NoHostPrompt), and keep a
/// copy of the policy and options they were made with. With <see cref="MxcStart.Lazy"/>,
/// GetOrCreate never starts a container.
/// </summary>
public interface IMxcSessionService
{
    IMxcSession GetOrCreate(MxcPolicy policy, MxcSessionOptions options);
    IReadOnlyList<IMxcSession> Sessions { get; }
}

/// <remarks>ToString() reads "Untrusted (ProcessContainer, ConstrainedLanguage, not started)".</remarks>
public interface IMxcSession : IDisposable
{
    string Id { get; }
    string Name { get; }
    MxcPolicy Policy { get; }
    MxcSessionOptions Options { get; }
    MxcSessionState State { get; }
    int? ProcessId { get; }
    /// <summary>Idempotent and thread-safe.</summary>
    void EnsureStarted();
    /// <summary>
    /// Declares a module the container must import before its next command. Never starts the container. Declaring the
    /// same module again replaces its computed members.
    /// </summary>
    void AddModule(string moduleManifestPath, IReadOnlyList<MxcComputedMember>? computedMembers = null);
    void RemoveModule(string moduleManifestPath);
    /// <summary>Metadata of a module as validated data (see docs/design.md, metadata document). Starts the container.</summary>
    string GetModuleMetadataJson(string moduleManifestPath);
    /// <summary>
    /// Dynamic parameters of a command given what is bound so far, as a JSON array of the metadata document's
    /// parameter items. Hostile input. Starts the container. Throws <see cref="MxcException"/> with ErrorId
    /// MxcQueryTimeout when the module does not answer in time, so it cannot freeze the host's prompt.
    /// </summary>
    string GetDynamicParametersJson(string moduleManifestPath, string command, IReadOnlyList<MxcParameter> bound);
    /// <summary>
    /// Runs a parameter's argument completer: a JSON array of { text, listItem, toolTip }. Hostile input. Starts the
    /// container. Times out like <see cref="GetDynamicParametersJson"/>.
    /// </summary>
    string CompleteArgumentJson(string moduleManifestPath, string command, string parameter, string wordToComplete,
        IReadOnlyList<MxcParameter> bound);
    /// <summary>Runs one pipeline built from structured stages. Sends the state envelope first.</summary>
    /// <remarks>
    /// Invocations of one session may overlap and share the module's state. Invoke, WriteInput and CompleteInput never
    /// block on another invocation. An invocation that is waiting for input, for a host call, or for the host to read
    /// its output lets the others run, whatever order they started in. Output is flow-controlled, so callers must keep
    /// calling TryRead. TryRead may return a HostCall that belongs to another invocation of the session, which would
    /// otherwise deadlock; the caller must run it like its own. It already carries its own module's label.
    /// </remarks>
    IMxcInvocation Invoke(IReadOnlyList<MxcStage> stages, MxcInvocationContext context);
}

/// <summary>
/// A script block sent to the container: its text, and by value the caller's variables it reads. It appears as an
/// MxcParameter.Value, or inside an array or hashtable there. Runtime rebuilds it only when EndpointLanguageMode is
/// not NoLanguage (otherwise it throws <see cref="MxcException"/>), runs it in EndpointLanguageMode, and sets Variables
/// in the block's own scope, never in the module's or the global scope.
/// </summary>
/// <remarks>
/// Runtime recognises this by its CLR type on the host, never by type name or shape, so an object that came from a
/// container cannot pass itself off as one.
/// </remarks>
public sealed record MxcScriptBlock(string Text, IReadOnlyDictionary<string, object?> Variables);

/// <summary>
/// One command of a contained pipeline. Never script text, except <see cref="MxcScriptBlock"/> values inside
/// Parameters. A raw ScriptBlock there is refused, because its variables would be silently lost.
/// </summary>
public sealed record MxcStage(string Command, IReadOnlyList<MxcParameter> Parameters, string? Module = null);

/// <param name="Name">Null for a positional argument.</param>
public sealed record MxcParameter(string? Name, object? Value);

public sealed class MxcInvocationContext
{
    /// <summary>The caller's session state: source of location, preferences and shared variables.</summary>
    public required SessionState SessionState { get; init; }
    public PSHost? Host { get; init; }
    /// <summary>Label for prompts and warnings.</summary>
    public string? ModuleName { get; init; }
    public bool ExpectsInput { get; init; }
    /// <summary>Ask for an <see cref="MxcRecordKind.InputProcessed"/> record after each input.</summary>
    public bool MarkInput { get; init; }
}

public enum MxcRecordKind
{
    Output, Error, Warning, Verbose, Debug, Information, Progress, HostCall, Completed,
    /// <summary>
    /// Every stage has finished with one input, and all records it caused come before this one. Sent only when
    /// <see cref="MxcInvocationContext.MarkInput"/> is set: one for each WriteInput, in order, until Completed. One that
    /// was not asked for, or more of them than inputs, is a protocol error and ends the container.
    /// </summary>
    InputProcessed,
}

/// <summary>A contained pipeline's terminating error. ErrorRecord is the original record.</summary>
public sealed class MxcTerminatingException : RuntimeException
{
    /// <summary>True for ThrowTerminatingError, which ends only the statement; false for throw and -ErrorAction Stop.</summary>
    public bool StatementOnly { get; }
    /// <summary>Stage that raised it, or -1 when unknown.</summary>
    public int StageIndex { get; }

    public MxcTerminatingException(ErrorRecord errorRecord, bool statementOnly, int stageIndex)
        : base(errorRecord.Exception.Message, errorRecord.Exception, errorRecord)
    {
        StatementOnly = statementOnly;
        StageIndex = stageIndex;
    }
}

/// <summary>
/// Output: PSObject. Error: ErrorRecord. Other streams: their record type. HostCall: an Action to run on the
/// caller's pipeline thread. Completed: null on success, <see cref="MxcTerminatingException"/> for an error from the module, or
/// <see cref="MxcException"/> when the container or protocol fails. InputProcessed: null.
/// </summary>
/// <param name="StageIndex">Stage that produced the record, or -1 when unknown.</param>
public sealed record MxcRecord(MxcRecordKind Kind, object? Data, int StageIndex = -1);

/// <summary>A running contained pipeline. The caller drains it from its own pipeline thread.</summary>
public interface IMxcInvocation : IDisposable
{
    void WriteInput(object? value);
    void CompleteInput();
    /// <summary>False when nothing arrived in time. Exactly one Completed record ends the sequence.</summary>
    bool TryRead(out MxcRecord? record, int millisecondsTimeout);
    /// <summary>Asks the container to stop. Safe from any thread.</summary>
    void Stop();
    /// <summary>$LASTEXITCODE from the trailer, if the pipeline set it.</summary>
    int? LastExitCode { get; }
    /// <summary>
    /// What $? would be after the same pipeline in process. Valid after the Completed record. Null when the container
    /// can't tell for certain; the caller then treats any error record as a failure.
    /// </summary>
    bool? Succeeded => null;
}
