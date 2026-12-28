using System.Collections;
using System.Management.Automation;
using Policy = Microsoft.PowerShell.Mxc.MxcPolicy;

namespace Microsoft.PowerShell.Mxc;

/// <summary>A resolved policy with the working directory and filtered environment for one launch.</summary>
internal sealed record MxcLaunchPlan(Policy Policy, string Hash, string WorkingDirectory, IReadOnlyDictionary<string, string> Environment)
{
    public MxcLaunchRequest Request(string commandLine) =>
        new(Policy, new MxcProcessSpec(commandLine, WorkingDirectory, Environment));
}

/// <summary>What every launch cmdlet shares: the rules common to all of them in the spec.</summary>
public abstract class MxcLaunchCmdlet : PSCmdlet
{
    /// <summary>Contained working directory; the current file-system location when omitted.</summary>
    [Parameter]
    [ValidateNotNullOrEmpty]
    public string? WorkingDirectory { get; set; }

    /// <summary>Variables to add or override (a null value removes one). The policy's filter still applies.</summary>
    [Parameter]
    public IDictionary? Environment { get; set; }

    [Parameter]
    public SwitchParameter AllowUnenforced { get; set; }

    internal static IMxcPolicyService PolicyService => MxcServices.Get<IMxcPolicyService>();

    private protected static StringComparison PathComparison =>
        OperatingSystem.IsWindows() ? StringComparison.OrdinalIgnoreCase : StringComparison.Ordinal;

    private protected void Fail(string errorId, string message, ErrorCategory category, object? target, Exception? inner = null)
    {
        var exception = new InvalidOperationException(message, inner);
        ThrowTerminatingError(new ErrorRecord(exception, errorId, category, target));
    }

    private protected void Fail(MxcException exception, Policy? policy) => ThrowTerminatingError(ToErrorRecord(exception, policy));

    internal static ErrorRecord ToErrorRecord(MxcException exception, Policy? policy)
    {
        var record = new ErrorRecord(exception, exception.ErrorId, ErrorCategory.SecurityError, (object?)exception.Policy ?? policy);
        if (exception.Field is { } field && !exception.Message.Contains(field, StringComparison.Ordinal))
            record.ErrorDetails = new ErrorDetails($"{exception.Message} (policy field: {field})");
        return record;
    }

    /// <summary>Resolves the policy, then checks the working directory and filters the environment against it.</summary>
    private protected MxcLaunchPlan Prepare(object policyArgument)
    {
        Policy? policy = null;
        try
        {
            var input = policyArgument is PSObject wrapped && wrapped.BaseObject is not PSCustomObject ? wrapped.BaseObject : policyArgument;
            policy = PolicyService.Resolve(input, SessionState);
            var directory = ResolveWorkingDirectory(policy);
            return new MxcLaunchPlan(policy, PolicyService.GetHash(policy), directory, BuildEnvironment(policy));
        }
        catch (MxcException e)
        {
            Fail(e, policy);
            throw; // Unreachable: Fail throws.
        }
    }

    private string ResolveWorkingDirectory(Policy policy)
    {
        string path;
        if (WorkingDirectory is null)
        {
            var location = SessionState.Path.CurrentLocation;
            if (location.Provider.ImplementingType != typeof(Microsoft.PowerShell.Commands.FileSystemProvider))
                Fail("MxcWorkingDirectoryNotFileSystem",
                    $"Nothing was started: the current location '{location.Path}' is not in the file system, so it cannot be the working " +
                    "directory (process.cwd). Pass -WorkingDirectory with a folder the policy grants.",
                    ErrorCategory.InvalidOperation, policy);
            path = location.ProviderPath;
        }
        else
        {
            if (WslcLaunch.Applies(policy) && WslcLaunch.IsContainerPath(WorkingDirectory)) RefuseDirectory(WorkingDirectory, policy);
            path = ResolveFilePath(WorkingDirectory, "WorkingDirectory", policy);
        }
        // Before anything asks about it: a share whose server does not answer would be waited for.
        if (WslcLaunch.Applies(policy) && !WslcLaunch.IsOnDrive(path)) RefuseDirectory(path, policy);
        if (!Directory.Exists(path))
            Fail("MxcWorkingDirectoryNotFound",
                $"Nothing was started: the working directory '{path}' (process.cwd) does not exist. " +
                "Create it, or pass -WorkingDirectory with an existing folder that the policy grants.",
                ErrorCategory.ObjectNotFound, policy);
        if (!PolicyService.IsPathGranted(policy, path, write: false))
            Fail("MxcWorkingDirectoryNotGranted",
                $"Nothing was started: the policy '{policy}' grants no access to the working directory '{path}' " +
                "(filesystem.readonlyPaths, readwritePaths, deniedPaths). Pass -WorkingDirectory with a granted path, " +
                "or add the location to the policy with Add-MxcFileRule -ReadOnly or -ReadWrite." +
                (WslcLaunch.Applies(policy) ? $" A {WslcLaunch.Name(policy)} has only the granted folders, under /mnt/<drive>." : ""),
                ErrorCategory.SecurityError, policy);
        return path;
    }

    private void RefuseDirectory(string path, Policy policy) => Fail(new MxcException("MxcWorkingDirectoryNotOnDrive",
        $"Nothing was started: '{path}' cannot be the working directory (process.cwd) of a {WslcLaunch.Name(policy)}. Give a folder on a drive of this computer " +
        "that the policy grants, such as C:\\work; the container sees it under /mnt/<drive>.", "process.cwd", policy), policy);

    /// <summary>A full file-system path for a PowerShell path, which need not exist.</summary>
    private protected string ResolveFilePath(string path, string parameterName, Policy policy)
    {
        var full = SessionState.Path.GetUnresolvedProviderPathFromPSPath(path, out ProviderInfo provider, out _);
        if (provider.ImplementingType != typeof(Microsoft.PowerShell.Commands.FileSystemProvider))
            Fail("MxcNotAFileSystemPath",
                $"Nothing was started: -{parameterName} '{path}' is a path of the {provider.Name} provider, not of the file system. " +
                "Give a file-system path.", ErrorCategory.InvalidArgument, policy);
        return Path.GetFullPath(full);
    }

    private IReadOnlyDictionary<string, string> BuildEnvironment(Policy policy)
    {
        var comparer = OperatingSystem.IsWindows() ? StringComparer.OrdinalIgnoreCase : StringComparer.Ordinal;
        var environment = new Dictionary<string, string>(comparer);
        foreach (DictionaryEntry entry in System.Environment.GetEnvironmentVariables())
        {
            var name = (string)entry.Key;
            if (name.Length > 0 && name[0] != '=') environment[name] = (string?)entry.Value ?? "";
        }

        var requested = new List<string>();
        if (Environment is not null)
        {
            foreach (DictionaryEntry entry in Environment)
            {
                var name = LanguagePrimitives.ConvertTo<string>(entry.Key);
                if (string.IsNullOrEmpty(name) || name.Contains('=') || name.Contains('\0'))
                    Fail("MxcInvalidEnvironmentName",
                        $"Nothing was started: '{name}' is not an environment variable name (process.env), which is not empty and has no " +
                        "'=' or null character. Correct that key of -Environment.", ErrorCategory.InvalidArgument, policy);
                var value = entry.Value is PSObject wrapped ? wrapped.BaseObject : entry.Value;
                if (value is null) { environment.Remove(name!); continue; }
                var text = LanguagePrimitives.ConvertTo<string>(value);
                if (text.Contains('\0'))
                    Fail("MxcInvalidEnvironmentValue",
                        $"Nothing was started: the value of environment variable '{name}' contains a null character (process.env). " +
                        "Remove it from that value of -Environment.", ErrorCategory.InvalidArgument, policy);
                environment[name!] = text;
                requested.Add(name!);
            }
        }

        var filtered = PolicyService.FilterEnvironment(policy, environment);
        foreach (var name in requested.Where(n => !filtered.Keys.Contains(n, comparer)))
            WriteWarning($"Environment variable '{name}' was not passed to the contained program: the environment filter of policy " +
                $"'{policy}' removes it (environment.allow, environment.deny). If the program needs it, change the filter with " +
                "Set-MxcEnvironmentRule.");
        return filtered;
    }

    /// <summary>
    /// The host path of a native executable. A bare "pwsh" is the pwsh MXC can contain. For a backend with its own
    /// file system (a Linux container on Windows) the name is left for the container to find, "pwsh" included.
    /// </summary>
    private protected string ResolveExecutable(string filePath, Policy policy)
    {
        if (WslcLaunch.Applies(policy) && WslcLaunch.IsHostPath(filePath))
            Fail(new MxcException("MxcCommandNotInContainer",
                $"Nothing was started: '{filePath}' is a path of this computer, and a {WslcLaunch.Name(policy)} runs the programs of its Linux image (process.commandLine). " +
                "Name the program, or give its path in the container; a granted folder is there under /mnt/<drive>.",
                "process.commandLine", policy), policy);
        if (WslcLaunch.Applies(policy)) return filePath;
        var bare = filePath.IndexOfAny(new[] { '/', '\\' }) < 0;
        if (bare && (filePath.Equals("pwsh", PathComparison) || (OperatingSystem.IsWindows() && filePath.Equals("pwsh.exe", PathComparison))))
            return ContainedPwsh(policy);
        if (OperatingSystem.IsWindows() && ContainedCommandLine.UsesShell(policy)) return filePath;

        string? found = null;
        string? full = null;
        if (bare && !WildcardPattern.ContainsWildcardCharacters(filePath))
        {
            // The lookup handler must not put a contained run in the place of what is looked for here.
            using var _ = MxcCommandLookup.Suppress();
            found = (InvokeCommand.GetCommand(filePath, CommandTypes.Application) as ApplicationInfo)?.Path;
        }
        else if (!bare)
        {
            full = ResolveFilePath(filePath, "FilePath", policy);
            if (File.Exists(full) && IsExecutable(full)) found = full;
        }
        if (found is null)
        {
            var (problem, next) =
                full is not null && File.Exists(full) ? ($"'{full}' has no execute permission", $"Allow it to run: chmod +x '{full}'.")
                : full is not null ? ($"there is no file '{full}'", "Correct the path.")
                : (bare && WildcardPattern.ContainsWildcardCharacters(filePath) ? "a name with wildcard characters is not looked up"
                    : "no program of that name is on the PATH",
                   "Give the name as Get-Command -CommandType Application finds it, or the program's full path.");
            Fail("MxcCommandNotFound", $"Nothing was started: '{filePath}' (process.commandLine) is not an executable file that can be found: " +
                $"{problem}. {next}", ErrorCategory.ObjectNotFound, policy);
        }
        if (Path.GetFileNameWithoutExtension(found!).Equals("pwsh", PathComparison)) RequireUiForPwsh(policy);
        return found!;
    }

    // Linux reports a missing or non-executable program only as exit code 127 or 126, so both are checked first.
    private static bool IsExecutable(string path) =>
        OperatingSystem.IsWindows() ||
        (File.GetUnixFileMode(path) & (UnixFileMode.UserExecute | UnixFileMode.GroupExecute | UnixFileMode.OtherExecute)) != 0;

    /// <summary>pwsh cannot start without UI access where MXC enforces it (design D2); never loosen the policy.</summary>
    private void RequireUiForPwsh(Policy policy)
    {
        var enforced = OperatingSystem.IsMacOS() || (OperatingSystem.IsWindows() && !ContainedCommandLine.UsesShell(policy));
        if (policy.UiDisable && enforced)
            Fail(new MxcException("MxcUiDisabledBlocksPwsh",
                $"pwsh was not started: it cannot start under policy '{policy}' because ui.disable is true. " +
                "Allow UI (Set-MxcUiRule -AllowUi, or New-MxcPolicy -ForPowerShell).",
                "ui.disable", policy), policy);
    }

    private protected string ContainedPwsh(Policy policy)
    {
        RequireUiForPwsh(policy);
        if (WslcLaunch.Applies(policy)) return "pwsh"; // The image's own.
        try { return MxcServices.Get<IMxcLauncher>().ResolveContainedPwsh(); }
        catch (MxcException e)
        {
            Fail(e, policy);
            throw;
        }
    }

    // $? follows the exit code, as for a native command. Writing an error is the public way to make it false, and one
    // written while the preference is Ignore leaves no other trace (design D24). A bound -ErrorAction overrides the
    // preference, so with one the failure is an ordinary error that the action applies to.
    private protected void ReportExitCode(string program, int exitCode, bool alreadyFailed)
    {
        var error = new ErrorRecord(
            new ApplicationException($"Program \"{program}\" ended with non-zero exit code: {exitCode}."),
            "ProgramExitedWithNonZeroCode", ErrorCategory.NotSpecified, program);
        if (MyInvocation.BoundParameters.ContainsKey("ErrorAction") ||
            LanguagePrimitives.IsTrue(GetVariableValue("PSNativeCommandUseErrorActionPreference")))
        {
            WriteError(error);
            return;
        }
        // A lost denial report has made $? false already, and the preference is read only for the first error.
        if (alreadyFailed) return;
        var preference = SessionState.PSVariable.Get("ErrorActionPreference");
        var previous = preference.Value;
        preference.Value = ActionPreference.Ignore;
        try { WriteError(error); }
        finally { preference.Value = previous; }
    }

    /// <summary>What every request says for the launcher's audit record. The launcher calls AuditFailed on this thread.</summary>
    private protected MxcLaunchRequest Audited(MxcLaunchRequest request, string kind, string executable) =>
        request with { Kind = kind, Executable = executable, AllowUnenforced = AllowUnenforced, AuditFailed = WriteVerbose };

    /// <summary>Starts through the launcher only; there is no uncontained path.</summary>
    private protected IMxcProcess Launch(string kind, MxcLaunchPlan plan, MxcLaunchRequest request, string executable)
    {
        IMxcProcess? process = null;
        try
        {
            process = MxcServices.Get<IMxcLauncher>().Start(Audited(request, kind, executable));
        }
        catch (MxcException e) { Fail(e, plan.Policy); }
        catch (Exception e) when (e is not PipelineStoppedException)
        {
            Fail("MxcLaunchFailed",
                $"'{executable}' could not be started contained (policy '{plan.Policy}'): {e.Message} " +
                "Run Get-MxcBackend -All to see whether the policy's containment is available here.",
                ErrorCategory.OpenError, plan.Policy, e);
        }
        return process!;
    }
}
