using System.Management.Automation;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace Microsoft.PowerShell.Mxc;

internal static class PolicyValidator
{
    public const string SchemaVersion = "1.0.0";

    /// <summary>The containment values of the MXC 1.0.0 contract, and microvm, which is experimental (D59).</summary>
    public static readonly string[] Containments =
        { "process", "processcontainer", "lxc", "bubblewrap", "seatbelt", "isolation_session", "wslc", "microvm" };

    private static readonly string[] s_later = { "vm", "windows_sandbox", "hyperlight" };

    private static readonly string[] s_objectSections =
        { "lifecycle", "process", "fallback", "processContainer", "lxc", "seatbelt", "runtimeConfig", "telemetry", "wslc", "microvm" };

    /// <summary>Sections we round-trip without modelling.</summary>
    public static readonly string[] ExtensionSections =
        new[] { "$schema", "_comment", "containerId" }.Concat(s_objectSections).ToArray();

    public static readonly string[] Protocols = { "tcp", "udp", "icmp", "any" };

    private static readonly string[] s_reservedCapabilities = { "learningModeLogging", "permissiveLearningMode" };

    /// <summary>A refusal: what could not be done, the field and what is wrong with its value, and what to do.</summary>
    /// <param name="next">What to do, where the field alone does not say it.</param>
    /// <param name="goal">What was being done, where it was not the use of one policy.</param>
    public static MxcException Invalid(string field, string reason, MxcPolicy? policy = null, string errorId = "MxcInvalidPolicy",
        string? next = null, string? goal = null, Exception? inner = null) =>
        new(errorId, $"{goal ?? Subject(policy) + " cannot be used"}: {field}: {reason.TrimEnd('.')}. {next ?? NextStep(field)}", field, policy, inner);

    private static string Subject(MxcPolicy? policy) => string.IsNullOrEmpty(policy?.Name) ? "The MXC policy" : $"MXC policy '{policy.Name}'";

    private static string NextStep(string field) => field.Split('.', '[')[0] switch
    {
        "version" => $"Set \"version\" to \"{SchemaVersion}\" in the policy file.",
        "containment" => "Choose one with New-MxcPolicy -Containment, or correct \"containment\" in the policy file; Get-MxcBackend lists what this machine has.",
        "filesystem" => $"Correct or remove that entry of {field.Split('[')[0]} in the policy file, or build the policy again with New-MxcPolicy and Add-MxcFileRule.",
        "network" => "Correct or remove that rule in the policy file, or build the policy again with New-MxcPolicy and Add-MxcNetworkRule.",
        "ui" => "Set it with Set-MxcUiRule, or correct \"ui\" in the policy file.",
        "processContainer" => "Correct the policy's Capabilities property or the processContainer section of its file.",
        "process" => "Correct the command, working directory, timeout or environment of the launch.",
        "powershell" => "Correct it in the policy's .ps.json file; Set-MxcEnvironmentRule sets the environment rules.",
        "wslc" => "Change it with Set-MxcWslcConfig, or edit the wslc section of the policy file.",
        "microvm" => "Change it with Set-MxcMicroVmConfig, or edit the microvm section of the policy file.",
        _ => $"Correct or remove \"{field}\" in the policy file.",
    };

    /// <summary>Throws an <see cref="MxcException"/> naming the first field at fault.</summary>
    public static void Validate(MxcPolicy policy)
    {
        if (policy.Version != SchemaVersion)
            throw Invalid("version", string.IsNullOrEmpty(policy.Version)
                ? "is missing"
                : $"'{policy.Version}' is not supported; this module writes and reads {SchemaVersion}", policy, "MxcUnsupportedVersion");

        ValidateContainment(policy.Containment, policy);
        ValidatePaths("filesystem.readonlyPaths", policy.ReadOnlyPaths, policy);
        ValidatePaths("filesystem.readwritePaths", policy.ReadWritePaths, policy);
        ValidatePaths("filesystem.deniedPaths", policy.DeniedPaths, policy);
        ValidateRules("network.egress.allow", policy.EgressAllow, policy);
        ValidateRules("network.egress.deny", policy.EgressDeny, policy);
        if (!Enum.IsDefined(policy.Clipboard)) throw Invalid("ui.clipboard", $"'{policy.Clipboard}' is not one of none, read, write, all", policy);
        ValidateCapabilities(policy.Capabilities, policy);
        foreach (var (name, json) in policy.ExtensionJson) ValidateExtension(name, json, policy);
        ValidateSidecar(policy);
    }

    public static void ValidateContainment(string? containment, MxcPolicy? policy)
    {
        var value = containment?.ToLowerInvariant() ?? "";
        if (Containments.Contains(value)) return;
        throw Invalid("containment", s_later.Contains(value)
            ? $"'{containment}' is not part of MXC schema {SchemaVersion}"
            : $"'{containment}' is not one of {string.Join(", ", Containments)}", policy);
    }

    private static void ValidatePaths(string field, IReadOnlyList<string> paths, MxcPolicy policy)
    {
        for (var i = 0; i < paths.Count; i++)
        {
            var problem = PathRules.Problem(paths[i], out var normalized);
            if (problem is null)
                problem = PathRules.ShareProblem(normalized);
            if (problem is not null) throw Invalid($"{field}[{i}]", $"'{paths[i]}' {problem}", policy);
        }
    }

    private static void ValidateRules(string field, IReadOnlyList<MxcNetworkRule> rules, MxcPolicy policy)
    {
        for (var i = 0; i < rules.Count; i++)
        {
            var rule = rules[i] ?? throw Invalid($"{field}[{i}]", "is null", policy);
            var problem = Cidr.Problem(rule.Cidr, out _);
            if (problem is not null) throw Invalid($"{field}[{i}].to[0].cidr", $"'{rule.Cidr}' {problem}", policy);
            var protocol = rule.Protocol?.ToLowerInvariant();
            if (protocol is not null && !Protocols.Contains(protocol))
                throw Invalid($"{field}[{i}].ports[0].protocol", $"'{rule.Protocol}' is not one of {string.Join(", ", Protocols)}", policy);
            if (rule.Port is < 1 or > 65535)
                throw Invalid($"{field}[{i}].ports[0].port", $"{rule.Port} is outside 1-65535", policy);
            if (rule.Port is not null && protocol == "icmp")
                throw Invalid($"{field}[{i}].ports[0].port", "icmp has no ports", policy);
        }
    }

    private static void ValidateCapabilities(IReadOnlyList<string> capabilities, MxcPolicy policy)
    {
        const string Field = "processContainer.capabilities";
        for (var i = 0; i < capabilities.Count; i++)
        {
            var name = capabilities[i];
            if (string.IsNullOrWhiteSpace(name) || name.Contains(','))
                throw Invalid($"{Field}[{i}]", $"'{name}' must be one capability name", policy);
            if (s_reservedCapabilities.Contains(name, StringComparer.OrdinalIgnoreCase))
                throw Invalid($"{Field}[{i}]", $"'{name}' turns on learning mode and is reserved", policy);
        }
    }

    private static void ValidateExtension(string name, string json, MxcPolicy policy)
    {
        if (!ExtensionSections.Contains(name)) throw Invalid(name, "is not a field of MXC schema " + SchemaVersion, policy);
        JsonNode? node;
        try { node = JsonNode.Parse(json); }
        catch (JsonException e) { throw Invalid(name, "is not valid JSON: " + e.Message, policy, inner: e); }
        if (s_objectSections.Contains(name) && node is not JsonObject) throw Invalid(name, "must be an object", policy);
        if (name != "processContainer") return;

        var section = (JsonObject)node!;
        if (section.ContainsKey("capabilities")) throw Invalid("processContainer.capabilities", "belongs in the Capabilities property", policy);
        // Permissive exists only on a launch request (docs/design.md D9); a policy may never turn containment off.
        if (section["captureDenials"] is JsonNode capture)
        {
            if (capture is not JsonObject o) throw Invalid("processContainer.captureDenials", "must be an object", policy);
            if (o["mode"] is JsonNode mode && mode.ToJsonString() != "\"block\"")
                throw Invalid("processContainer.captureDenials.mode", "only 'block' is allowed in a policy; permissive runs need Invoke-MxcLearning -Permissive -Force", policy);
        }
        if (section["filesystem"] is JsonNode fs)
        {
            if (fs is not JsonObject f || f["enumeratePaths"] is not (null or JsonArray))
                throw Invalid("processContainer.filesystem", "must be an object with an enumeratePaths array", policy);
            var paths = (f["enumeratePaths"] as JsonArray)?.Select(p => p is JsonValue v && v.TryGetValue(out string? s) ? s : "").ToList();
            if (paths is not null) ValidatePaths("processContainer.filesystem.enumeratePaths", paths, policy);
        }
    }

    private static void ValidateSidecar(MxcPolicy policy)
    {
        var s = policy.Sidecar ?? throw Invalid("powershell", "is missing", policy);
        void Known<T>(T value, string field) where T : struct, Enum
        {
            if (!Enum.IsDefined(value)) throw Invalid(field, $"'{value}' is not one of {string.Join(", ", Enum.GetNames<T>())}", policy);
        }
        Known(s.StateSync, "powershell.stateSync");
        Known(s.OnUngrantedLocation, "powershell.onUngrantedLocation");
        Known(s.LanguageMode, "powershell.languageMode");
        Known(s.EndpointLanguageMode, "powershell.endpointLanguageMode");
        if (s.FusionPreference is { } fusion) Known(fusion, "powershell.fusionPreference");
        if (s.EnvironmentAllow is null || s.EnvironmentAllow.Any(string.IsNullOrEmpty)) throw Invalid("powershell.environment.allow", "has an empty pattern", policy);
        if (s.EnvironmentDeny is null || s.EnvironmentDeny.Any(string.IsNullOrEmpty)) throw Invalid("powershell.environment.deny", "has an empty pattern", policy);
        if (s.EnvironmentBackflow is null || s.EnvironmentBackflow.Any(string.IsNullOrEmpty)) throw Invalid("powershell.environmentBackflow", "has an empty pattern", policy);
        foreach (var pattern in s.EnvironmentAllow.Concat(s.EnvironmentDeny).Concat(s.EnvironmentBackflow))
        {
            try { _ = WildcardPattern.Get(pattern, WildcardOptions.None).IsMatch("x"); }
            catch (WildcardPatternException e) { throw Invalid("powershell.environment", $"'{pattern}' is not a valid wildcard pattern: {e.Message}", policy, inner: e); }
        }
    }
}
