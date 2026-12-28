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

    public static string Build(MxcPolicy policy, string program, IReadOnlyList<string> arguments) =>
        BuildAsPassed(policy, program, arguments, null);

    /// <param name="raw">
    /// The Windows argument string as PowerShell built it for the program. A program that reads its command line itself
    /// gets exactly that; a batch file and a POSIX shell get the list, quoted here.
    /// </param>
    public static string BuildAsPassed(MxcPolicy policy, string program, IReadOnlyList<string> arguments, string? raw)
    {
        if (UsesShell(policy)) return MxcCommandLine.Join(program, arguments, windows: false);
        var extension = Path.GetExtension(program.TrimEnd('.', ' '));
        if (extension.Equals(".cmd", StringComparison.OrdinalIgnoreCase) || extension.Equals(".bat", StringComparison.OrdinalIgnoreCase))
            return Batch(Path.Combine(System.Environment.SystemDirectory, "cmd.exe"), program, arguments);
        if (raw is null) return MxcCommandLine.Join(program, arguments, windows: true);
        if (raw.Contains('\0'))
            throw new MxcException("MxcInvalidCommandLine",
                $"'{program}' was not started: its command line (process.commandLine) has a null character at position {raw.IndexOf('\0')}. " +
                "Remove it from the arguments.", "process.commandLine");
        return MxcCommandLine.Join(program, Array.Empty<string>(), windows: true) + " " + raw;
    }

    /// <summary>Splits an argument string as the C runtime does, and .NET for a program's argument string on Unix.</summary>
    internal static string[] Split(string text)
    {
        var arguments = new List<string>();
        var current = new StringBuilder();
        var i = 0;
        while (i < text.Length)
        {
            while (i < text.Length && text[i] is ' ' or '\t') i++;
            if (i == text.Length) break;
            var quoted = false;
            current.Clear();
            while (i < text.Length && (quoted || text[i] is not (' ' or '\t')))
            {
                var slashes = 0;
                while (i < text.Length && text[i] == '\\') { slashes++; i++; }
                if (i < text.Length && text[i] == '"')
                {
                    current.Append('\\', slashes / 2);
                    if (slashes % 2 == 1) current.Append('"');
                    else if (quoted && i + 1 < text.Length && text[i + 1] == '"') { current.Append('"'); i++; }
                    else quoted = !quoted;
                    i++;
                    continue;
                }
                current.Append('\\', slashes);
                if (i < text.Length && (quoted || text[i] is not (' ' or '\t'))) current.Append(text[i++]);
            }
            arguments.Add(current.ToString());
        }
        return arguments.ToArray();
    }

    /// <summary>
    /// cmd.exe expands percent signs even between quotes and has no escape for a quote inside them, and a line break
    /// ends the command. Arguments with any of those are refused; everything else is literal between quotes.
    /// </summary>
    internal static string Batch(string cmd, string script, IReadOnlyList<string> arguments)
    {
        Check(script, "its path");
        // /s removes exactly the outer pair of quotes; /v:off keeps "!" literal.
        var line = new StringBuilder().Append('"').Append(cmd).Append("\" /d /e:ON /v:OFF /s /c \"\"").Append(script).Append('"');
        for (var index = 0; index < arguments.Count; index++)
        {
            var argument = arguments[index];
            Check(argument, $"argument {index + 1}");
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

        // An argument can be a password or a key, so it is named by its place and never shown.
        void Check(string value, string what)
        {
            var at = value.IndexOfAny(new[] { '"', '%', '\r', '\n', '\0' });
            if (at < 0) return;
            var found = value[at] switch { '"' => "a double quote", '%' => "a percent sign", '\0' => "a null character", _ => "a line break" };
            throw new MxcException("MxcUnsafeBatchArgument",
                $"The batch file '{script}' was not started: {what} contains {found}, which cmd.exe interprets, so it cannot be passed " +
                "safely (process.commandLine). Remove it, or have the script read the value from a file in a granted folder.",
                "process.commandLine");
        }
    }
}
