using System.Management.Automation;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace Microsoft.PowerShell.Mxc;

/// <summary>Turns <see cref="MxcException"/> into error records with a stable ErrorId.</summary>
public abstract class MxcPolicyCmdlet : PSCmdlet
{
    internal static IMxcPolicyService Service => MxcServices.Get<IMxcPolicyService>();

    internal MxcPolicy ResolvePolicy(object policy, Action<string>? warn = null) => Service is MxcPolicyService own
        ? own.Resolve(policy, SessionState, warn ?? WriteWarning)
        : Service.Resolve(policy, SessionState);

    internal static ErrorRecord ToError(MxcException e, object? target)
    {
        var category = e.ErrorId switch
        {
            "MxcPolicyNotFound" or "MxcModuleNotFound" => ErrorCategory.ObjectNotFound,
            "MxcPolicyExists" => ErrorCategory.ResourceExists,
            "MxcServiceMissing" => ErrorCategory.NotInstalled,
            _ => ErrorCategory.InvalidArgument,
        };
        return new ErrorRecord(e, e.ErrorId, category, e.Policy ?? target);
    }

    internal void Fail(MxcException e, object? target = null) => ThrowTerminatingError(ToError(e, target));

    /// <summary>Stops with what this command could not do, what is wrong, and what to do about it.</summary>
    internal void Fail(string errorId, string problem, string next, string? field = null, object? target = null, Exception? inner = null) =>
        Fail(Error(errorId, problem, next, field, target, inner), target);

    internal MxcException Error(string errorId, string problem, string next, string? field = null, object? target = null, Exception? inner = null) =>
        new(errorId, $"{MyInvocation.MyCommand.Name} failed: {(field is null ? "" : field + ": ")}{problem.TrimEnd('.')}. {next}", field, target as MxcPolicy, inner);

    private ErrorRecord FileError(Exception e, object? target) => new(
        new MxcException("MxcPolicyIO",
            $"{MyInvocation.MyCommand.Name} failed: {e.Message} Check that the folder of that file exists and that your account may write there; the machine policy store needs an elevated shell.",
            policy: target as MxcPolicy, inner: e),
        "MxcPolicyIO", ErrorCategory.WriteError, target);

    /// <summary>Runs <paramref name="action"/>, reporting a refusal as a terminating error.</summary>
    internal T Guard<T>(Func<T> action, object? target = null)
    {
        try { return action(); }
        catch (MxcException e) { Fail(e, target); }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            ThrowTerminatingError(FileError(e, target));
        }
        return default!;
    }

    internal void Guard(Action action, object? target = null) => Guard(() => { action(); return true; }, target);

    private readonly List<string> _failed = new();
    private int _items;

    /// <summary>One item of several: a failure is written, and the others are still done.</summary>
    internal void Attempt(string name, Action action)
    {
        _items++;
        try { action(); }
        catch (MxcException e) { Failed(name, ToError(e, name)); }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { Failed(name, FileError(e, name)); }
    }

    internal void Failed(string name, ErrorRecord error)
    {
        _failed.Add(name);
        WriteError(error);
    }

    protected override void EndProcessing()
    {
        if (_failed.Count > 0 && _items > 1)
            WriteWarning($"{MyInvocation.MyCommand.Name} failed for {_failed.Count} of {_items}: '{string.Join("', '", _failed)}'. The errors above say why for each.");
    }

    private const string OnDrive = "Give a path on a drive of this machine.";

    /// <summary>A fully qualified file system path for a relative, '~' or provider path.</summary>
    internal string FileSystemPath(string path, string field)
    {
        var full = "";
        try
        {
            full = SessionState.Path.GetUnresolvedProviderPathFromPSPath(path, out var provider, out _);
            if (provider.Name != "FileSystem") Fail("MxcInvalidPolicy", $"'{path}' is not a file system path", OnDrive, field, path);
        }
        catch (Exception e) when (e is System.Management.Automation.DriveNotFoundException or ProviderNotFoundException or NotSupportedException)
        {
            Fail("MxcInvalidPolicy", $"'{path}': {e.Message}", OnDrive, field, path, e);
        }
        return full;
    }

    /// <summary>A path that may go into a policy. A volume root is refused, with a warning saying why.</summary>
    internal string PolicyPath(string path, string field, MxcPolicy policy) =>
        CheckedPath(FileSystemPath(path, field), path, field, policy);

    /// <summary>The same checks for a full file system path that needs no PowerShell path resolution.</summary>
    internal string CheckedPath(string full, string path, string field, MxcPolicy policy)
    {
        var problem = PathRules.Problem(full, out var normalized);
        if (problem is not null && PathRules.Problem(full, out var any, allowRoot: true) is null
            && (PathRules.IsRoot(any) || PathRules.Physical(any) is { } target && PathRules.IsRoot(target)))
            WriteWarning($"'{path}' is a volume root. A grant on a volume root does not cascade in a process container, so it is refused.");
        problem ??= PathRules.ShareProblem(normalized);
        if (problem is not null) Fail("MxcInvalidPolicy", $"'{path}' {problem}", "Give the full path of one file or folder on a drive of this machine.", field, policy);
        return normalized;
    }

    /// <summary>A section of the policy that a command is about to change.</summary>
    internal JsonObject Section(MxcPolicy policy, string name)
    {
        if (!policy.ExtensionJson.TryGetValue(name, out var json)) return new JsonObject();
        var next = $"Correct or remove the {name} section of the policy file.";
        JsonNode? node = null;
        try { node = JsonNode.Parse(json); }
        catch (JsonException e) { Fail("MxcInvalidPolicy", $"is not valid JSON: {e.Message}", next, name, policy, e); }
        if (node is not JsonObject) Fail("MxcInvalidPolicy", "is not a JSON object", next, name, policy);
        return (JsonObject)node!;
    }

    internal static void AddDistinct(List<string> list, string path)
    {
        if (!list.Contains(path, PathRules.Comparer)) list.Add(path);
    }
}
