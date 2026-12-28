using System.Management.Automation;
using System.Management.Automation.Remoting;

namespace Microsoft.PowerShell.Mxc;

/// <summary>
/// The job returned by Start-MxcJob. It presents the streams of the remoting job that runs the script, and finishes
/// only after the container has ended and its denials are collected.
/// </summary>
public sealed class MxcJob : Job
{
    private readonly Job _remote;
    private readonly MxcContainedRunspace _contained;
    private readonly MxcDenialCapture? _capture;
    private readonly object _errorLock = new();
    private readonly List<Action> _copies = new();
    private int _finishing;
    private volatile bool _stopRequested;
    private volatile bool _killed;

    internal MxcJob(string command, string? name, Job remote, MxcContainedRunspace contained, MxcDenialCapture? capture, MxcLaunchPlan plan)
        : base(command, name)
    {
        _remote = remote;
        _contained = contained;
        _capture = capture;
        PolicyName = plan.Policy.Name;
        PolicyHash = plan.Hash;
        PSJobTypeName = "MxcJob";

        var streams = Source;
        // Output objects and error records are data and stay as they are. What the other streams hold is on its way to
        // the terminal, so it is copied without its control codes (design D32).
        Output = streams.Output;
        Relay(streams.Warning, Warning, Clean);
        Relay(streams.Verbose, Verbose, Clean);
        Relay(streams.Debug, Debug, Clean);
        Relay(streams.Information, Information, Clean);
        Relay(streams.Progress, Progress, Clean);
        // Errors are copied too: the remote job closes its streams before a lost denial report is known.
        Relay(streams.Error, Error, record => IsOwnStop(record.Exception) ? null : record);

        SetJobState(JobState.Running);
        streams.StateChanged += (_, e) => { if (IsFinished(e.JobStateInfo.State)) Finish(); };
        if (IsFinished(streams.JobStateInfo.State)) Finish();
    }

    private Job Source => _remote.ChildJobs.Count > 0 ? _remote.ChildJobs[0] : _remote;

    public string? PolicyName { get; }
    public string PolicyHash { get; }
    /// <summary>
    /// Filled before the job finishes when Start-MxcJob had -MxcDenialVariable. A job whose denials could not be read
    /// ends as Failed.
    /// </summary>
    public IReadOnlyList<MxcDenial> Denials => _capture?.Denials ?? (IReadOnlyList<MxcDenial>)Array.Empty<MxcDenial>();

    public override bool HasMoreData =>
        !IsFinished(JobStateInfo.State) || Output.Count > 0 || Error.Count > 0 || Warning.Count > 0 ||
        Verbose.Count > 0 || Debug.Count > 0 || Information.Count > 0 || Progress.Count > 0;

    public override string Location => "MXC";

    public override string StatusMessage => Source.StatusMessage;

    public override void StopJob()
    {
        if (IsFinished(JobStateInfo.State)) return;
        // A script that had already ended keeps the state it ended with.
        if (!IsFinished(Source.JobStateInfo.State)) _stopRequested = true;
        var stop = Task.Run(_remote.StopJob);
        // A container that does not answer the stop request is killed.
        if (Task.WaitAny(new[] { stop }, TimeSpan.FromSeconds(10)) != 0)
        {
            _killed = _stopRequested;
            _contained.Process?.Kill();
        }
        Finished.WaitOne(TimeSpan.FromSeconds(30));
    }

    private static bool IsFinished(JobState state) => state is JobState.Completed or JobState.Failed or JobState.Stopped;

    // What stopping looks like when it is reported as a failure, which is the stop working and not an error: PowerShell's
    // remoting can fail a pipeline that we stopped, mostly just after it started, and killing a container that does not
    // answer breaks its transport.
    private bool IsOwnStop(Exception? error) =>
        _stopRequested && (error is PSRemotingDataStructureException || (_killed && error is PSRemotingTransportException));

    // Adds what `from` receives to `to`, changed or, for null, left out. Copy() catches up with anything not yet seen.
    private void Relay<T>(PSDataCollection<T> from, PSDataCollection<T> to, Func<T, T?> change) where T : class
    {
        var copied = 0;
        var gate = new object();
        void Catch()
        {
            lock (gate)
                while (copied < from.Count)
                    if (change(from[copied++]) is { } item) to.Add(item);
        }
        _copies.Add(Catch);
        from.DataAdded += (_, _) => Catch();
        Catch();
    }

    private void Copy()
    {
        foreach (var copy in _copies) copy();
    }

    private static string Text(string? text) => MxcTerminalText.Output(text);

    private static WarningRecord Clean(WarningRecord record) =>
        Text(record.Message) == record.Message ? record : new WarningRecord(record.FullyQualifiedWarningId, Text(record.Message));

    private static VerboseRecord Clean(VerboseRecord record) =>
        Text(record.Message) == record.Message ? record : new VerboseRecord(Text(record.Message));

    private static DebugRecord Clean(DebugRecord record) =>
        Text(record.Message) == record.Message ? record : new DebugRecord(Text(record.Message));

    private static InformationRecord Clean(InformationRecord record)
    {
        var clean = new InformationRecord(CleanData(record.MessageData), Text(record.Source)) { TimeGenerated = record.TimeGenerated };
        clean.Tags.AddRange(record.Tags);
        return clean;
    }

    // From a job, Write-Host's message arrives deserialized, which MxcTerminalText does not know. Any other object is
    // shown as its text, so when that holds control codes it becomes the cleaned text.
    private static object? CleanData(object? data)
    {
        if (data is PSObject message && message.TypeNames.Contains("Deserialized.System.Management.Automation.HostInformationMessage"))
            return new HostInformationMessage
            {
                Message = Text(message.Properties["Message"]?.Value?.ToString()),
                NoNewLine = LanguagePrimitives.IsTrue(message.Properties["NoNewLine"]?.Value),
                ForegroundColor = Color(message.Properties["ForegroundColor"]?.Value),
                BackgroundColor = Color(message.Properties["BackgroundColor"]?.Value),
            };
        var clean = MxcTerminalText.Data(data);
        if (!ReferenceEquals(clean, data) || data is null) return clean;
        var text = data.ToString();
        return Text(text) == text ? data : Text(text);
    }

    private static ConsoleColor? Color(object? value) => LanguagePrimitives.TryConvertTo<ConsoleColor>(value, out var color) ? color : null;

    private static ProgressRecord Clean(ProgressRecord record)
    {
        // Not empty, or the record refuses it.
        static string Required(string? text) => Text(text) is { Length: > 0 } clean ? clean : " ";
        return new ProgressRecord(record.ActivityId, Required(record.Activity), Required(record.StatusDescription))
        {
            CurrentOperation = Text(record.CurrentOperation),
            ParentActivityId = record.ParentActivityId,
            PercentComplete = record.PercentComplete,
            RecordType = record.RecordType,
            SecondsRemaining = record.SecondsRemaining,
        };
    }

    private void AddReason(Exception? reason)
    {
        if (reason is null) return;
        var record = (reason as IContainsErrorRecord)?.ErrorRecord;
        record = record is null
            ? new ErrorRecord(reason, "MxcJobFailed", ErrorCategory.OperationStopped, this)
            {
                ErrorDetails = new ErrorDetails($"The contained job '{Name}' failed: {MxcTerminalText.Output(reason.Message)} " +
                    "Invoke-MxcCommand with the same script block and policy shows the failure as it happens."),
            }
            : new ErrorRecord(record, reason);
        lock (_errorLock)
            if (!Error.Any(e => e.Exception.Message == record.Exception.Message)) Error.Add(record);
    }

    private void Finish()
    {
        if (Interlocked.Exchange(ref _finishing, 1) != 0) return;
        // Not on the calling thread: it is the runspace's own event thread, which closing the runspace would wait for.
        ThreadPool.QueueUserWorkItem(_ =>
        {
            var state = Source.JobStateInfo.State;
            try
            {
                Copy();
                if (state == JobState.Failed && IsOwnStop(Source.JobStateInfo.Reason)) state = JobState.Stopped;
                if (state == JobState.Failed) AddReason(Source.JobStateInfo.Reason);
                _contained.Dispose();
                if (_contained.CaptureFailure is { } failure)
                {
                    lock (_errorLock) Error.Add(MxcLaunchCmdlet.ToErrorRecord(failure, failure.Policy));
                    state = JobState.Failed;
                }
            }
            catch (Exception e)
            {
                var failed = new ErrorRecord(e, "MxcJobCleanupFailed", ErrorCategory.CloseError, this)
                {
                    ErrorDetails = new ErrorDetails($"The contained job '{Name}' ended, but cleaning up after it failed: " +
                        $"{MxcTerminalText.Output(e.Message)} Look for its container with Get-MxcContainer, and end one still listed " +
                        "with Stop-MxcContainer."),
                };
                lock (_errorLock) Error.Add(failed);
                state = JobState.Failed;
            }
            finally { SetJobState(state); }
        });
    }

    protected override void Dispose(bool disposing)
    {
        if (disposing)
        {
            StopJob();
            _contained.Dispose();
            _remote.Dispose();
        }
        base.Dispose(disposing);
    }
}
