using System.Management.Automation;
using System.Reflection;
using Microsoft.PowerShell.Mxc.ProxyGeneration;

namespace Microsoft.PowerShell.Mxc;

/// <summary>Shared parts of the proxy cmdlets.</summary>
public abstract class ProxyCmdletBase : PSCmdlet
{
    // The informational version carries a commit hash after a space or plus sign.
    private protected static string EngineVersion { get; } =
        typeof(PSObject).Assembly.GetCustomAttribute<AssemblyInformationalVersionAttribute>()?.InformationalVersion.Split(' ', '+')[0] ?? typeof(PSObject).Assembly.GetName().Version!.ToString();

    /// <summary>Turns a refusal into a terminating error with a stable id and the policy as its target.</summary>
    private protected void Guard(object? target, Action action)
    {
        try { action(); }
        catch (MxcException e)
        {
            var category = e.ErrorId switch
            {
                "MxcModuleNotFound" => ErrorCategory.ObjectNotFound,
                "MxcMetadataInvalid" or "MxcProxyRefused" or "MxcUnsafeXml" or "MxcManifestInvalid" or "MxcManifestKeyInvalid" => ErrorCategory.InvalidData,
                "MxcReservedCommandName" => ErrorCategory.ResourceExists,
                "MxcServiceMissing" => ErrorCategory.NotInstalled,
                _ => ErrorCategory.SecurityError,
            };
            var record = new ErrorRecord(e, e.ErrorId, category, e.Policy ?? target);
            if (e.Policy is not null && e.Field is { } field && !e.Message.Contains(field, StringComparison.Ordinal)) record.ErrorDetails = new ErrorDetails($"{e.Message} (policy field: {field})");
            ThrowTerminatingError(record);
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            var what = target switch { string s => " " + s, string[] { Length: > 0 } many => " " + string.Join(", ", many), _ => "" };
            var error = new MxcException("MxcProxyFileError", $"{MyInvocation.MyCommand.Name}{what} stopped, because a file or folder can't be used: {Names.Clause(e.Message)}. Check that it exists, that you have access to it and that no other program has it open.", inner: e);
            ThrowTerminatingError(new ErrorRecord(error, error.ErrorId, ErrorCategory.ReadError, target));
        }
    }

    private protected ModuleSource ResolveModule(string name, Version? minimum = null, Version? maximum = null, Version? required = null)
    {
        string? path = null;
        // Same rule as Import-Module: a name with a separator, or a rooted or dotted one, is a path.
        if (name.Contains('/') || name.Contains('\\') || name is "." or ".." || Path.IsPathRooted(name)
            || name.EndsWith(".psd1", StringComparison.OrdinalIgnoreCase) || name.EndsWith(".psm1", StringComparison.OrdinalIgnoreCase) || name.EndsWith(".dll", StringComparison.OrdinalIgnoreCase))
        {
            path = SessionState.Path.GetUnresolvedProviderPathFromPSPath(name, out var provider, out _);
            if (!provider.Name.Equals("FileSystem", StringComparison.OrdinalIgnoreCase)) throw new MxcException("MxcModuleNotFound", $"No module was found at '{name}': it is a path of the {provider.Name} provider. Give the path of a module's folder or file in the file system.");
        }
        return ModuleSource.Resolve(name, path, Environment.GetEnvironmentVariable("PSModulePath"), minimum, maximum, required);
    }

    /// <summary>Asks the container for the metadata of a module it has been told about.</summary>
    private protected string QueryMetadata(IMxcSession session, ModuleSource module)
    {
        WriteVerbose($"{module.Name}: no cached proxy fits; asking the module in its container.");
        return session.GetModuleMetadataJson(module.Path);
    }

    private protected static ProxyKeyInputs KeyInputs(ModuleSource module, MxcPolicy policy)
    {
        var side = policy.Sidecar;
        return new ProxyKeyInputs(module.FilesHash, MxcServices.Get<IMxcPolicyService>().GetHash(policy), side.LanguageMode.ToString(), side.EndpointLanguageMode.ToString(), EngineVersion);
    }

    private protected LockedEntry GetEntry(ModuleSource module, ProxyKeyInputs inputs, MxcPolicy policy, IMxcSession session, OpeningEntry opening)
    {
        return Open(module, inputs, policy, () =>
        {
            var folder = Path.Combine(module.Base, ModuleSource.ShippedFolder);
            var shipped = ProxyCache.ReadMetadata(folder, module.FilesHash, inputs.LanguageMode, out var why);
            if (shipped is not null) WriteVerbose($"{module.Name}: using the metadata shipped with the module.");
            else if (Directory.Exists(folder)) WriteWarning($"{module.Name}: the proxy shipped in {folder} is not used, because {why}. The module is asked in its container instead.");
            return shipped ?? QueryMetadata(session, module);
        }, opening);
    }

    private protected LockedEntry Open(ModuleSource module, ProxyKeyInputs inputs, MxcPolicy policy, Func<string> metadata, OpeningEntry? opening = null)
    {
        var key = inputs.ComputeKey();
        var folder = ProxyCache.FolderFor(module, key);
        string why;
        LockedEntry? hit;
        if (opening is not null) hit = opening.Take(out why); else ProxyCache.TryOpen(folder, key, out hit, out why);
        if (hit is not null) { WriteVerbose($"{module.Name}: proxy loaded from {folder}."); return hit; }
        // Before the container is asked for anything.
        CacheLinks.RefuseAbove(folder);
        string? json = null;
        if (CacheLinks.Find(folder) is { } link)
            WriteWarning($"{module.Name}: the cached proxy is not used, because {link} is a link. It is generated again without the link.");
        else if (Directory.Exists(folder))
        {
            WriteWarning($"{module.Name}: the cached proxy in {folder} is not used, because {why}. It is generated again.");
            json = ProxyCache.TryReadMetadata(folder, inputs.FilesHash, inputs.LanguageMode);
        }
        ProxyCache.Write(folder, module, json ?? metadata(), inputs, policy.ToString());
        return ProxyCache.TryOpen(folder, key, out var written, out why) ? written
            : throw new MxcException("MxcProxyDamaged", $"{module.Name} can't be used: its proxy was written to {folder}, but can't be read back, because {why}. Check whether another program, such as a virus scanner, changes files in {ProxyCache.Root}.");
    }
}
