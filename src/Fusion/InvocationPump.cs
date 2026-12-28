using System.Management.Automation;
using System.Management.Automation.Runspaces;

namespace Microsoft.PowerShell.Mxc;

/// <param name="Invocation">The proxy's own invocation in the caller's script. Null when no proxy ran.</param>
/// <param name="Information">The stage's information preference; the container sends records whatever it is.</param>
/// <param name="Error">SilentlyContinue when the host must record the stage's errors without showing them.</param>
/// <param name="ErrorsFail">
/// Any error of the stage makes $? false, whatever the container says: with most bound -ErrorAction values the failure
/// cannot be added later without showing it, so it is not left open.
/// </param>
/// <param name="HoldsError">
/// With a bound SilentlyContinue nothing is shown, so the latest error can wait until the container has said whether the
/// command failed, and is then written in the way that gives $? that value.
/// </param>
internal sealed record StageOwner(InvocationInfo? Invocation, ActionPreference Information, ActionPreference Error, bool ErrorsFail, bool HoldsError)
{
    /// <summary>The proxy that stands for this stage alone; null for a filter, or when one cmdlet stands for every stage.</summary>
    internal PSCmdlet? Proxy { get; private init; }

    /// <param name="proxy">The stage's command, or null for a filter.</param>
    internal static StageOwner Of(PSCmdlet? proxy, PSCmdlet first, bool named = true)
    {
        var information = StageArguments.InformationAction(proxy ?? first);
        if (proxy is null) return new StageOwner(null, information, ActionPreference.Continue, false, false);
        var action = StageArguments.ErrorAction(proxy);
        var simple = action is ActionPreference.Continue or ActionPreference.SilentlyContinue or ActionPreference.Ignore;
        var silent = ErrorBinding.Of(proxy) is { Bound: true, Action: ActionPreference.SilentlyContinue };
        return new StageOwner(named ? proxy.MyInvocation : null, information, simple ? action : ActionPreference.Continue,
            ErrorsFail: !simple || !(ErrorBinding.Of(proxy).CanReport || silent), HoldsError: silent) { Proxy = named ? proxy : null };
    }
}

/// <summary>
/// One contained pipeline and the caller's side of its streams. Results are returned lazily and the engine writes
/// them, so a stop from a later command (Select-Object -First) unwinds as it does for any function.
/// </summary>
internal sealed class InvocationPump : IDisposable
{
    private const int PollMilliseconds = 50;    // how long Ctrl-C can go unnoticed

    // Error, warning and the other streams of a stage whose proxy has already ended. The nested command gives a record
    // that stage's identity, keeps it out of the last stage's -ErrorVariable and its like, and honours redirection.
    private const string WriteErrorAs =
        "param($r, $MyInvocation, $action) Microsoft.PowerShell.Utility\\Write-Error -ErrorRecord $r -CategoryActivity $r.CategoryInfo.Activity -ErrorAction $action";
    private static readonly ScriptBlock s_writeError = ScriptBlock.Create(WriteErrorAs);
    private static readonly ScriptBlock s_writeAs = ScriptBlock.Create("""
        param($kind, $data, $information)
        switch ($kind) {
            'Warning' { & { [CmdletBinding()] param($d) $PSCmdlet.WriteWarning($d) } $data -WarningAction Continue }
            'Verbose' { & { [CmdletBinding()] param($d) $PSCmdlet.WriteVerbose($d) } $data -Verbose }
            'Debug' { & { [CmdletBinding()] param($d) $PSCmdlet.WriteDebug($d) } $data -Debug }
            'Information' { & { [CmdletBinding()] param($d) $PSCmdlet.WriteInformation($d) } $data -InformationAction $information }
        }
        """);

    // The engine compiles every argument of a steppable pipeline that is not a plain variable or constant, each time one
    // is made. With a script block or a property written in here, an error costs over 1 ms on Windows instead of 0.05.
    private static readonly ScriptBlock s_run = ScriptBlock.Create("param($do, $a, $b, $c) & $do $a $b $c");

    private readonly IMxcSession _session;
    private readonly IReadOnlyList<MxcStage> _stages;
    private readonly IReadOnlyList<StageOwner> _owners;
    private readonly string? _module;
    private readonly bool _expectsInput;
    private readonly bool _nested;    // false when one cmdlet stands for every stage, so their records are its own
    private IMxcInvocation? _invocation;
    private bool _completed;
    private bool _inputCompleted;
    private int _unfinished;              // inputs the container has not finished with, when it marks them
    private bool _writerFailed;           // $? is false already
    private bool? _succeeded;             // the container's own $?, once the pipeline has completed
    private ErrorRecord? _error;          // the first one
    private ErrorRecord? _failure;        // the first one that is a failure whatever the container says
    private ErrorRecord? _held;           // the writer's latest one, received but not written yet

    /// <summary>
    /// What still has to make $? false. Errors are shown as they arrive, but only the end of the pipeline tells whether
    /// they are failures: in process, a function that calls Write-Error leaves $? true. A pipeline that never got that
    /// far, or a container that cannot tell, counts any error.
    /// </summary>
    internal ErrorRecord? UnreportedFailure => _writerFailed ? null : _succeeded switch
    {
        true => _failure,
        false => _error ?? new ErrorRecord(new MxcException("MxcCommandFailed",
            $"Running {Commands} in session '{_session.Name}' failed: the command set $? to false and wrote no error that says why. Run it with -Verbose and -Debug to see what it reports."),
            "MxcCommandFailed", ErrorCategory.NotSpecified, null),
        null => _error,
    };

    internal InvocationPump(IMxcSession session, IReadOnlyList<MxcStage> stages, IReadOnlyList<StageOwner> owners, string? module, bool expectsInput, bool nested = true)
    {
        (_session, _stages, _owners, _module, _expectsInput, _nested) = (session, stages, owners, module, expectsInput, nested);
    }

    /// <summary>Finish with each input, its results included, before the caller gets to write the next one.</summary>
    internal bool MarkInput { get; init; }

    private string Commands => string.Join(" | ", _stages.Select(static s => s.Command));

    internal void Start(PSCmdlet caller)
    {
        if (_invocation is not null) return;
        try { Invoke(caller); }
        catch (Exception e) when (e is not (PipelineStoppedException or MxcException or IContainsErrorRecord)) { throw Unexpected(e); }
    }

    /// <summary>Gives an error that has no id of its own one, and says what was being done.</summary>
    private MxcException Unexpected(Exception e) => new("MxcInvocationFailed",
        $"Running {Commands} in session '{_session.Name}' failed: {e.Message} ({e.GetType().Name}; the session is {_session.State}). " +
        "Look for the container with Get-MxcContainer. If it is not there, start a new one by importing the module again with Import-MxcModule -Force.", inner: e);

    private void Invoke(PSCmdlet caller)
    {
        // The first start can take seconds. Wait for it here so that Ctrl-C works meanwhile.
        if (_session.State is MxcSessionState.NotStarted or MxcSessionState.Starting)
        {
            var start = Task.Run(_session.EnsureStarted);
            while (!((IAsyncResult)start).AsyncWaitHandle.WaitOne(PollMilliseconds)) ThrowIfStopping(caller);
            start.GetAwaiter().GetResult();
        }
        _invocation = _session.Invoke(_stages, new MxcInvocationContext
        {
            SessionState = caller.SessionState, Host = caller.Host, ModuleName = _module, ExpectsInput = _expectsInput, MarkInput = MarkInput,
        });
        if (!_expectsInput) CompleteInput();
    }

    internal void WriteInput(object? value)
    {
        // A contained Select-Object -First may have ended the pipeline already.
        if (_completed) return;
        if (MarkInput) _unfinished++;
        _invocation!.WriteInput(value);
    }

    internal void CompleteInput()
    {
        if (_inputCompleted) return;
        _inputCompleted = true;
        if (!_completed) _invocation!.CompleteInput();
    }

    /// <param name="writer">The running command whose streams receive the records.</param>
    /// <param name="wait">
    /// True to run until the pipeline has completed. False to take only what has arrived, or with
    /// <see cref="MarkInput"/> until the container has finished with every input so far.
    /// </param>
    internal IEnumerable<object?> Drain(PSCmdlet writer, bool wait)
    {
        while (!_completed)
        {
            ThrowIfStopping(writer);
            var more = wait || _unfinished > 0;
            if (!_invocation!.TryRead(out var record, more ? PollMilliseconds : 0) || record is null)
            {
                if (more) continue;
                yield break;
            }
            if (record.Kind == MxcRecordKind.Output) yield return record.Data;
            else if (record.Kind == MxcRecordKind.InputProcessed) _unfinished = Math.Max(0, _unfinished - 1);
            else if (record.Kind == MxcRecordKind.Completed) Complete(writer, record);
            else Write(writer, record);
        }
    }

    private void Complete(PSCmdlet writer, MxcRecord record)
    {
        _completed = true;
        _succeeded = _invocation!.Succeeded;
        if (_invocation.LastExitCode is { } code) writer.SessionState.PSVariable.Set("global:LASTEXITCODE", code);
        if (_succeeded == true || record.Data is Exception) WriteHeldSoftly(writer);
        else WriteHeld(writer);
        if (record.Data is Exception failure) Throw(writer, failure);
    }

    /// <summary>
    /// Writes the held error so that it makes $? false. The commands call this from their last block, for a pipeline that a
    /// later command stopped before the container had reported; otherwise nothing is held by then.
    /// </summary>
    internal void WriteHeld(PSCmdlet writer)
    {
        if (_held is not { } error || writer.Stopping) return;
        _held = null;
        _writerFailed = true;
        writer.WriteError(error);
    }

    private void WriteHeldSoftly(PSCmdlet writer)
    {
        if (_held is not { } error) return;
        _held = null;
        RunNested(writer, true, s_writeError, error, _owners[^1].Invocation ?? writer.MyInvocation, _owners[^1].Error);
    }

    private void Write(PSCmdlet writer, MxcRecord record)
    {
        if (record.Kind == MxcRecordKind.HostCall) { ((Action)record.Data!)(); return; }
        if (record.Kind == MxcRecordKind.Progress) { writer.WriteProgress((ProgressRecord)record.Data!); return; }

        var last = !_nested || record.StageIndex < 0 || record.StageIndex >= _owners.Count - 1;
        if (record.Kind == MxcRecordKind.Error)
        {
            var error = (ErrorRecord)record.Data!;
            var owner = _owners[last ? _owners.Count - 1 : record.StageIndex];
            WriteHeldSoftly(writer);    // before the new one, whichever stage that is from, to keep their order
            if (last && owner.ErrorsFail)
            {
                _writerFailed = true;
                writer.WriteError(error);
                return;
            }
            _error ??= new ErrorRecord(error, null);
            if (owner.ErrorsFail) _failure ??= _error;
            if (last && owner.HoldsError) { _held = error; return; }
            RunNested(writer, last, s_writeError, error, owner.Invocation ?? writer.MyInvocation, owner.Error);
            return;
        }

        var data = record.Data is InformationalRecord text ? text.Message : record.Data!;
        // With -Debug bound, the engine asks for confirmation after every warning and verbose record a cmdlet writes.
        // A script module's own records never do that.
        var asks = record.Kind is MxcRecordKind.Warning or MxcRecordKind.Verbose && writer.MyInvocation.BoundParameters.ContainsKey("Debug");
        if (!last || asks)
        {
            RunNested(writer, last, s_writeAs, record.Kind.ToString(), data, last ? ActionPreference.Continue : _owners[record.StageIndex].Information);
            return;
        }
        switch (record.Kind)
        {
            case MxcRecordKind.Warning: writer.WriteWarning((string)data); break;
            case MxcRecordKind.Verbose: writer.WriteVerbose((string)data); break;
            case MxcRecordKind.Debug: writer.WriteDebug((string)data); break;
            case MxcRecordKind.Information: writer.WriteInformation((InformationRecord)data); break;
        }
    }

    /// <summary>
    /// ThrowTerminatingError ends the caller's statement; throw and -ErrorAction Stop end its script. Continuing after
    /// the second kind would run code the caller expects to be skipped.
    /// </summary>
    private void Throw(PSCmdlet writer, Exception failure)
    {
        var error = ToErrorRecord(failure is MxcException or IContainsErrorRecord ? failure : Unexpected(failure));
        _writerFailed = true;
        var owner = failure is MxcTerminatingException { StageIndex: >= 0 } e && e.StageIndex < _owners.Count ? _owners[e.StageIndex] : null;
        if (failure is not MxcTerminatingException { StatementOnly: false })
        {
            // The command that throws is the one the error names, in $_.InvocationInfo and in what the user reads.
            (owner?.Proxy ?? writer).ThrowTerminatingError(error);
            return;
        }
        writer.InvokeCommand.InvokeScript(WriteErrorAs, true, PipelineResultTypes.Error, null, error, owner?.Invocation ?? writer.MyInvocation, ActionPreference.Stop);
    }

    /// <summary>
    /// Runs a script that writes to the streams of a running command, without its errors making that command fail.
    /// </summary>
    /// <param name="own">
    /// True when the records are the command's own: its -ErrorVariable and those of the functions around it get them too.
    /// In process, the records of an earlier command in a pipeline reach neither.
    /// </param>
    private static void RunNested(PSCmdlet writer, bool own, ScriptBlock script, object a, object b, object c)
    {
        var arguments = new[] { script, a, b, c };
        if (!own)
        {
            writer.InvokeCommand.InvokeScript(s_run.ToString(), true, PipelineResultTypes.Error, null, arguments);
            return;
        }
        using var pipeline = s_run.GetSteppablePipeline(CommandOrigin.Internal, arguments);
        pipeline.Begin(writer);
        pipeline.Process();
        pipeline.End();
    }

    /// <summary>
    /// Makes $? false and leaves no other trace: an ignored error does just that. A cmdlet reads
    /// $ErrorActionPreference once, at the first error it writes itself, so this must be its only one.
    /// </summary>
    internal static void Fail(PSCmdlet function, ErrorRecord failure)
    {
        function.InvokeCommand.InvokeScript("Microsoft.PowerShell.Utility\\Set-Variable -Name ErrorActionPreference -Value Ignore -Scope 1 -WhatIf:$false -Confirm:$false",
            true, PipelineResultTypes.None, null);
        function.WriteError(failure);
    }

    internal static ErrorRecord ToErrorRecord(Exception e) => e switch
    {
        MxcException m => ToErrorRecord(m),
        IContainsErrorRecord { ErrorRecord: { } record } => new ErrorRecord(record, null),
        _ => new ErrorRecord(e, "MxcInvocationFailed", ErrorCategory.NotSpecified, null),
    };

    private static ErrorRecord ToErrorRecord(MxcException e)
    {
        var record = new ErrorRecord(e, e.ErrorId, e.Policy is null ? ErrorCategory.InvalidOperation : ErrorCategory.SecurityError, e.Policy);
        if (e.Field is { } field && !e.Message.Contains(field, StringComparison.Ordinal)) record.ErrorDetails = new ErrorDetails($"{e.Message} (policy field: {field})");
        return record;
    }

    internal static void ThrowIfStopping(PSCmdlet cmdlet)
    {
        if (cmdlet.Stopping) throw new PipelineStoppedException();
    }

    public void Dispose()
    {
        if (_invocation is null) return;
        if (!_completed) _invocation.Stop();
        _completed = true;
        _invocation.Dispose();
    }
}
