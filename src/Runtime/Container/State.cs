using System.Collections;
using System.Globalization;
using System.Management.Automation;
using System.Text;
using System.Text.Json.Nodes;
using Microsoft.PowerShell.Mxc.Wire;

namespace Microsoft.PowerShell.Mxc.Container;

// The caller's state, as the host sends it ahead of a call, and what goes back.
internal sealed partial class Server
{
    private const string LastExitCode = "global:LASTEXITCODE";
    private static readonly StringComparer s_names = OperatingSystem.IsWindows() ? StringComparer.OrdinalIgnoreCase : StringComparer.Ordinal;
    private static readonly JsonObject s_defaults = new()
    {
        ["ErrorActionPreference"] = "Continue", ["WarningPreference"] = "Continue", ["VerbosePreference"] = "SilentlyContinue", ["DebugPreference"] = "SilentlyContinue",
        ["InformationPreference"] = "SilentlyContinue", ["ProgressPreference"] = "Continue", ["WhatIfPreference"] = false, ["ConfirmPreference"] = "High",
    };

    private int _stateSequence;
    private JsonObject? _preferences;       // in force now
    private (CultureInfo Culture, CultureInfo UI)? _culture;
    private (string Path, string Mode, Exception Reason)? _noLocation;     // the caller's location that could not be made current
    private bool _noLocationTold;
    // What the host has or was told: changes against it are the module's.
    private readonly Dictionary<string, string> _hostEnvironment = CurrentEnvironment();
    private string? _hostLocation;

    private static Dictionary<string, string> CurrentEnvironment()
    {
        var all = new Dictionary<string, string>(s_names);
        foreach (DictionaryEntry e in Environment.GetEnvironmentVariables()) all[(string)e.Key] = (string?)e.Value ?? "";
        return all;
    }

    /// <summary>
    /// Applied when the message arrives, whatever becomes of its command, because the host sends each change once.
    /// </summary>
    private void ApplyState(JsonObject? change)
    {
        if (change is null || (int)change["n"]! <= _stateSequence) return;
        _stateSequence = (int)change["n"]!;
        foreach (var (name, value) in change["e"] as JsonObject ?? new())
        {
            try { Environment.SetEnvironmentVariable(name, (string?)value); }
            catch (ArgumentException) { continue; }     // a name that this system cannot have, such as Windows' own =C:
            if (value is null) _hostEnvironment.Remove(name); else _hostEnvironment[name] = (string)value!;
        }
        if ((string?)change["l"] is { } path)
        {
            _noLocation = null;
            _noLocationTold = false;
            try
            {
                RunCommand("Microsoft.PowerShell.Management\\Set-Location", ("LiteralPath", path), ("ErrorAction", ActionPreference.Stop));
                Environment.CurrentDirectory = path;    // for .NET and native code
                _hostLocation = path;
            }
            catch (Exception e) when (e is not PipelineStoppedException) { _noLocation = (path, (string?)change["u"] ?? "Warn", e); }
        }
        if (change["c"] is not null || change["cu"] is not null)
        {
            var (culture, ui) = _culture ?? (CultureInfo.CurrentCulture, CultureInfo.CurrentUICulture);
            _culture = (Culture((string?)change["c"]) ?? culture, Culture((string?)change["cu"]) ?? ui);
            UseCulture();
        }
        if (change["w"] is not null) _host.Resize((int)change["w"]!, (int)change["h"]!);
        if ((string?)change["o"] is { } encoding)
        {
            // For the output of native programs. Not every container has a console to set it on.
            try { if (Console.OutputEncoding.WebName != encoding) Console.OutputEncoding = Encoding.GetEncoding(encoding); }
            catch (Exception e) when (e is ArgumentException or IOException or NotSupportedException or System.Security.SecurityException) { /* It keeps the encoding it has. */ }
        }
    }

    private static CultureInfo? Culture(string? name)
    {
        try { return name is null ? null : CultureInfo.GetCultureInfo(name); }
        catch (CultureNotFoundException) { return null; }       // not every container has all of them; it keeps its own
    }

    private void UseCulture()
    {
        if (_culture is var (culture, ui)) (CultureInfo.CurrentCulture, CultureInfo.CurrentUICulture) = (culture, ui);
    }

    /// <summary>The caller's location was granted, yet cannot be used, for example because a folder above it is denied.</summary>
    private void ReportLocation(Operation o)
    {
        if (_noLocation is not var (path, mode, reason)) return;
        if (mode == "Error")
        {
            var text = $"The command was not run: the current location '{path}' cannot be used in the container: {reason.Message.TrimEnd('.', ' ')}. " +
                "Change to another granted folder, grant the folders above this one, or set the policy's onUngrantedLocation to Warn.";
            throw new RuntimeException(text, reason, new ErrorRecord(new InvalidOperationException(text, reason), "MxcLocationNotAvailable", ErrorCategory.ObjectNotFound, path));
        }
        if (_noLocationTold || mode == "Ignore") return;
        _noLocationTold = true;
        EmitText("W", $"{path} cannot be used in the container, so the contained location does not change: {reason.Message}");
    }

    private void UsePreferences(JsonObject? values)
    {
        values ??= s_defaults;
        if (ReferenceEquals(values, _preferences)) return;
        _preferences = values;
        foreach (var (name, fallback) in s_defaults)
        {
            var node = values[name] ?? fallback;
            object value = name switch
            {
                "WhatIfPreference" => (bool)node!,
                "ConfirmPreference" => Enum.Parse<ConfirmImpact>((string)node!),
                _ => Enum.Parse<ActionPreference>((string)node!),
            };
            try { _loopCommand.SessionState.PSVariable.Set("global:" + name, value); }
            catch (SessionStateException) { /* A module made it read-only. */ }
        }
    }

    private void SetSharedVariables(Operation o)
    {
        foreach (var v in o.Request.Items("vars").Cast<JsonObject>())
        {
            var name = "global:" + (string)v["n"]!;
            try
            {
                if (v["v"] is { } index) _loopCommand.SessionState.PSVariable.Set(name, o.Request.Payload[(int)index]);
                else _loopCommand.SessionState.PSVariable.Remove(name);
            }
            catch (SessionStateException) { /* As above. */ }
        }
    }

    // Overlapping calls take turns on one global scope; each finds there what it left.
    private void Leave(Operation? o) { if (o is not null) o.LastExitCode = _loopCommand.SessionState.PSVariable.GetValue(LastExitCode); }
    private void Enter(Operation? o)
    {
        if (o is null) return;
        _loopCommand.SessionState.PSVariable.Set(LastExitCode, o.LastExitCode);
        UsePreferences(o.Request.Header["pref"] as JsonObject);
    }

    /// <summary>What modules changed since the host last heard, or null. The host decides what of it applies there.</summary>
    private JsonObject? Backflow()
    {
        var now = CurrentEnvironment();
        var environment = new JsonObject();
        foreach (var (name, value) in now) if (!_hostEnvironment.TryGetValue(name, out var had) || had != value) environment[name] = value;
        foreach (var name in _hostEnvironment.Keys.Where(n => !now.ContainsKey(n)).ToArray()) { environment[name] = null; _hostEnvironment.Remove(name); }
        foreach (var (name, value) in now) _hostEnvironment[name] = value;

        var result = new JsonObject();
        if (environment.Count > 0) result["e"] = environment;
        if (_loopCommand.SessionState.Path.CurrentLocation is { Provider.Name: "FileSystem" } location && location.ProviderPath != _hostLocation)
            result["l"] = _hostLocation = location.ProviderPath;
        return result.Count > 0 ? result : null;
    }
}
