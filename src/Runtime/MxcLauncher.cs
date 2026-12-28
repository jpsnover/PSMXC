using System.Management.Automation;
using System.Text.Json;
using System.Text.Json.Nodes;
using System.Text.RegularExpressions;
using Microsoft.Mxc.Sdk.V1;
using Sdk = Microsoft.Mxc.Sdk.V1;

namespace Microsoft.PowerShell.Mxc.Runtime;

/// <summary>Starts contained processes through the MXC .NET SDK. There is no other launch path.</summary>
internal sealed partial class MxcLauncher : IMxcLauncher
{
    /// <summary>Everything that refuses a launch before MXC is asked.</summary>
    internal static void Check(MxcLaunchRequest request)
    {
        var policy = request.Policy;
        var service = MxcServices.Get<IMxcPolicyService>();

        // The host loads script and policies from these folders, so a container that could replace them could run code in
        // the host (docs/design.md D34). AllowUnenforced accepts a weaker container, never that.
        if (service.FindWritableHostFolder(policy) is { } trusted)
            throw new MxcException("MxcHostFolderWritable",
                $"MXC policy '{policy}' lets the container change or replace {trusted.Name} ('{trusted.Path}'), whose files this shell trusts (filesystem.readwritePaths). " +
                "Grant a narrower folder, one that is neither above nor inside it. A deny is not enough, because the container could rename a folder above it. " +
                @"If that path is not a plain local path (it is not fully qualified, starts with a device prefix such as \\?\, or is a share of this computer), no grant helps: change the setting it comes from to the plain local path.",
                "filesystem.readwritePaths", policy);

        if (!request.AllowUnenforced && service.GetEnforcementGaps(policy) is { Count: > 0 } gaps)
            throw new MxcException("MxcPolicyNotEnforced",
                $"MXC policy '{policy}' cannot be fully enforced here: " +
                string.Join("; ", gaps.Select(g => $"{g.Field} ({g.Backend}): {g.Reason}")) +
                ". Nothing was started. Change these fields, choose another containment (Get-MxcBackend lists them), or use -AllowUnenforced to launch without this protection.", gaps[0].Field, policy);

        if (policy.UiDisable && !OperatingSystem.IsLinux() && !IsMicroVm(policy) && IsPowerShell(request.Process.CommandLine))
            throw new MxcException("MxcUiRequiredForPowerShell",
                $"PowerShell was not started under MXC policy '{policy}': it sets ui.disable to true, and pwsh cannot start without access to the UI. Use New-MxcPolicy -ForPowerShell or Set-MxcUiRule -AllowUi.",
                "ui.disable", policy);

        if (request.Process.WorkingDirectory is { } cwd && !service.IsPathGranted(policy, cwd, write: false))
            throw new MxcException("MxcWorkingDirectoryNotGranted",
                $"The process was not started: MXC policy '{policy}' does not grant its working directory '{cwd}' (process.cwd). Use -WorkingDirectory to name a granted path, or add this one with Add-MxcFileRule.",
                "process.cwd", policy);
    }

    public IMxcProcess Start(MxcLaunchRequest request)
    {
        ArgumentNullException.ThrowIfNull(request);
        return Start(request, (json, service) => new MxcProcessHandle(Sdk.Dev.MxcContainer.SpawnWithExtendedOptionsJson(json, new Sdk.Dev.SpawnExtendedJsonOptions
        {
            Stdio = request.InheritConsole ? SpawnStdio.Inherit : SpawnStdio.Pipes,
            Experimental = IsMicroVm(request.Policy),
        }), request, service));
    }

    /// <summary>
    /// Starts a contained PowerShell server, which lives as long as its session. For the WSL backend its working
    /// directory may be a path of the container's own.
    /// </summary>
    internal IMxcProcess StartServer(MxcLaunchRequest request)
    {
        RefuseSession(request.Policy);
        if (!WslcPaths.Applies(request.Policy)) return Start(request);
        var inside = request.Process.WorkingDirectory is { } folder && WslcPaths.IsInContainer(folder) ? folder : null;
        if (inside is not null) request = request with { Process = request.Process with { WorkingDirectory = null } };
        return Start(request, (json, _) => WslcServer.Start(request, json,
            inside ?? (WslcPaths.Folder(json) is { } granted ? WslcPaths.Mount(granted) : null), new WslcCalls()));
    }

    /// <summary>A session is a pwsh driven over its standard input, which a microVM does not have.</summary>
    internal static void RefuseSession(MxcPolicy policy)
    {
        if (IsMicroVm(policy))
            throw new MxcException("MxcSessionNotSupported",
                $"A microVM cannot hold a contained PowerShell session, because it takes no input (policy '{policy}', containment). " +
                "Run a command with Invoke-MxcNative or Start-MxcProcess, or use another containment.", "containment", policy);
    }

    private static bool IsMicroVm(MxcPolicy policy) =>
        policy.Containment.Equals("microvm", StringComparison.OrdinalIgnoreCase);

    private static IMxcProcess Start(MxcLaunchRequest request, Func<string, IMxcPolicyService, IMxcProcess> start)
    {
        Check(request);
        var policy = request.Policy;
        var service = MxcServices.Get<IMxcPolicyService>();
        var json = service.ToMxcJson(policy, request.Process);
        if (request.DenialsPath is not null || request.Permissive) json = AddDenialCapture(json, request);

        try
        {
            // Before the launch: what links are there already.
            var links = GuestLinks.Watch(policy);
            var handle = ComThread.Run(() => start(json, service));
            if (links is not null) handle = new LinkGuardedProcess(handle, links);
            ContainerList.Add(handle, request);
            AuditLog.Write(request, service, handle.Id);
            return handle;
        }
        catch (Sdk.MxcException e)
        {
            throw Refused(e, policy);
        }
        catch (Exception e) when (e is DllNotFoundException or BadImageFormatException or EntryPointNotFoundException)
        {
            throw new MxcException("MxcNotAvailable",
                $"Nothing was started under policy '{policy}': MXC's native library could not be loaded from '{ModuleInitializer.MxcLibrary()}': {ContainerFault.Clause(e.Message)}. " +
                "If that file is missing or damaged, install the module again. If its folder is missing too, this copy of the module has no MXC for this system.", null, policy, e);
        }
    }

    internal static MxcException Refused(Sdk.MxcException e, MxcPolicy policy)
    {
        // A sharing violation: the store is a disk that one WSL virtual machine at a time can use.
        if (WslcPaths.Applies(policy) && e.Message.Contains("0x80070020", StringComparison.OrdinalIgnoreCase))
            return new MxcException("MxcWslcStoreBusy",
                $"The WSL container for policy '{policy}' was not started: another one is using the same image store (wslc.storagePath), and MXC runs one " +
                "program at a time from a store. Wait until the other has ended, or give this policy a store of its own with Set-MxcWslcConfig -StoragePath. " +
                $"Sessions do not have this limit. MXC reported: {e.Message}", "wslc.storagePath", policy, e);
        var field = FindField(e.Message);
        var at = field is null || e.Message.Contains(field, StringComparison.Ordinal) ? "" : $" ({field})";
        var (id, what, next) = e.Code switch
        {
            ErrorCode.PolicyValidation or ErrorCode.MalformedRequest =>
                ("MxcPolicyRejected", $"MXC refused policy '{policy}'", $"Correct {field ?? "what it names"} in the policy, and check it with Test-MxcPolicy."),
            ErrorCode.UnsupportedContainment or ErrorCode.BackendUnavailable =>
                ("MxcBackendUnavailable", $"MXC cannot use the containment '{policy.Containment}' of policy '{policy}' here", "Get-MxcBackend shows which this computer has and what the others need."),
            _ => ("MxcLaunchFailed", $"MXC could not run a contained process under policy '{policy}'", field == "process.commandLine"
                ? "Check that the program exists and that the policy grants read access to its folder."
                : "Check the policy with Test-MxcPolicy, and the containment with Get-MxcBackend."),
        };
        return new MxcException(id, $"{what}{at}: {ContainerFault.Clause(e.Message)}. {next}", field, policy, e);
    }

    /// <summary>MXC names the field only in its message text.</summary>
    internal static string? FindField(string message)
    {
        if (UnknownField().Match(message) is { Success: true } u) return u.Groups[1].Value;
        if (message.Contains("contract version", StringComparison.OrdinalIgnoreCase)) return "version";
        if (message.StartsWith("CreateProcess", StringComparison.Ordinal)) return "process.commandLine";
        return FieldPath().Match(message) is { Success: true } m ? m.Value : null;
    }

    [GeneratedRegex(@"Invalid configuration at `([\w.\[\]]+)`")]
    private static partial Regex UnknownField();

    [GeneratedRegex(@"\b(?:process|filesystem|network|ui|processContainer|runtimeConfig|lifecycle|seatbelt|lxc|wslc|microvm|fallback)(?:\.[A-Za-z]+(?:\[\d+\])*)+")]
    private static partial Regex FieldPath();

    private static string AddDenialCapture(string json, MxcLaunchRequest request)
    {
        if (!OperatingSystem.IsWindows() || request.Policy.Containment is not ("process" or "processcontainer"))
            throw new MxcException("MxcDenialCaptureUnavailable",
                $"The command was not started under policy '{request.Policy}': its denials were to be recorded, which MXC does only for the containment 'process' on Windows, not for '{request.Policy.Containment}' here. " +
                "Run it without recording denials, or on Windows with that containment.",
                "processContainer.captureDenials", request.Policy);
        if (request.DenialsPath is null)
            throw new MxcException("MxcDenialsPathRequired", $"Nothing was started under policy '{request.Policy}': a permissive launch must record what the policy would have denied, and the request has no DenialsPath. Set it to the file to write.", null, request.Policy);

        var root = JsonNode.Parse(json)!.AsObject();
        if (root["processContainer"] is not JsonObject section) root["processContainer"] = section = new JsonObject();
        section["captureDenials"] = new JsonObject
        {
            ["mode"] = request.Permissive ? "allow" : "block",
            ["outputPath"] = request.DenialsPath,
        };
        return root.ToJsonString(new JsonSerializerOptions { WriteIndented = false });
    }

    internal static bool IsPowerShell(string commandLine)
    {
        var s = commandLine.TrimStart();
        if (s.Length == 0) return false;
        var quote = s[0] is '"' or '\'' ? s[0] : ' ';
        var end = s.IndexOf(quote, quote == ' ' ? 0 : 1);
        var exe = quote == ' ' ? (end < 0 ? s : s[..end]) : s[1..(end < 0 ? s.Length : end)];
        var name = exe[(exe.LastIndexOfAny(new[] { '/', '\\' }) + 1)..];
        return name.ToLowerInvariant() is "pwsh" or "pwsh.exe" or "powershell" or "powershell.exe";
    }

    public string ResolveContainedPwsh()
    {
        var exe = OperatingSystem.IsWindows() ? "pwsh.exe" : "pwsh";
        if (Environment.GetEnvironmentVariable("MXC_PWSH_PATH") is { Length: > 0 } configured)
        {
            var path = Path.GetFullPath(Directory.Exists(configured) ? Path.Combine(configured, exe) : configured);
            if (IsStoreBuild(path)) throw new MxcException("MxcPwshNotFound", $"MXC_PWSH_PATH names '{configured}', which MXC cannot contain. {StoreRefused}");
            if (File.Exists(path)) return path;
            throw new MxcException("MxcPwshNotFound", $"The PowerShell for containers was not found: MXC_PWSH_PATH names '{configured}', and there is no file '{path}'. " +
                $"Set it to {exe} of a PowerShell 7.4 or later from the MSI or ZIP package, or to its folder, or remove the variable.");
        }

        var candidates = new List<string>();
        var home = Path.GetDirectoryName(typeof(PSObject).Assembly.Location)!;
        if (!IsStoreBuild(home)) candidates.Add(home);
        if (OperatingSystem.IsWindows())
        {
            var root = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles), "PowerShell");
            if (Directory.Exists(root)) candidates.AddRange(Directory.GetDirectories(root).OrderByDescending(d => d, StringComparer.OrdinalIgnoreCase));
        }
        else candidates.Add(OperatingSystem.IsMacOS() ? "/usr/local/microsoft/powershell/7" : "/opt/microsoft/powershell/7");

        return candidates.Select(d => Path.Combine(d, exe)).FirstOrDefault(File.Exists)
            ?? throw new MxcException("MxcPwshNotFound",
                $"No PowerShell that MXC can contain was found{(candidates.Count == 0 ? "" : $": there is no {exe} in {string.Join(", ", candidates.Select(static d => $"'{d}'"))}")}. {StoreRefused}");
    }

    private const string StoreRefused = "MXC refuses the Microsoft Store (MSIX) build. " +
        "Install PowerShell 7.4 or later from the MSI or ZIP package, or set MXC_PWSH_PATH to its pwsh.";

    /// <summary>Known by its folder. The user's pwsh.exe alias for it is in a folder of that name too, below LOCALAPPDATA.</summary>
    private static bool IsStoreBuild(string path)
    {
        if (path.Split(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar).Contains("WindowsApps", StringComparer.OrdinalIgnoreCase)) return true;
        try { return File.ResolveLinkTarget(path, returnFinalTarget: true) is { } target && IsStoreBuild(target.FullName); }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { return false; }    // MXC still refuses it
    }
}
