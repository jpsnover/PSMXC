using System.Management.Automation;
using System.Management.Automation.Language;
using System.Text;

namespace Microsoft.PowerShell.Mxc;

/// <summary>
/// Runs a native command contained, behaving like the command itself: pipeline input goes to its standard input,
/// output lines come down the pipeline, error lines go to the error stream, and $LASTEXITCODE and $? are set.
/// </summary>
[Cmdlet(VerbsLifecycle.Invoke, "MxcNative")]
[OutputType(typeof(string), typeof(byte[]))]
public sealed class InvokeMxcNativeCommand : MxcDenialVariableCmdlet, IDisposable
{
    private const string PolicyVariable = "PSNativeCommandMxcPolicy";

    // A line on standard error is written by a nested command: it reaches this command's error stream, -ErrorVariable
    // and redirections without making $? false, which for a native command only the exit code does.
    private static readonly ScriptBlock s_writeStandardError = ScriptBlock.Create(
        "param($record, $MyInvocation, $action) Microsoft.PowerShell.Utility\\Write-Error -ErrorRecord $record " +
        "-CategoryActivity 'Invoke-MxcNative' -ErrorAction $action");

    // The write has to be one call deeper than the nested pipeline itself, or it still makes this command's $? false.
    private static readonly ScriptBlock s_nested = ScriptBlock.Create("param($do, $a, $b, $c) & $do $a $b $c");

    private readonly NativeOutput _output = new();
    private readonly List<object> _unformatted = new();
    private IMxcProcess? _process;
    private MxcPolicy? _policy;
    private volatile bool _lineTooLong;
    private MxcDenialCapture? _capture;
    private Encoding _inputEncoding = new UTF8Encoding(false);
    private Task? _readers;
    private bool _inputClosed;
    private bool _wroteStandardError;
    private volatile bool _stopping;

    /// <summary>Defaults to $PSNativeCommandMxcPolicy.</summary>
    [Parameter]
    public object? MxcPolicy { get; set; }

    // The "Mxc" prefix keeps native switches such as -f or -c from binding to these by abbreviation.
    [Parameter(Mandatory = true, Position = 0)]
    [ValidateNotNullOrEmpty]
    public string MxcFilePath { get; set; } = "";

    /// <summary>Put "--" before the command to pass switches that PowerShell would otherwise take for itself.</summary>
    [Parameter(Position = 1, ValueFromRemainingArguments = true)]
    [AllowNull]
    [AllowEmptyString]
    [AllowEmptyCollection]
    public object?[]? MxcArgumentList { get; set; }

    [Parameter(ValueFromPipeline = true)]
    [AllowNull]
    [AllowEmptyString]
    public PSObject? InputObject { get; set; }

    /// <summary>For $PSNativeCommandMxcPolicy: the Windows argument string as PowerShell built it for the program.</summary>
    [Parameter(DontShow = true)]
    public string? MxcRawArguments { get; set; }

    /// <summary>Emit standard output as byte arrays instead of lines of text.</summary>
    [Parameter]
    public SwitchParameter AsByteStream { get; set; }

    protected override void BeginProcessing()
    {
        RejectAbbreviatedSwitches();
        var policyArgument = MxcPolicy ?? GetVariableValue(PolicyVariable);
        if (policyArgument is null || policyArgument is string { Length: 0 })
            Fail("MxcPolicyRequired",
                $"'{MxcFilePath}' was not run: no MXC policy was given, and a native command is never run uncontained. " +
                $"Pass -MxcPolicy with a policy or its name, or set ${PolicyVariable}.",
                ErrorCategory.InvalidArgument, null);

        var plan = Prepare(policyArgument!);
        _policy = plan.Policy;
        // Refused before the launch: input that is silently dropped would make the program's answer wrong.
        if (WslcLaunch.TakesNoInput(plan.Policy) && (MyInvocation.ExpectingInput || MyInvocation.BoundParameters.ContainsKey(nameof(InputObject))))
            Fail(WslcLaunch.NoInput(plan.Policy), plan.Policy);
        var executable = ResolveExecutable(MxcFilePath, plan.Policy);
        var arguments = new List<string>();
        Flatten(MxcArgumentList, arguments);
        string commandLine = "";
        try { commandLine = ContainedCommandLine.BuildAsPassed(plan.Policy, executable, arguments, MxcRawArguments); }
        catch (MxcException e) { Fail(e, plan.Policy); }

        var encoding = GetVariableValue("OutputEncoding");
        if (encoding is PSObject wrapped) encoding = wrapped.BaseObject;
        if (encoding is Encoding chosen) _inputEncoding = chosen;

        _capture = CreateDenialCapture(plan.Policy);
        _process = Launch("Native", plan, plan.Request(commandLine) with { DenialsPath = _capture?.FilePath }, executable);
        StartReaders(_process);
        if (!MyInvocation.ExpectingInput && !MyInvocation.BoundParameters.ContainsKey(nameof(InputObject))) CloseInput();
    }

    protected override void ProcessRecord()
    {
        if (MyInvocation.BoundParameters.ContainsKey(nameof(InputObject)) && !_inputClosed) Send(InputObject);
        // Only what is there now: a command that never stops writing must not keep its input waiting.
        for (var count = _output.Count; count > 0 && _output.TryTake(out var item); count--) Emit(item);
        FailIfLineTooLong();
    }

    protected override void EndProcessing()
    {
        FlushUnformatted();
        CloseInput();
        foreach (var item in _output.Remaining()) Emit(item);
        if (_stopping) return;
        _readers!.GetAwaiter().GetResult();
        FailIfLineTooLong();
        var exitCode = 0;
        try { exitCode = _process!.WaitForExitAsync().GetAwaiter().GetResult(); }
        catch (MxcException e) { Fail(e, _policy); }
        foreach (var warning in _process!.Warnings) WriteWarning(MxcTerminalText.Output(warning));
        _capture?.Collect(_process);
        if (_capture?.Failure is { } failure) WriteError(ToErrorRecord(failure, failure.Policy));
        SessionState.PSVariable.Set("global:LASTEXITCODE", exitCode);
        if (exitCode != 0) ReportExitCode(MxcFilePath, exitCode, _capture?.Failure is not null);
    }

    private void FailIfLineTooLong()
    {
        if (_lineTooLong)
            Fail(new MxcException("MxcOutputTooLarge",
                $"The output of '{MxcFilePath}' could not be taken: it wrote a line longer than {NativeOutput.MaxLineLength} characters, " +
                $"so its container was ended (policy '{_policy}'). If the output is binary, pass -AsByteStream; otherwise have the program " +
                "write it to a file in a folder the policy lets it write.",
                null, _policy), _policy!);
    }

    protected override void StopProcessing()
    {
        _stopping = true;
        _process?.Kill();
        _output.Abandon();
        _output.Complete();
    }

    public void Dispose()
    {
        _output.Abandon();
        if (_process is not null)
        {
            // Reached with a running process only when the pipeline was stopped, for example by Select-Object -First.
            if (!_process.HasExited) _process.Kill();
            _capture?.Collect(_process);
            _process.Dispose();
            _process = null;
        }
        else
        {
            _capture?.Collect(null);
        }
    }

    private static void Flatten(IEnumerable<object?>? values, List<string> into)
    {
        foreach (var value in values ?? Array.Empty<object?>())
        {
            var raw = value is PSObject wrapped ? wrapped.BaseObject : value;
            // As for native commands: $null is no argument, and an array is one argument per element.
            if (raw is null) continue;
            if (raw is System.Collections.IList list) Flatten(list.Cast<object?>(), into);
            else into.Add(LanguagePrimitives.ConvertTo<string>(value));
        }
    }

    /// <summary>
    /// PowerShell would silently take "git commit -v" as -Verbose. When the invocation can be read back, an
    /// abbreviation that binds to this cmdlet after the command name is an error instead.
    /// </summary>
    private void RejectAbbreviatedSwitches()
    {
        var line = MyInvocation.Line;
        if (string.IsNullOrEmpty(line)) return;
        var ast = Parser.ParseInput(line, out _, out _);
        var command = ast.Find(a => a is CommandAst c && c.Extent.StartColumnNumber == MyInvocation.OffsetInLine, true) as CommandAst;
        if (command is null) return;

        var parameters = MyInvocation.MyCommand.Parameters;
        var sawCommand = false;
        var skipValue = false;
        foreach (var element in command.CommandElements.Skip(1))
        {
            if (element.Extent.Text == "--") return;
            if (element is CommandParameterAst parameter)
            {
                var name = parameter.ParameterName;
                var full = parameters.ContainsKey(name);
                var bound = full
                    ? new[] { parameters[name] }
                    : parameters.Values.Where(p => p.Aliases.Contains(name, StringComparer.OrdinalIgnoreCase)).ToArray();
                if (bound.Length == 0)
                    bound = parameters.Values.Where(p => p.Name.StartsWith(name, StringComparison.OrdinalIgnoreCase)).ToArray();
                if (sawCommand && !full && bound.Length == 1)
                    Fail("MxcAmbiguousNativeSwitch",
                        $"'{MxcFilePath}' was not run: '-{name}' would be taken as -{bound[0].Name} of Invoke-MxcNative, not as the program's " +
                        $"own. Put -- before the command: Invoke-MxcNative -- {MxcFilePath} -{name}",
                        ErrorCategory.InvalidArgument, name);
                skipValue = bound.Length == 1 && bound[0].ParameterType != typeof(SwitchParameter) && parameter.Argument is null;
                continue;
            }
            if (skipValue) { skipValue = false; continue; }
            sawCommand = true;
        }
    }

    private void StartReaders(IMxcProcess process)
    {
        var encoding = Console.OutputEncoding;
        var bytes = AsByteStream.IsPresent;
        // Threads of their own: they wait whenever the pipeline is slower than the command.
        Task Start(Action read) => Task.Factory.StartNew(read, CancellationToken.None, TaskCreationOptions.LongRunning, TaskScheduler.Default);
        void Lines(Stream? stream, bool isError)
        {
            if (stream is null || _output.ReadLines(stream, isError, encoding)) return;
            _lineTooLong = true;
            process.Kill();
        }
        var standardOutput = Start(() =>
        {
            if (!bytes) Lines(process.StandardOutput, false);
            else if (process.StandardOutput is { } stream) _output.ReadBytes(stream);
        });
        var standardError = Start(() => Lines(process.StandardError, true));
        _readers = Task.WhenAll(standardOutput, standardError);
        _readers.ContinueWith(_ => _output.Complete(), TaskScheduler.Default);
    }

    private void Emit((bool IsError, object Data) item)
    {
        if (!item.IsError) { WriteObject(item.Data, enumerateCollection: false); return; }
        var line = (string)item.Data;
        var record = new ErrorRecord(new System.Management.Automation.RemoteException(line),
            _wroteStandardError ? "NativeCommandErrorMessage" : "NativeCommandError", ErrorCategory.NotSpecified, line);
        _wroteStandardError = true;
        WriteStandardError(record);
    }

    // Standard error of a native command does not terminate under $ErrorActionPreference = 'Stop'.
    private void WriteStandardError(ErrorRecord record)
    {
        var action = MyInvocation.BoundParameters.TryGetValue("ErrorAction", out var bound) ? bound : ActionPreference.Continue;
        using var pipeline = s_nested.GetSteppablePipeline(CommandOrigin.Internal,
            new object[] { s_writeStandardError, record, MyInvocation, action });
        pipeline.Begin(this);
        pipeline.Process();
        pipeline.End();
    }

    private void Send(PSObject? value)
    {
        var raw = value?.BaseObject;
        if (raw is byte[] or byte)
        {
            FlushUnformatted();
            Write(raw as byte[] ?? new[] { (byte)raw });
        }
        else if (raw is null or string || raw.GetType().IsPrimitive || raw is decimal)
        {
            FlushUnformatted();
            WriteLine(value is null ? "" : LanguagePrimitives.ConvertTo<string>(value));
        }
        else
        {
            _unformatted.Add(value!);
        }
    }

    // Objects are formatted the way PowerShell formats them for a native command.
    private void FlushUnformatted()
    {
        if (_unformatted.Count == 0) return;
        var lines = InvokeCommand.InvokeScript(false, ScriptBlock.Create("$args[0] | Microsoft.PowerShell.Utility\\Out-String -Stream"),
            null, new object[] { _unformatted.ToArray() });
        _unformatted.Clear();
        foreach (var line in lines) WriteLine((string)line.BaseObject);
    }

    private void WriteLine(string line) => Write(_inputEncoding.GetBytes(line + System.Environment.NewLine));

    private void Write(byte[] data)
    {
        if (_inputClosed || _process?.StandardInput is not { } input) return;
        // Off the pipeline thread: a command whose output is not taken stops reading its input, so output is taken
        // while this waits.
        var write = Task.Run(() =>
        {
            input.Write(data);
            input.Flush();
        });
        while (!write.IsCompleted)
        {
            if (_output.TryTake(out var item)) Emit(item);
            else ((IAsyncResult)write).AsyncWaitHandle.WaitOne(10);
        }
        try { write.GetAwaiter().GetResult(); }
        catch (Exception e) when (e is IOException or ObjectDisposedException) { _inputClosed = true; } // The command stopped reading.
    }

    private void CloseInput()
    {
        if (_process?.StandardInput is not { } input) return;
        _inputClosed = true;
        try { input.Dispose(); }
        catch (IOException) { /* The command has ended and the pipe is broken: nobody is left to tell that the input is over. */ }
    }
}
