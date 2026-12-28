using System.ComponentModel;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Text.Json;

namespace Microsoft.PowerShell.Mxc;

internal enum MxcPlatform { Windows, Linux, MacOS }

internal static class Backends
{
    public const string ProcessContainer = "processcontainer", Bubblewrap = "bubblewrap", Seatbelt = "seatbelt",
        Lxc = "lxc", IsolationSession = "isolation_session", Wslc = "wslc", MicroVm = "microvm";

    public static readonly string[] All = { ProcessContainer, Bubblewrap, Seatbelt, Lxc, IsolationSession, Wslc, MicroVm };

    public static MxcPlatform Current => OperatingSystem.IsWindows() ? MxcPlatform.Windows
        : OperatingSystem.IsMacOS() ? MxcPlatform.MacOS : MxcPlatform.Linux;

    /// <summary>The backend a containment value runs on: 'process' is an intent that differs per OS.</summary>
    public static string Resolve(string containment, MxcPlatform platform)
    {
        var value = containment.ToLowerInvariant();
        if (value != "process") return value;
        return platform switch { MxcPlatform.Windows => ProcessContainer, MxcPlatform.MacOS => Seatbelt, _ => Bubblewrap };
    }

    public static MxcPlatform PlatformOf(string backend) => backend switch
    {
        Bubblewrap or Lxc => MxcPlatform.Linux,
        Seatbelt => MxcPlatform.MacOS,
        _ => MxcPlatform.Windows,
    };
}

/// <summary>Asks the MXC executor about a policy. Nothing here ever launches the policy's process.</summary>
internal static class Executor
{
    private static readonly Dictionary<string, (JsonElement? Result, string? Problem)> s_probes = new(StringComparer.Ordinal);

    public static string FileName => OperatingSystem.IsWindows() ? "wxc-exec.exe"
        : OperatingSystem.IsMacOS() ? "mxc-exec-mac" : "lxc-exec";

    /// <summary>
    /// MXC_EXEC_PATH, then beside the module. Never PATH, in whose folders a container could leave a program of this
    /// name for the host to run, and never the current directory.
    /// </summary>
    public static string? Find()
    {
        var configured = Environment.GetEnvironmentVariable("MXC_EXEC_PATH");
        if (!string.IsNullOrEmpty(configured))
            return Path.IsPathFullyQualified(configured) && File.Exists(configured) ? configured : null;

        var module = Path.GetDirectoryName(typeof(Executor).Assembly.Location) ?? "";
        var arch = RuntimeInformation.OSArchitecture.ToString().ToLowerInvariant();
        return new[] { Path.Combine(module, "bin", arch, FileName), Path.Combine(module, FileName) }.FirstOrDefault(File.Exists);
    }

    /// <summary>
    /// The path a container must not be able to write, for the next run to be of the executor we mean: the configured
    /// one, even when it is not there yet, or else the one found. Null when nothing would be run.
    /// </summary>
    public static string? Protected()
    {
        var configured = Environment.GetEnvironmentVariable("MXC_EXEC_PATH");
        if (string.IsNullOrEmpty(configured)) return Find();
        return Path.IsPathFullyQualified(configured) ? configured : null;
    }

    /// <summary>Where the executor really is, when its path is a link to another folder; else null.</summary>
    public static string? LinkedFolder()
    {
        if (Protected() is not { } path || PathRules.Physical(Path.GetFullPath(path)) is not { } real) return null;
        var folder = Path.GetDirectoryName(real);
        return PathRules.Physical(Path.GetDirectoryName(Path.GetFullPath(path)) ?? path) is { } own
            && string.Equals(folder, own, PathRules.Comparison) ? null : folder;
    }

    public static (int Code, string Output, string Error) Run(string executor, params string[] arguments)
    {
        var start = new ProcessStartInfo(executor)
        {
            UseShellExecute = false, CreateNoWindow = true,
            RedirectStandardOutput = true, RedirectStandardError = true, RedirectStandardInput = true,
        };
        foreach (var a in arguments) start.ArgumentList.Add(a);
        // The executor runs programs it finds on PATH: only in folders that no container may write.
        if (OperatingSystem.IsLinux()) start.Environment["PATH"] = string.Join(':', HostPrograms.Search().Folders);
        // The microVM agent is looked for beside the executor, which does not carry it; the module does.
        if (arguments.Contains("--experimental") && Directory.Exists(MicroVmRules.Runtime))
            start.Environment["ACI_EDGE_SANDBOXES_AGENT_ARTIFACTS_DIR"] = MicroVmRules.Runtime;
        try
        {
            using var process = Process.Start(start)!;
            process.StandardInput.Close();
            var output = process.StandardOutput.ReadToEndAsync();
            var error = process.StandardError.ReadToEndAsync();
            if (!process.WaitForExit(30_000))
            {
                process.Kill(entireProcessTree: true);
                return (-1, "", $"the MXC executor '{executor}' did not answer within 30 seconds");
            }
            process.WaitForExit();
            return (process.ExitCode, output.Result, error.Result);
        }
        catch (Exception e) when (e is Win32Exception or IOException) { return (-1, "", $"the MXC executor '{executor}' could not be run: {e.Message}"); }
    }

    private static (int Code, string Output, string Error) RunWithConfig(string executor, string json, params string[] arguments)
    {
        var file = Path.Combine(Path.GetTempPath(), $"mxc-check-{Guid.NewGuid():n}.json");
        try
        {
            File.WriteAllText(file, json);
            return Run(executor, arguments.Append("--config").Append(file).ToArray());
        }
        finally { File.Delete(file); }
    }

    /// <summary>Null when the executor accepts the request, else its reason.</summary>
    public static string? DryRun(string executor, string json)
    {
        var (code, output, error) = json.Contains(MicroVmRules.RequestVersion, StringComparison.Ordinal)
            ? RunWithConfig(executor, json, "--experimental", "--dry-run")
            : RunWithConfig(executor, json, "--dry-run");
        return code == 0 ? null : Reason(output, error, code);
    }

    /// <summary>Windows only: null when the process container can enforce the request.</summary>
    public static string? ProbeRequest(string executor, string json)
    {
        var (code, output, error) = RunWithConfig(executor, json, "--probe");
        return code == 0 ? null : Reason(output, error, code);
    }

    /// <summary>What the host supports: <c>--probe</c> on Windows, <c>--available-backends</c> on Linux.</summary>
    /// <param name="problem">Why there is no answer from an executor that was asked, for a warning; else null.</param>
    public static JsonElement? Probe(out string? problem)
    {
        problem = null;
        var executor = Find();
        if (executor is null || OperatingSystem.IsMacOS()) return null;
        var argument = OperatingSystem.IsWindows() ? "--probe" : "--available-backends";
        lock (s_probes)
        {
            if (!s_probes.TryGetValue(executor, out var cached))
            {
                var (code, output, error) = Run(executor, argument);
                if (code != 0) cached = (null, $"'{executor}' {argument} failed: {Reason(output, error, code)}");
                else
                {
                    try { using var doc = JsonDocument.Parse(output); cached = (doc.RootElement.Clone(), null); }
                    catch (JsonException e) { cached = (null, $"'{executor}' {argument} did not answer with JSON: {e.Message}"); }
                }
                s_probes[executor] = cached;
            }
            problem = cached.Problem;
            return cached.Result;
        }
    }

    private static string Reason(string output, string error, int code)
    {
        foreach (var line in (error + "\n" + output).Split('\n'))
        {
            var text = line.Trim();
            if (!text.StartsWith("{\"error\"", StringComparison.Ordinal)) continue;
            try
            {
                using var doc = JsonDocument.Parse(text);
                if (doc.RootElement.GetProperty("error").TryGetProperty("message", out var message)) return message.GetString() ?? text;
            }
            catch (JsonException) { } // Not the line looked for. Nothing is lost: the reason is then all the output.
        }
        var detail = (error.Trim().Length > 0 ? error : output).Trim();
        return detail.Length > 0 ? detail : $"the MXC executor exited with code {code}";
    }
}
