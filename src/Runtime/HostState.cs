using System.Collections;
using System.Globalization;
using System.Management.Automation;
using System.Management.Automation.Host;
using System.Text.Json.Nodes;

namespace Microsoft.PowerShell.Mxc.Runtime;

/// <summary>
/// The caller's state that a session has been given, and what changed since: location, environment, culture and console.
/// Preferences belong to one call and are not kept here.
/// </summary>
internal sealed class HostState
{
    private const string FileSystem = "FileSystem";
    // The engine's own values, not the caller's: they stay as the container was started with them.
    private static readonly string[] s_own = { "POWERSHELL_TELEMETRY_OPTOUT", "POWERSHELL_UPDATECHECK" };
    private static readonly StringComparer s_names = OperatingSystem.IsWindows() ? StringComparer.OrdinalIgnoreCase : StringComparer.Ordinal;
    private static readonly StringComparison s_paths = OperatingSystem.IsLinux() ? StringComparison.Ordinal : StringComparison.OrdinalIgnoreCase;
    private static readonly string[] s_actions =
    {
        "ErrorActionPreference", "WarningPreference", "VerbosePreference", "DebugPreference", "InformationPreference", "ProgressPreference",
    };

    private readonly MxcPolicy _policy;
    private readonly string _session;
    private IDictionary? _block;                            // the environment as last looked at
    private Dictionary<string, string> _environment = new(s_names);     // ... and what of it the container has
    private string? _executionPolicy;       // the process's own, as last looked at
    private string? _location;
    private string? _refused;
    private (string Path, bool Granted)? _checked;
    private string? _culture, _uiCulture, _encoding;
    private (int, int)? _size;
    private int _sequence;
    private readonly SortedDictionary<int, JsonObject> _unconfirmed = new();

    internal HostState(MxcPolicy policy, string session) { _policy = policy; _session = session; }

    /// <summary>Held from working out a change until it is sent, so that changes arrive in order. Never needed by the reader.</summary>
    internal object Lock { get; } = new();

    private bool Synced => _policy.Sidecar.StateSync != MxcStateSync.None;
    internal bool FlowsBack => _policy.Sidecar.StateSync == MxcStateSync.Bidirectional;

    internal void Started(IReadOnlyDictionary<string, string> environment) => _environment = new(environment, s_names);

    // ---- Location ----

    private static string? Location(SessionState state) => state.Path.CurrentLocation is { Provider.Name: FileSystem } current ? current.ProviderPath : null;

    private bool Granted(string path)
    {
        lock (_unconfirmed) if (_checked is { } known && known.Path == path) return known.Granted;
        var granted = MxcServices.Get<IMxcPolicyService>().IsPathGranted(_policy, path, write: false);
        lock (_unconfirmed) _checked = (path, granted);
        return granted;
    }

    /// <summary>With -OnUngrantedLocation Error, refuses the call before anything is sent.</summary>
    internal void CheckLocation(SessionState state)
    {
        if (!Synced || _policy.Sidecar.OnUngrantedLocation != MxcUngrantedLocation.Error || Location(state) is not { } path || Granted(path)) return;
        throw new MxcException("MxcLocationNotGranted",
            $"MXC policy '{_policy}' does not grant read access to the current location '{path}' (filesystem.readonlyPaths), and its onUngrantedLocation is Error. " +
            "Change to a granted folder, or add this one with Add-MxcFileRule.", "filesystem.readonlyPaths", _policy);
    }

    // ---- What changed ----

    /// <summary>What to send ahead of a call; null when nothing changed. Call with <see cref="Lock"/> held.</summary>
    /// <param name="warning">The current location cannot be the container's.</param>
    internal JsonObject? Changes(SessionState state, PSHost? host, string? module, out string? warning)
    {
        warning = null;
        if (!Synced) return null;
        var change = new JsonObject();
        if (Location(state) is { } path)
        {
            if (Granted(path))
            {
                _refused = null;
                if (!path.Equals(_location, s_paths)) { _location = path; change["l"] = WslcPaths.Applies(_policy) ? WslcPaths.ToContainer(_policy, path) : path; change["u"] = _policy.Sidecar.OnUngrantedLocation.ToString(); }
            }
            else if (!path.Equals(_refused, s_paths))
            {
                _refused = path;
                if (_policy.Sidecar.OnUngrantedLocation == MxcUngrantedLocation.Warn)
                    warning = $"{Prefix(module)}{path} is not granted; " + (_location is null ? "the contained command does not run there." : $"the contained location remains {_location}.");
            }
        }
        if (EnvironmentChanges() is { Count: > 0 } environment) change["e"] = environment;
        if (CultureInfo.CurrentCulture.Name is var culture && culture != _culture) change["c"] = _culture = culture;
        if (CultureInfo.CurrentUICulture.Name is var ui && ui != _uiCulture) change["cu"] = _uiCulture = ui;
        Console(host, change);
        if (change.Count == 0) return null;
        change["n"] = ++_sequence;
        lock (_unconfirmed) _unconfirmed[_sequence] = (JsonObject)change.DeepClone();
        return change;
    }

    internal string Prefix(string? module) => string.IsNullOrEmpty(module) ? $"MXC {_session}: " : $"{module} (MXC {_session}): ";

    private JsonObject? EnvironmentChanges()
    {
        var block = Environment.GetEnvironmentVariables();
        if (_block is not null && block.Count == _block.Count && Same(block, _block)) return null;
        var first = _block is null;
        _block = block;
        var all = new Dictionary<string, string>(s_names);
        foreach (DictionaryEntry e in block) all[(string)e.Key] = (string?)e.Value ?? "";
        var now = new Dictionary<string, string>(MxcServices.Get<IMxcPolicyService>().FilterEnvironment(_policy, all), s_names);
        foreach (var name in s_own) if (_environment.TryGetValue(name, out var value)) now[name] = value; else now.Remove(name);
        if (HostExecutionPolicy.Applies(_policy))
        {
            // What is in effect, not the variable: that may be unset or filtered out. Another scope is looked at only for a new session.
            var own = Environment.GetEnvironmentVariable(HostExecutionPolicy.Variable);
            now[HostExecutionPolicy.Variable] = first || own != _executionPolicy ? HostExecutionPolicy.Current() : _environment[HostExecutionPolicy.Variable];
            _executionPolicy = own;
        }
        var changes = new JsonObject();
        foreach (var (name, value) in now) if (!_environment.TryGetValue(name, out var had) || had != value) changes[name] = value;
        foreach (var name in _environment.Keys) if (!now.ContainsKey(name)) changes[name] = null;
        _environment = now;
        return changes;
    }

    private static bool Same(IDictionary a, IDictionary b)
    {
        foreach (DictionaryEntry e in a) if (!string.Equals((string?)e.Value, (string?)b[e.Key], StringComparison.Ordinal)) return false;
        return true;
    }

    private void Console(PSHost? host, JsonObject change)
    {
        try
        {
            if (host?.UI?.RawUI is { } raw && (raw.BufferSize.Width, raw.WindowSize.Height) is var size && size != _size && size is { Width: > 0, Height: > 0 })
            {
                _size = size;
                change["w"] = size.Width; change["h"] = size.Height;
            }
        }
        catch (Exception) { /* A host without a screen. The container keeps the size it has. */ }
        try
        {
            if (System.Console.OutputEncoding.WebName is var encoding && encoding != _encoding) change["o"] = _encoding = encoding;
        }
        catch (Exception) { /* A process without a console. The container keeps its own encoding for the output of programs. */ }
    }

    // ---- After an interrupted server ----

    /// <summary>The container has this change, and all before it.</summary>
    internal void Confirm(int sequence)
    {
        lock (_unconfirmed) foreach (var n in _unconfirmed.Keys.TakeWhile(n => n <= sequence).ToArray()) _unconfirmed.Remove(n);
    }

    internal JsonNode?[] Unconfirmed() { lock (_unconfirmed) return _unconfirmed.Values.Select(static c => (JsonNode?)c.DeepClone()).ToArray(); }

    // ---- For one call ----

    internal static JsonObject Preferences(SessionState state)
    {
        var values = new JsonObject();
        foreach (var name in s_actions)
        {
            if (!LanguagePrimitives.TryConvertTo(state.PSVariable.GetValue(name), out ActionPreference action)) continue;
            // Silent errors are silenced by the host, which still has to record them in $Error (docs/design.md D29).
            if (name == s_actions[0] && action == ActionPreference.SilentlyContinue) action = ActionPreference.Continue;
            if (action is ActionPreference.Suspend or ActionPreference.Break) action = ActionPreference.Continue;   // for a debugger that is not there
            values[name] = action.ToString();
        }
        if (LanguagePrimitives.TryConvertTo(state.PSVariable.GetValue("WhatIfPreference"), out bool whatIf)) values["WhatIfPreference"] = whatIf;
        if (LanguagePrimitives.TryConvertTo(state.PSVariable.GetValue("ConfirmPreference"), out ConfirmImpact confirm)) values["ConfirmPreference"] = confirm.ToString();
        return values;
    }

    // ---- Back from the container (runs on the caller's thread) ----

    /// <summary>
    /// Applies what the policy lets the container change here. All of it is hostile input.
    /// </summary>
    /// <returns>A line for each change made.</returns>
    internal List<string> Apply(JsonObject changes, SessionState state, string? module)
    {
        var done = new List<string>();
        if (!FlowsBack) return done;
        lock (Lock)
        {
            if (changes["l"] is JsonValue l && l.TryGetValue(out string? given) && (WslcPaths.Applies(_policy) ? WslcPaths.ToHost(given) : given) is { } path && LocalFolder.Exists(path) && !path.Equals(Location(state), s_paths))
            {
                state.Path.SetLocation(WildcardPattern.Escape(path));
                _location = path;
                done.Add(Prefix(module) + $"the location is now {path}.");
            }
            var allowed = _policy.Sidecar.EnvironmentBackflow.Select(static p => WildcardPattern.Get(p, WildcardOptions.IgnoreCase | WildcardOptions.CultureInvariant)).ToArray();
            foreach (var (name, node) in changes["e"] as JsonObject ?? new())
            {
                // The name is shown to the user, so it may not hold anything that drives the terminal (docs/design.md D32).
                // Nor may a container decide which scripts run here.
                if (name.Equals(HostExecutionPolicy.Variable, StringComparison.OrdinalIgnoreCase)) continue;
                if (name.Length == 0 || name.Contains('=') || name.Any(char.IsControl) || !allowed.Any(p => p.IsMatch(name))) continue;
                string? value = null;
                if (node is not null && (node is not JsonValue v || !v.TryGetValue(out value) || value.Contains('\0'))) continue;
                Environment.SetEnvironmentVariable(name, value);
                if (value is null) _environment.Remove(name); else _environment[name] = value;
                done.Add(Prefix(module) + (value is null ? $"$env:{name} was removed." : $"$env:{name} was set."));
            }
        }
        return done;
    }
}
