using System.Text;

namespace Microsoft.PowerShell.Mxc;

/// <summary>
/// process.commandLine for a launch. Quoting is <see cref="MxcCommandLine.Join(string, IEnumerable{string}, bool)"/>,
/// except for Windows batch files: cmd.exe parses their arguments again, so those are built and checked here.
/// </summary>
internal static class ContainedCommandLine
{
    /// <summary>True when the backend gives the command line to a POSIX shell.</summary>
    public static bool UsesShell(MxcPolicy policy) =>
        !OperatingSystem.IsWindows() ||
        policy.Containment is "wslc" or "lxc" or "bubblewrap" or "seatbelt" or "microvm" or "hyperlight";

    public static string Build(MxcPolicy policy, string program, IReadOnlyList<string> arguments)
    {
        if (UsesShell(policy)) return MxcCommandLine.Join(program, arguments, windows: false);
        var extension = Path.GetExtension(program.TrimEnd('.', ' '));
        return extension.Equals(".cmd", StringComparison.OrdinalIgnoreCase) || extension.Equals(".bat", StringComparison.OrdinalIgnoreCase)
            ? Batch(Path.Combine(System.Environment.SystemDirectory, "cmd.exe"), program, arguments)
            : MxcCommandLine.Join(program, arguments, windows: true);
    }

    /// <summary>
    /// cmd.exe expands percent signs even between quotes and has no escape for a quote inside them, and a line break
    /// ends the command. Arguments with any of those are refused; everything else is literal between quotes.
    /// </summary>
    internal static string Batch(string cmd, string script, IReadOnlyList<string> arguments)
    {
        Check(script);
        // /s removes exactly the outer pair of quotes; /v:off keeps "!" literal.
        var line = new StringBuilder().Append('"').Append(cmd).Append("\" /d /e:ON /v:OFF /s /c \"\"").Append(script).Append('"');
        foreach (var argument in arguments)
        {
            Check(argument);
            line.Append(' ');
            // Plain words stay unquoted so that the script sees "run", not "\"run\"". "=", "," and ";" split arguments.
            if (argument.Length > 0 && argument.All(c => char.IsAsciiLetterOrDigit(c) || "-_./\\:@+".Contains(c)))
            {
                line.Append(argument);
                continue;
            }
            // A program the script passes the argument on to would read \" as a literal quote.
            var trailing = argument.Length - argument.TrimEnd('\\').Length;
            line.Append('"').Append(argument).Append('\\', trailing).Append('"');
        }
        return line.Append('"').ToString();

        static void Check(string value)
        {
            if (value.IndexOfAny(new[] { '"', '%', '\r', '\n', '\0' }) >= 0)
                throw new MxcException("MxcUnsafeBatchArgument",
                    $"'{value}' cannot be passed safely to a batch file: cmd.exe interprets quotes, percent signs, line breaks and NUL.",
                    "process.commandLine");
        }
    }
}
