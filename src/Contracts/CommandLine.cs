using System.Text;

namespace Microsoft.PowerShell.Mxc;

/// <summary>
/// Builds process.commandLine. Windows programs split it with the C runtime's rules. Bubblewrap hands it to sh -c, so
/// an argument quoted wrongly there would run as a command.
/// </summary>
public static class MxcCommandLine
{
    public static string Join(string program, IEnumerable<string> arguments) =>
        Join(program, arguments, OperatingSystem.IsWindows());

    /// <summary>For tests: quotes for the given OS family. macOS uses POSIX quoting, which is untested there.</summary>
    public static string Join(string program, IEnumerable<string> arguments, bool windows)
    {
        if (string.IsNullOrWhiteSpace(program)) throw Invalid("the program is empty");
        var line = new StringBuilder();
        if (windows)
        {
            // The program name has no escape syntax: it simply ends at the next quote.
            if (program.Contains('"')) throw Invalid("the program name contains a double quote");
            line.Append('"').Append(Check(program)).Append('"');
        }
        else
        {
            AppendPosix(line, Check(program));
        }
        foreach (var argument in arguments)
        {
            line.Append(' ');
            if (windows) AppendWindows(line, Check(argument)); else AppendPosix(line, Check(argument));
        }
        return line.ToString();
    }

    // Inside single quotes the shell treats every character literally except the single quote itself.
    private static void AppendPosix(StringBuilder line, string s) =>
        line.Append('\'').Append(s.Replace("'", "'\\''", StringComparison.Ordinal)).Append('\'');

    private static void AppendWindows(StringBuilder line, string s)
    {
        if (s.Length > 0 && s.AsSpan().IndexOfAny(" \t\n\v\"") < 0) { line.Append(s); return; }
        line.Append('"');
        for (var i = 0; ; i++)
        {
            var slashes = 0;
            while (i < s.Length && s[i] == '\\') { i++; slashes++; }
            if (i == s.Length) { line.Append('\\', slashes * 2); break; }
            line.Append('\\', s[i] == '"' ? slashes * 2 + 1 : slashes).Append(s[i]);
        }
        line.Append('"');
    }

    private static string Check(string s) => s.Contains('\0') ? throw Invalid("it contains a null character") : s;

    private static MxcException Invalid(string why) =>
        new("MxcInvalidCommandLine", $"Cannot build the command line: {why}.", "process.commandLine");
}
