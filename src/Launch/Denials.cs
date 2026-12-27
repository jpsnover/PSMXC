using System.Management.Automation;
using Policy = Microsoft.PowerShell.Mxc.MxcPolicy;

namespace Microsoft.PowerShell.Mxc;

/// <summary>Where one run records its denials, and the list they are delivered into.</summary>
internal sealed class MxcDenialCapture
{
    private readonly string _directory;
    private int _collected;

    private MxcDenialCapture(string directory, List<MxcDenial> denials)
    {
        _directory = directory;
        Denials = denials;
    }

    public List<MxcDenial> Denials { get; }
    public string FilePath => Path.Combine(_directory, "denials.json");

    /// <summary>MXC records denials for Windows process containers only.</summary>
    public static bool IsAvailable(Policy policy) =>
        OperatingSystem.IsWindows() && policy.Containment is "process" or "processcontainer";

    /// <summary>
    /// The file goes where the policy gives the container no write access, so contained code cannot forge records
    /// that would later be turned into grants.
    /// </summary>
    public static MxcDenialCapture Create(Policy policy, List<MxcDenial>? target = null)
    {
        var service = MxcLaunchCmdlet.PolicyService;
        foreach (var root in new[] { System.Environment.GetFolderPath(System.Environment.SpecialFolder.LocalApplicationData), Path.GetTempPath() })
        {
            if (string.IsNullOrEmpty(root)) continue;
            var directory = Path.Combine(root, "PowerShell", "MxcDenials", Guid.NewGuid().ToString("n"));
            if (service.IsPathGranted(policy, Path.Combine(directory, "denials.json"), write: true)) continue;
            Directory.CreateDirectory(directory);
            return new MxcDenialCapture(directory, target ?? new List<MxcDenial>());
        }
        throw new MxcException("MxcDenialPathWritable",
            "Denials cannot be recorded safely: the policy lets the container write to every place they could be stored.",
            "filesystem.readwritePaths", policy);
    }

    /// <summary>Why the denials could not be read. An empty list means "none" only while this is null.</summary>
    public MxcException? Failure { get; private set; }

    /// <summary>Call after the process has exited. Safe to call twice.</summary>
    public void Collect(IMxcProcess? process)
    {
        if (Interlocked.Exchange(ref _collected, 1) != 0) return;
        try
        {
            if (process is null) return;
            var found = process.GetDenials();
            lock (Denials) Denials.AddRange(found);
        }
        catch (MxcException e) { Failure = e; }
        finally
        {
            try { Directory.Delete(_directory, recursive: true); }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
        }
    }
}

/// <summary>A launch cmdlet with -MxcDenialVariable.</summary>
public abstract class MxcDenialVariableCmdlet : MxcLaunchCmdlet
{
    /// <summary>Receives the run's denials, like -ErrorVariable; "+name" appends.</summary>
    [Parameter]
    [ValidateNotNullOrEmpty]
    public string? MxcDenialVariable { get; set; }

    /// <summary>Null when not requested. The variable is set at once and filled when the run ends.</summary>
    private protected MxcDenialCapture? CreateDenialCapture(Policy policy)
    {
        if (MxcDenialVariable is null) return null;
        if (!MxcDenialCapture.IsAvailable(policy))
            Fail(new MxcException("MxcDenialCaptureUnavailable",
                "-MxcDenialVariable is unavailable: MXC records denials only for Windows process containers.", "containment", policy), policy);

        var append = MxcDenialVariable.StartsWith('+');
        var name = append ? MxcDenialVariable[1..] : MxcDenialVariable;
        List<MxcDenial>? existing = null;
        if (append)
        {
            var value = SessionState.PSVariable.GetValue(name);
            if (value is PSObject wrapped) value = wrapped.BaseObject;
            existing = value as List<MxcDenial>;
        }

        MxcDenialCapture? capture = null;
        try { capture = MxcDenialCapture.Create(policy, existing); }
        catch (MxcException e) { Fail(e, policy); }
        SessionState.PSVariable.Set(name, capture!.Denials);
        return capture;
    }
}
