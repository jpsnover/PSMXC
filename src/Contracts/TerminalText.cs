using System.Management.Automation;
using System.Text;

namespace Microsoft.PowerShell.Mxc;

/// <summary>
/// Contained text on its way to the user's terminal (docs/design.md D32). Without this it could erase the label that
/// says where a prompt comes from, or drive the terminal.
/// </summary>
public static class MxcTerminalText
{
    private const char Esc = '\x1b';
    /// <summary>Ends any colour that contained text left on.</summary>
    public const string ResetColour = "\x1b[0m";

    /// <summary>For the parts of a prompt: one line, no control characters, and too short to push the label off the screen.</summary>
    public static string Prompt(string? text, int max)
    {
        if (string.IsNullOrEmpty(text)) return "";
        var clean = new StringBuilder();
        foreach (var c in Strip(text, colour: false))
        {
            if (clean.Length >= max) { clean.Append('…'); break; }
            if (c is '\r' or '\n' or '\t' or '\u2028' or '\u2029') clean.Append(' ');
            // The last three groups reorder the characters around them on a terminal that supports it.
            else if (!char.IsControl(c) && c is not ('\u200E' or '\u200F' or (>= '\u202A' and <= '\u202E') or (>= '\u2066' and <= '\u2069'))) clean.Append(c);
        }
        return clean.ToString().Trim();
    }

    /// <summary>For other output: line breaks, tabs and colours stay.</summary>
    public static string Output(string? text)
    {
        if (string.IsNullOrEmpty(text)) return "";
        if (!text.Any(char.IsControl)) return text;
        text = Strip(text, colour: true);
        var clean = new StringBuilder(text.Length);
        for (var i = 0; i < text.Length; i++)
        {
            var c = text[i];
            // A carriage return on its own goes back over the line, which can hide what stands before the text.
            if (c == '\r' ? i + 1 < text.Length && text[i + 1] == '\n' : c is '\n' or '\t' or Esc || !char.IsControl(c)) clean.Append(c);
        }
        return clean.ToString();
    }

    /// <summary>The data of an information record: text is cleaned as by Output, anything else is left as it is.</summary>
    public static object? Data(object? data) => data switch
    {
        string s => Output(s),
        HostInformationMessage h => new HostInformationMessage { Message = Output(h.Message), NoNewLine = h.NoNewLine, ForegroundColor = h.ForegroundColor, BackgroundColor = h.BackgroundColor },
        PSObject { BaseObject: string or HostInformationMessage } p => Data(p.BaseObject),
        // Write-Host in a job or a remote session. The container chose the type name, but gets no more than clean text for it.
        PSObject p when p.TypeNames.Contains("Deserialized.System.Management.Automation.HostInformationMessage") => new HostInformationMessage
        {
            Message = Output(p.Properties["Message"]?.Value?.ToString()), NoNewLine = p.Properties["NoNewLine"]?.Value is true,
            ForegroundColor = Colour(p.Properties["ForegroundColor"]?.Value), BackgroundColor = Colour(p.Properties["BackgroundColor"]?.Value),
        },
        _ => data,
    };

    private static ConsoleColor? Colour(object? value) => LanguagePrimitives.TryConvertTo<ConsoleColor>(value, out var colour) ? colour : null;

    /// <summary>Removes escape sequences whole, so that what they carry does not show up as text.</summary>
    /// <param name="colour">Keep the sequences that set colours and styles. Only those that are complete stay.</param>
    private static string Strip(string text, bool colour)
    {
        if (!text.Contains(Esc)) return text;
        var kept = new StringBuilder(text.Length);
        for (var i = 0; i < text.Length; i++)
        {
            if (text[i] != Esc) { kept.Append(text[i]); continue; }
            var next = i + 1 < text.Length ? text[i + 1] : '\0';
            if (next == '[')
            {
                var end = i + 2;
                while (end < text.Length && text[end] is >= ' ' and <= '?') end++;
                if (end == text.Length || text[end] is < '@' or > '~') continue;    // incomplete: only the escape goes
                if (colour && text[end] == 'm' && text.AsSpan(i + 2, end - i - 2).IndexOfAnyExcept("0123456789;:") < 0) kept.Append(text, i, end - i + 1);
                i = end;
            }
            else if (next is ']' or 'P' or 'X' or '^' or '_')
            {
                var end = i + 2;
                while (end < text.Length && text[end] != '\a' && text[end] != Esc) end++;
                if (end == text.Length) { i = end; continue; }
                i = text[end] == Esc && end + 1 < text.Length && text[end + 1] == '\\' ? end + 1 : text[end] == Esc ? end - 1 : end;
            }
        }
        return kept.ToString();
    }
}
