using System.Management.Automation;

namespace Microsoft.PowerShell.Mxc;

/// <summary>
/// A refusal raised where no cmdlet can report it. It carries its ErrorId in its record. A script that calls a method
/// which throws it gets that ID only by throwing the record itself (MxcRedirectedProgram.Refusal).
/// </summary>
internal sealed class MxcRefusalException : InvalidOperationException, IContainsErrorRecord
{
    private ErrorRecord? _record;

    public MxcRefusalException(string errorId, string message, Exception? inner = null) : base(message, inner) => ErrorId = errorId;

    public string ErrorId { get; }
    public ErrorRecord ErrorRecord => _record ??= new ErrorRecord(this, ErrorId, ErrorCategory.InvalidOperation, null);

    /// <summary>For messages about what this PowerShell cannot do.</summary>
    public static string PowerShellVersion => typeof(PSObject).Assembly.GetName().Version?.ToString(3) ?? "(unknown version)";
}
