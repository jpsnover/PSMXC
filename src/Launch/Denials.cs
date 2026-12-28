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
    public static MxcDenialCapture Create(Policy policy, Action<string> warn, List<MxcDenial>? target = null)
    {
        var service = MxcLaunchCmdlet.PolicyService;
        var refused = new List<string>();
        Exception? cause = null;
        var writable = false;
        foreach (var root in new[] { System.Environment.GetFolderPath(System.Environment.SpecialFolder.LocalApplicationData), Path.GetTempPath() })
        {
            if (string.IsNullOrEmpty(root)) continue;
            var directory = Path.Combine(root, "PowerShell", "MxcDenials", Guid.NewGuid().ToString("n"));
            if (service.IsPathGranted(policy, Path.Combine(directory, "denials.json"), write: true))
            {
                writable = true;
                refused.Add($"the policy lets the container write to '{directory}'");
                continue;
            }
            try { Directory.CreateDirectory(directory); }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException)
            {
                cause = e;
                refused.Add($"'{directory}' could not be made ({e.Message})");
                warn($"The denial report cannot go to '{directory}', so another folder is tried: {e.Message}");
                continue;
            }
            return new MxcDenialCapture(directory, target ?? new List<MxcDenial>());
        }
        var places = string.Join("; ", refused);
        if (!writable)
            throw new MxcException("MxcDenialPathUnusable",
                $"Nothing was started: no folder could be made for the denial report of policy '{policy}': {places}. " +
                "Make room in, or allow yourself to write, your local application data or temporary folder.", null, policy, cause);
        throw new MxcException("MxcDenialPathWritable",
            $"Nothing was started: denials cannot be recorded safely for policy '{policy}': {places}. " +
            "Take away the write grant over one of those folders (filesystem.readwritePaths).",
            "filesystem.readwritePaths", policy, cause);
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
            catch (Exception e) when (e is IOException or UnauthorizedAccessException)
            {
                // The denials are read, or their failure is kept, by now. What is left behind is only an unused report.
            }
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
                $"Nothing was started: -MxcDenialVariable cannot be used with containment '{policy.Containment}' of policy '{policy}', " +
                "because MXC records denials only for Windows process containers. Remove -MxcDenialVariable, or on Windows use a " +
                "policy whose containment is 'process'.", "containment", policy), policy);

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
        try { capture = MxcDenialCapture.Create(policy, WriteWarning, existing); }
        catch (MxcException e) { Fail(e, policy); }
        SessionState.PSVariable.Set(name, capture!.Denials);
        return capture;
    }
}
