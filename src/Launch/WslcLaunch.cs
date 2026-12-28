namespace Microsoft.PowerShell.Mxc;

/// <summary>
/// What a launch does differently for a Linux guest on Windows: the WSL container (docs/design.md D58) and the microVM
/// (D59). The program is one of the guest's Linux image. The folder it starts in is one of this computer's, which MXC maps to /mnt/&lt;drive&gt;.
/// MXC gives such a guest pipes only, never this console, and a microVM no standard input.
/// </summary>
internal static class WslcLaunch
{
    /// <summary>These backends exist on Windows only; elsewhere the launcher refuses the policy as it stands.</summary>
    public static bool Applies(MxcPolicy policy) =>
        OperatingSystem.IsWindows() && (policy.Containment.Equals("wslc", StringComparison.OrdinalIgnoreCase) || TakesNoInput(policy));

    public static bool TakesNoInput(MxcPolicy policy) => policy.Containment.Equals("microvm", StringComparison.OrdinalIgnoreCase);

    public static string Name(MxcPolicy policy) => TakesNoInput(policy) ? "microVM" : "WSL container";

    public static MxcException NoInput(MxcPolicy policy) => new("MxcInputNotSupported",
        $"A microVM takes no standard input, so nothing can be piped or redirected into a program in one (policy '{policy}', containment). " +
        "Put the input in a file in a granted folder, or use another containment.", "containment", policy);

    /// <summary>
    /// A path such as /mnt/c/work names a folder inside the container. It is asked about as written, because
    /// PowerShell would take it for a folder of this computer's current drive.
    /// </summary>
    public static bool IsContainerPath(string written) => written.StartsWith('/') && !written.StartsWith("//", StringComparison.Ordinal);

    /// <summary>Whether a full path is on a drive: not a share, a device or a path of another file system.</summary>
    public static bool IsOnDrive(string path) =>
        path.Length >= 3 && char.IsAsciiLetter(path[0]) && path[1] == ':' && path[2] is '\\' or '/';

    /// <summary>Whether a program is named as this computer names files, which the container's file system does not.</summary>
    public static bool IsHostPath(string program) =>
        program.Contains('\\') || (program.Length >= 2 && char.IsAsciiLetter(program[0]) && program[1] == ':');
}
