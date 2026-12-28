using System.Management.Automation.Runspaces;

namespace Microsoft.PowerShell.Mxc.Runtime;

/// <summary>
/// Gives a contained server the execution policy that is in effect here. A container cannot read every place it can come
/// from, such as the user's own powershell.config.json, and would fall back to another. Only Windows has execution policies.
/// </summary>
internal static class HostExecutionPolicy
{
    /// <summary>A WSL container is a Linux one.</summary>
    internal static bool Applies(MxcPolicy policy) => OperatingSystem.IsWindows() && !WslcPaths.Applies(policy);

    /// <summary>The engine's own variable for the process scope. In the container only Group Policy comes before it.</summary>
    internal const string Variable = "PSExecutionPolicyPreference";

    /// <summary>What Get-ExecutionPolicy says. It runs in a runspace of its own, because the caller may be on a thread without one.</summary>
    internal static string Current()
    {
        var state = InitialSessionState.Create();
        var command = Type.GetType("Microsoft.PowerShell.Commands.GetExecutionPolicyCommand, Microsoft.PowerShell.Security", throwOnError: true)!;
        state.Commands.Add(new SessionStateCmdletEntry("Get-ExecutionPolicy", command, null));
        using var runspace = RunspaceFactory.CreateRunspace(state);
        runspace.Open();
        using var shell = System.Management.Automation.PowerShell.Create();
        shell.Runspace = runspace;
        return shell.AddCommand("Get-ExecutionPolicy").Invoke()[0].ToString();
    }

    /// <summary>The same launch with the policy, unless its environment names one already.</summary>
    internal static MxcLaunchRequest Fill(MxcLaunchRequest request)
    {
        var environment = request.Process.Environment;
        if (!Applies(request.Policy) || environment.Keys.Contains(Variable, StringComparer.OrdinalIgnoreCase)) return request;
        var filled = new Dictionary<string, string>(environment, StringComparer.OrdinalIgnoreCase) { [Variable] = Current() };
        return request with { Process = request.Process with { Environment = filled } };
    }
}
