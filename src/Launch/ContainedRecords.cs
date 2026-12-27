using System.Collections;
using System.Globalization;
using System.Management.Automation;
using System.Management.Automation.Runspaces;
using System.Reflection;

namespace Microsoft.PowerShell.Mxc;

/// <summary>
/// The source and tag with which the host says what it applied to the user's session. No record from a container may
/// carry them. HostCalls.Contained in Runtime does the same for records that arrive as host calls.
/// </summary>
internal static class ContainedRecord
{
    private const string OwnSource = "Microsoft.PowerShell.Mxc", BackflowTag = "MxcStateBackflow";

    // As PowerShell's -eq and -contains compare, which skip characters that are not shown: what they take for ours is refused.
    private static bool Same(string? a, string b) => string.Compare(a, b, CultureInfo.InvariantCulture, CompareOptions.IgnoreCase) == 0;

    /// <summary>Changes the record itself. Its data and its other tags stay.</summary>
    public static void RemoveHostClaims(InformationRecord record)
    {
        record.Tags.RemoveAll(static tag => Same(tag, BackflowTag));
        if (Same(MxcTerminalText.Output(record.Source), OwnSource)) record.Source = "";
    }

    /// <summary>
    /// Checks each record on stream 6 of the command of a steppable pipeline that <paramref name="cmdlet"/> has begun,
    /// and writes it from the cmdlet, where it is redirected or shown as before. A second command after the first
    /// cannot do this: a redirection of the cmdlet's own stream 6 replaces the merge into it, and -ErrorVariable and
    /// -WarningVariable then miss what the first command writes. There is no public way to do it; false when
    /// PowerShell has changed.
    /// </summary>
    public static bool TryCheckInformation(SteppablePipeline pipeline, PSCmdlet cmdlet)
    {
        const BindingFlags Any = BindingFlags.Instance | BindingFlags.Public | BindingFlags.NonPublic;
        var processor = pipeline.GetType().GetField("_pipeline", Any)?.GetValue(pipeline);
        if (processor?.GetType().GetProperty("Commands", Any)?.GetValue(processor) is not IList { Count: 1 } commands) return false;
        var command = commands[0]!;
        var runtime = command.GetType().GetProperty("CommandRuntime", Any)?.GetValue(command);
        var information = runtime?.GetType().GetProperty("InformationOutputPipe", Any);
        var own = cmdlet.CommandRuntime;
        var output = own.GetType().GetProperty("OutputPipe", Any);
        if (information is not { CanWrite: true } || output is not { CanWrite: true }) return false;
        var type = information.PropertyType;
        var pipe = type.GetConstructor(Any, Type.EmptyTypes)?.Invoke(null);
        var unused = type.GetConstructor(Any, Type.EmptyTypes)?.Invoke(null);
        var writer = type.GetProperty("ExternalWriter", Any);
        // The command has asked already when the preference is Inquire, so this write must not ask again.
        var write = own.GetType().GetMethod("WriteInformation", Any, new[] { typeof(InformationRecord), typeof(bool) })
            ?.CreateDelegate<Action<InformationRecord, bool>>(own);
        if (pipe is null || writer is not { CanWrite: true } || write is null) return false;

        // The command puts the record in an -InformationVariable itself. A cmdlet collects it through its output pipe,
        // so it has another one while it writes, or the variable would get each record twice.
        writer.SetValue(pipe, new CheckingWriter(record =>
        {
            var previous = output.GetValue(own);
            output.SetValue(own, unused);
            try { write(record, true); }
            finally { output.SetValue(own, previous); }
        }));
        information.SetValue(runtime, pipe);
        return true;
    }

    // PowerShell calls this on the pipeline's thread, inside the command's own WriteInformation. The record is changed
    // where it is, so what else holds it, such as an -InformationVariable, has the checked one too.
    private sealed class CheckingWriter(Action<InformationRecord> write) : PipelineWriter
    {
        private readonly ManualResetEvent _ready = new(true);

        public override bool IsOpen => true;
        public override int Count => 0;
        public override int MaxCapacity => int.MaxValue;
        public override WaitHandle WaitHandle => _ready;
        public override void Close() { }
        public override void Flush() { }

        public override int Write(object obj)
        {
            if (PSObject.AsPSObject(obj).BaseObject is not InformationRecord record) return 0;
            RemoveHostClaims(record);
            write(record);
            return 1;
        }

        public override int Write(object obj, bool enumerateCollection) => Write(obj);
    }
}

/// <summary>
/// Stands after the real Invoke-Command, with the information stream merged into its input, so that each record a
/// container sent is checked before it goes on. Everything else passes as it is. It is not exported.
/// </summary>
[Cmdlet("Out", "MxcContainedRecord")]
public sealed class OutMxcContainedRecordCommand : PSCmdlet
{
    [Parameter(ValueFromPipeline = true)]
    [AllowNull]
    public PSObject? InputObject { get; set; }

    protected override void ProcessRecord()
    {
        // Only a record of the stream is a real InformationRecord: what a script outputs arrives deserialized.
        if (InputObject?.BaseObject is InformationRecord record)
        {
            ContainedRecord.RemoveHostClaims(record);
            WriteInformation(record);
        }
        else WriteObject(InputObject);
    }
}
