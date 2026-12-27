using System.Management.Automation;

namespace Microsoft.PowerShell.Mxc;

/// <summary>
/// What the user's next shell runs: modules on PSModulePath, programs on PATH, the profile files and the settings file
/// (docs/design.md D34). A container may be meant to install these, so writing there is warned about and not refused.
/// </summary>
internal static class UserCode
{
    /// <param name="profile">This host's $PROFILE, if it has one.</param>
    public static IEnumerable<string> Warnings(MxcPolicy policy, FileRuleSet rules, object? profile)
    {
        static IEnumerable<string> Listed(string variable) =>
            (Environment.GetEnvironmentVariable(variable) ?? "").Split(Path.PathSeparator, StringSplitOptions.RemoveEmptyEntries);
        var modules = Listed("PSModulePath").Select(path => (Kind: "module folder", Path: path));
        // Those MXC itself runs programs from are refused outright.
        var programs = Listed("PATH").Except(HostPrograms.Search().Folders, PathRules.Comparer)
            .Select(path => (Kind: "folder on PATH", Path: path));
        var profiles = Profiles(profile).Select(path => (Kind: "profile file", Path: path))
            .Append((Kind: "settings file", Path: Path.Combine(UserFolder(), "powershell.config.json")));
        // What is not a full path depends on where the next shell is started, and there is nothing to look at.
        var code = modules.Concat(programs).Concat(profiles).Where(c => Path.IsPathFullyQualified(c.Path))
            .DistinctBy(c => Path.TrimEndingDirectorySeparator(c.Path), PathRules.Comparer);
        foreach (var (kind, path) in code)
            if (HostFolders.Exposes(policy, rules, path))
                yield return $"The policy lets contained code change or replace the {kind} '{path}': the user's next shell would run or obey what the container put there.";
    }

    /// <summary>Where the user's profiles and settings are.</summary>
    private static string UserFolder() => Path.Combine(
        OperatingSystem.IsWindows() ? Environment.GetFolderPath(Environment.SpecialFolder.MyDocuments)
        : Environment.GetEnvironmentVariable("XDG_CONFIG_HOME") is { Length: > 0 } config ? config
        : Path.Combine(Environment.GetEnvironmentVariable("HOME") ?? "", ".config"),
        OperatingSystem.IsWindows() ? "PowerShell" : "powershell");

    /// <summary>Those $PROFILE names, and the console host's, as the next PowerShell may well be one.</summary>
    private static IEnumerable<string> Profiles(object? profile)
    {
        var shell = Path.GetDirectoryName(typeof(PSObject).Assembly.Location) ?? "";
        foreach (var folder in new[] { shell, UserFolder() })
        {
            yield return Path.Combine(folder, "profile.ps1");
            yield return Path.Combine(folder, "Microsoft.PowerShell_profile.ps1");
        }

        if (profile is null) yield break;
        var named = PSObject.AsPSObject(profile);
        foreach (var name in new[] { "AllUsersAllHosts", "AllUsersCurrentHost", "CurrentUserAllHosts", "CurrentUserCurrentHost" })
            if (named.Properties[name]?.Value is string path) yield return path;
    }
}
