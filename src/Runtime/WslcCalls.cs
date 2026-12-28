using System.Diagnostics;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using System.Text.RegularExpressions;
using Sdk = Microsoft.Mxc.Sdk.V1;

namespace Microsoft.PowerShell.Mxc.Runtime;

/// <summary>What <see cref="WslcServer"/> asks of MXC and of WSL. Tests put their own in its place.</summary>
internal sealed class WslcCalls
{
    internal Func<string, string> Provision { get; init; } = static json => Sdk.Dev.MxcLifecycle.ProvisionContainerJson(json, new Sdk.Dev.JsonOptions());
    internal Action<string> Start { get; init; } = static json => Sdk.Dev.MxcLifecycle.StartContainerJson(json, new Sdk.Dev.JsonOptions());
    internal Func<string, Sdk.IMxcProcess> Execute { get; init; } = static json => Sdk.Dev.MxcLifecycle.SpawnInContainerJson(json, new Sdk.Dev.JsonOptions());
    internal Action<string> Deprovision { get; init; } = static json => Sdk.Dev.MxcLifecycle.DeprovisionContainerJson(json, new Sdk.Dev.JsonOptions());

    /// <summary>Ends the container that has a folder of this name, at once. False when that could not be done.</summary>
    internal Func<string, bool> Kill { get; init; } = WslcCommand.Kill;
}

/// <summary>
/// Ends a container through WSL's own wslc.exe. MXC's way leaves a program that doesn't end by itself running for about a
/// minute.
/// </summary>
internal static partial class WslcCommand
{
    private const int Limit = 5000;

    internal static bool Kill(string folder)
    {
        // A container that goes between the list and the look at it makes that look fail for all of them.
        for (var i = 0; i < 3; i++)
            foreach (Match session in DaemonSession().Matches(Run("system", "session", "list") ?? ""))
            {
                var ids = ContainerId().Matches(Run("--session", session.Value, "list", "--quiet", "--no-trunc") ?? "").Select(static m => m.Value).ToArray();
                if (ids.Length > 0 && Run(new[] { "--session", session.Value, "inspect" }.Concat(ids).ToArray()) is { } all && Find(all, folder) is { } id)
                    return Run("--session", session.Value, "kill", id) is not null;
            }
        return false;
    }

    /// <summary>The container with a mount whose folder on this computer has this name. WSL says so, not the container.</summary>
    internal static string? Find(string json, string folder)
    {
        try
        {
            return (JsonNode.Parse(json) as JsonArray)?.OfType<JsonObject>().Where(c => (c["Mounts"] as JsonArray ?? new())
                .Any(m => ((string?)m?["Source"])?.Split('\\', '/')[^1].Equals(folder, StringComparison.OrdinalIgnoreCase) == true))
                .Select(static c => (string?)c["Id"]).FirstOrDefault(static id => id is not null && ContainerId().IsMatch(id));
        }
        catch (Exception e) when (e is JsonException or InvalidOperationException) { return null; }     // not found; MXC then ends it
    }

    /// <returns>What it wrote, or null when it failed or took too long.</returns>
    private static string? Run(params string[] arguments)
    {
        // A console of its own, so that a Ctrl+C meant for the contained command doesn't end this one.
        var start = new ProcessStartInfo(Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles), "WSL", "wslc.exe"))
        {
            RedirectStandardOutput = true, RedirectStandardError = true, StandardOutputEncoding = Encoding.UTF8, CreateNoWindow = true,
        };
        foreach (var argument in arguments) start.ArgumentList.Add(argument);
        try
        {
            using var process = Process.Start(start)!;
            var output = process.StandardOutput.ReadToEndAsync();
            _ = process.StandardError.ReadToEndAsync();
            if (!process.WaitForExit(Limit)) { process.Kill(); return null; }
            return process.ExitCode == 0 && output.Wait(Limit) ? output.Result : null;
        }
        catch (Exception e) when (e is System.ComponentModel.Win32Exception or InvalidOperationException or AggregateException) { return null; }    // MXC then ends it
    }

    [GeneratedRegex("mxc-wslc-daemon-[0-9a-f]+")]
    private static partial Regex DaemonSession();

    [GeneratedRegex(@"\b[0-9a-f]{64}\b")]
    private static partial Regex ContainerId();
}
