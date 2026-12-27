using System.Text.RegularExpressions;

namespace Microsoft.PowerShell.Mxc;

/// <summary>
/// Disks that ignore case on Linux, such as Windows drives in WSL (docs/design.md D42). MXC applies a rule to one
/// spelling only, so there another spelling gets around a deny. Only for Linux: elsewhere paths compare as the OS does.
/// </summary>
internal static class CaseRules
{
    /// <summary>False only when every folder on the way to the path is known to tell case apart.</summary>
    public static bool MayIgnoreCase(string physical)
    {
        var folder = "/";
        bool? answer = false;
        foreach (var name in physical.Split('/', StringSplitOptions.RemoveEmptyEntries))
        {
            // What is made later below the last folder there is takes after it.
            if (!Directory.Exists(folder)) break;
            // A folder with no name to try takes after its parent, unless another disk begins there.
            answer = Ignores(folder, name) ?? (IsMountPoint(folder) ? null : answer);
            if (answer != false) return true;
            folder = Path.Combine(folder, name);
        }
        return false;
    }

    /// <summary>Whether this folder ignores case, tried with the name given or another in it. Null when none can be.</summary>
    private static bool? Ignores(string folder, string name)
    {
        IEnumerable<string> Entries()
        {
            foreach (var entry in Directory.EnumerateFileSystemEntries(folder)) yield return Path.GetFileName(entry);
        }

        try
        {
            foreach (var candidate in Entries().Prepend(name))
            {
                var other = string.Concat(candidate.Select(c => char.IsUpper(c) ? char.ToLowerInvariant(c) : char.ToUpperInvariant(c)));
                if (other == candidate || !Path.Exists(Path.Combine(folder, candidate))) continue;
                if (!Path.Exists(Path.Combine(folder, other))) return false;
                // Both open. Two entries are two names told apart; one entry is one name in either case.
                return !Entries().Contains(other, StringComparer.Ordinal);
            }
            return null;
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { return null; }
    }

    private static bool IsMountPoint(string folder)
    {
        try
        {
            // The fifth field, with a space and the like written as three octal digits.
            return File.ReadLines("/proc/self/mountinfo").Any(line => line.Split(' ') is { Length: > 4 } fields
                && Regex.Replace(fields[4], @"\\([0-7]{3})", m => ((char)Convert.ToInt32(m.Groups[1].Value, 8)).ToString()) == folder);
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { return true; }
    }
}
