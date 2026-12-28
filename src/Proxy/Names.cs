using System.Collections;
using System.Globalization;

namespace Microsoft.PowerShell.Mxc.ProxyGeneration;

/// <summary>
/// What an identifier from a container may look like. ASCII only: PowerShell treats several Unicode characters as
/// quotes and dashes, and look-alike letters would mislead the user.
/// </summary>
internal static class Names
{
    public static readonly NamePattern Module = new(digitFirst: true, "_.-");
    public static readonly NamePattern Command = new(digitFirst: false, "_.-");
    public static readonly NamePattern CommandAlias = new(digitFirst: true, "_.-");
    public static readonly NamePattern Parameter = new(digitFirst: false, "_");
    public static readonly NamePattern ParameterAlias = new(digitFirst: true, "_-");
    public static readonly NamePattern ParameterSet = new(digitFirst: true, "_ .,-");
    public static readonly NamePattern TypeName = new(digitFirst: false, "_.+`,=[]#/* -", max: 1024);

    public static string Require(NamePattern pattern, string? value, string where)
    {
        if (value is null || !pattern.IsMatch(value)) throw ProxyMetadata.Bad(where, $"{Show(value)} is not an allowed name, which has {pattern}");
        return value;
    }

    /// <summary>Text that ends up inside a quoted literal, such as a ValidateSet value: one visible line, no controls or invisible characters.</summary>
    public static string RequireText(string? value, string where)
    {
        if (value is null || value.Length > 512 || !value.All(IsPlain)) throw ProxyMetadata.Bad(where, $"{Show(value)} is not plain text: at most 512 characters, all visible, on one line");
        return value;
    }

    public static bool IsPlain(char c) => c == ' ' || char.GetUnicodeCategory(c) is not (UnicodeCategory.Control or UnicodeCategory.Format
        or UnicodeCategory.Surrogate or UnicodeCategory.PrivateUse or UnicodeCategory.OtherNotAssigned
        or UnicodeCategory.LineSeparator or UnicodeCategory.ParagraphSeparator or UnicodeCategory.SpaceSeparator);

    /// <summary>A refused value for an error message: shortened, with anything unusual masked.</summary>
    public static string Show(string? value) =>
        value is null ? "a missing value" : "'" + string.Concat(value.Take(60).Select(c => c is >= ' ' and < (char)127 ? c : '?')) + (value.Length > 60 ? "..." : "") + "'";

    /// <summary>A refused setting for an error message.</summary>
    public static string ShowValue(object? value) => ReferenceEquals(value, StaticManifest.Unknown) ? "a computed value" : value switch
    {
        null => "null", string s => Show(s), bool b => b ? "true" : "false", IDictionary => "an object", IEnumerable => "a list", _ => Show(value.ToString()),
    };

    /// <summary>The message of another error, to go on with inside a sentence.</summary>
    public static string Clause(string message) => message.TrimEnd().TrimEnd('.');

    public static bool IsPathParameter(string name) =>
        name.Equals("Path", StringComparison.OrdinalIgnoreCase) || name.Equals("LiteralPath", StringComparison.OrdinalIgnoreCase)
        || name.Equals("FilePath", StringComparison.OrdinalIgnoreCase);

    private static readonly HashSet<string> s_common = new(StringComparer.OrdinalIgnoreCase)
    {
        "Verbose", "vb", "Debug", "db", "ErrorAction", "ea", "WarningAction", "wa", "InformationAction", "infa", "ProgressAction", "proga",
        "ErrorVariable", "ev", "WarningVariable", "wv", "InformationVariable", "iv", "OutVariable", "ov", "OutBuffer", "ob", "PipelineVariable", "pv",
    };
    private static readonly HashSet<string> s_shouldProcess = new(StringComparer.OrdinalIgnoreCase) { "WhatIf", "wi", "Confirm", "cf" };

    public static bool IsCommonParameter(string name, bool supportsShouldProcess) =>
        s_common.Contains(name) || (supportsShouldProcess && s_shouldProcess.Contains(name));

    // A parameter is a variable in a script function. These are read-only, set by the engine, read by the template,
    // or change how the host behaves, so they are offered as dynamic parameters, which are not variables.
    private static readonly HashSet<string> s_variables = new(StringComparer.OrdinalIgnoreCase)
    {
        "mxc", "PSCmdlet", "PSBoundParameters", "MyInvocation", "args", "input", "this", "_", "PSItem", "true", "false", "null",
        "Host", "PID", "PSHOME", "HOME", "ShellId", "PSVersionTable", "PSEdition", "ExecutionContext", "Error", "IsWindows", "IsLinux", "IsMacOS",
        "IsCoreCLR", "PWD", "PROFILE", "PSScriptRoot", "PSCommandPath", "PSDebugContext", "PSCulture", "PSUICulture", "Matches", "LASTEXITCODE",
        "foreach", "switch", "StackTrace", "NestedPromptLevel", "OFS", "PSStyle", "OutputEncoding", "EnabledExperimentalFeatures",
        "PSDefaultParameterValues", "PSSenderInfo", "ConsoleFileName", "event", "eventArgs", "eventSubscriber", "sender",
    };

    public static bool IsReservedVariable(string name) =>
        s_variables.Contains(name) || name.EndsWith("Preference", StringComparison.OrdinalIgnoreCase);
}

/// <summary>An ASCII letter (or digit) or underscore, then letters, digits and the listed punctuation. Not a Regex, which costs milliseconds at first use.</summary>
internal sealed class NamePattern
{
    private readonly bool _digitFirst;
    private readonly string _punctuation;
    private readonly int _max;
    public NamePattern(bool digitFirst, string punctuation, int max = 128) { _digitFirst = digitFirst; _punctuation = punctuation; _max = max; }

    /// <summary>The rule in words, for error messages.</summary>
    public override string ToString() => $"1 to {_max} ASCII letters, digits or characters of '_{_punctuation.Replace("_", "")}' and starts with a letter{(_digitFirst ? ", a digit" : "")} or '_'";

    public bool IsMatch(string s)
    {
        if (s.Length == 0 || s.Length > _max || !(char.IsAsciiLetter(s[0]) || s[0] == '_' || (_digitFirst && char.IsAsciiDigit(s[0])))) return false;
        foreach (var c in s) if (!char.IsAsciiLetterOrDigit(c) && !_punctuation.Contains(c)) return false;
        return true;
    }
}

/// <summary>Names the shell itself relies on. A contained module may not replace them in the host.</summary>
internal static class ReservedNames
{
    private static readonly Lazy<HashSet<string>> s_names = new(() =>
    {
        using var stream = typeof(ReservedNames).Assembly.GetManifestResourceStream("reserved-commands.txt")!;
        using var reader = new StreamReader(stream);
        return new HashSet<string>(reader.ReadToEnd().Split('\n', StringSplitOptions.TrimEntries | StringSplitOptions.RemoveEmptyEntries), StringComparer.OrdinalIgnoreCase);
    });

    public static bool Contains(string name) => s_names.Value.Contains(name) || name.Contains("-Mxc", StringComparison.OrdinalIgnoreCase);
}
