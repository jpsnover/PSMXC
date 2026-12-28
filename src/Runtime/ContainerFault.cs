namespace Microsoft.PowerShell.Mxc.Runtime;

/// <summary>What to do about a container that cannot be used, in the same words wherever that is found out.</summary>
internal static class ContainerFault
{
    /// <summary>For a server that did not start.</summary>
    internal const string CompareStart = "Run Measure-MxcStartup with this policy and with one from New-MxcPolicy -ForPowerShell: " +
        "if only this one fails, it withholds something that PowerShell needs to start.";

    /// <summary>For a session that is over.</summary>
    internal const string Renew = "To go on, import the module again or create a session with New-MxcSession.";

    /// <summary>The container broke the protocol. Its own server never does, so other code wrote there.</summary>
    internal static MxcException Protocol(string what, MxcPolicy? policy = null, Exception? inner = null) => new("MxcProtocolError",
        $"{what} Code that runs there is broken or hostile: check the modules and commands you ran in it before you use them again.", null, policy, inner);

    internal static MxcException TooLarge(string what) => new("MxcOutputTooLarge",
        $"{what} Select what you need before it leaves the container, or have the command write it to a file in a folder that the policy grants.");

    internal static MxcException NotResponding(MxcPolicy policy, string what) => new("MxcServerNotResponding",
        $"The contained PowerShell server for MXC policy '{policy}' {what} within {MxcRemotingService.OpenTimeout.TotalSeconds:0.#} seconds, so its container was ended. {CompareStart}", null, policy);

    /// <summary>Text for the middle of a message, without the full stop it may end with.</summary>
    internal static string Clause(string text) => text.TrimEnd('.', ' ', '\r', '\n');
}
