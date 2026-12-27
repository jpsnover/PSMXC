using System.Management.Automation;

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

    internal void Fail(string errorId, string message, string? field = null, object? target = null) =>
        Fail(new MxcException(errorId, field is null ? message : $"{field}: {message}", field, target as MxcPolicy), target);

    /// <summary>Runs <paramref name="action"/>, reporting a refusal as a terminating error.</summary>
    internal T Guard<T>(Func<T> action, object? target = null)
    {
        try { return action(); }
        catch (MxcException e) { Fail(e, target); }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            ThrowTerminatingError(new ErrorRecord(e, "MxcPolicyIO", ErrorCategory.WriteError, target));
        }
        return default!;
    }

    internal void Guard(Action action, object? target = null) => Guard(() => { action(); return true; }, target);

    /// <summary>A fully qualified file system path for a relative, '~' or provider path.</summary>
    internal string FileSystemPath(string path, string field)
    {
        var full = "";
        try
        {
            full = SessionState.Path.GetUnresolvedProviderPathFromPSPath(path, out var provider, out _);
            if (provider.Name != "FileSystem") Fail("MxcInvalidPolicy", $"'{path}' is not a file system path", field, path);
        }
        catch (Exception e) when (e is System.Management.Automation.DriveNotFoundException or ProviderNotFoundException or NotSupportedException)
        {
            Fail("MxcInvalidPolicy", $"'{path}': {e.Message}", field, path);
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
        if (problem is not null) Fail("MxcInvalidPolicy", $"'{path}' {problem}", field, policy);
        return normalized;
    }

    internal static void AddDistinct(List<string> list, string path)
    {
        if (!list.Contains(path, PathRules.Comparer)) list.Add(path);
    }
}
