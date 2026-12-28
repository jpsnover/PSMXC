using System.Collections;
using System.Management.Automation;

namespace Microsoft.PowerShell.Mxc.Runtime;

/// <summary>Builds the launch of a session's contained server, and refuses a policy the server cannot start under.</summary>
internal static class ServerLaunch
{
    internal const string AssemblyName = "Microsoft.PowerShell.Mxc.Container.dll";

    /// <summary>Holds the server's assembly and nothing else, so granting it exposes nothing else (docs/design.md D20).</summary>
    internal static string Folder { get; } = Path.Combine(Path.GetDirectoryName(typeof(ServerLaunch).Assembly.Location)!, "container");

    /// <summary>The server's assembly, as the container names it.</summary>
    internal static string Assembly(MxcPolicy policy)
    {
        var path = Path.Combine(Folder, AssemblyName);
        return WslcPaths.Applies(policy) ? WslcPaths.ToContainer(policy, path) : path;
    }

    internal static MxcLaunchRequest Request(MxcPolicy policy, bool allowUnenforced, string kind)
    {
        var policies = MxcServices.Get<IMxcPolicyService>();
        // A WSL container runs the pwsh of its image.
        var image = WslcPaths.Applies(policy);
        var pwsh = image ? "pwsh" : MxcServices.Get<IMxcLauncher>().ResolveContainedPwsh();
        // A grant is on the real folder, so the launch must name it too.
        if (!image) pwsh = File.ResolveLinkTarget(pwsh, returnFinalTarget: true)?.FullName ?? pwsh;
        Require(policies, policy, Folder, "MxcServerNotGranted", "the folder of the module's contained server");
        var home = Path.GetDirectoryName(pwsh)!;
        var readableAnyway = image || (OperatingSystem.IsLinux() && home.StartsWith("/usr/", StringComparison.Ordinal));
        if (!readableAnyway) Require(policies, policy, home, "MxcPwshNotGranted", "the folder of the PowerShell to run in the container");

        var environment = new Dictionary<string, string>(OperatingSystem.IsWindows() ? StringComparer.OrdinalIgnoreCase : StringComparer.Ordinal);
        foreach (DictionaryEntry e in Environment.GetEnvironmentVariables()) environment[(string)e.Key] = (string?)e.Value ?? "";
        environment = new Dictionary<string, string>(policies.FilterEnvironment(policy, environment), environment.Comparer)
        {
            ["POWERSHELL_TELEMETRY_OPTOUT"] = "1",
            ["POWERSHELL_UPDATECHECK"] = "Off",
        };
        if (HostExecutionPolicy.Applies(policy)) environment[HostExecutionPolicy.Variable] = HostExecutionPolicy.Current();
        // The server folder is granted by every usable policy, so it is a working directory that always works.
        return new MxcLaunchRequest(policy, new MxcProcessSpec(MxcCommandLine.Join(pwsh, new[] { "-NoProfile", "-NoLogo", "-s" }, windows: OperatingSystem.IsWindows() && !image), Folder, environment))
        {
            AllowUnenforced = allowUnenforced, Kind = kind, Executable = pwsh,
        };
    }

    private static void Require(IMxcPolicyService policies, MxcPolicy policy, string folder, string errorId, string what)
    {
        if (policies.IsPathGranted(policy, folder, write: false)) return;
        throw new MxcException(errorId,
            $"The contained PowerShell was not started: MXC policy '{policy}' does not grant read access to '{folder}' (filesystem.readonlyPaths), {what}. " +
            "Create the policy with New-MxcPolicy -ForPowerShell, or add the folder with Add-MxcFileRule.", "filesystem.readonlyPaths", policy);
    }
}
