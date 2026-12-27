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
            ThrowTerminatingError(new ErrorRecord(e, e.ErrorId, category, e.Policy ?? target));
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            ThrowTerminatingError(new ErrorRecord(e, "MxcProxyFileError", ErrorCategory.ReadError, target));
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
            if (!provider.Name.Equals("FileSystem", StringComparison.OrdinalIgnoreCase)) throw new MxcException("MxcModuleNotFound", $"'{name}' is not a file system path.");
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
            var shipped = ProxyCache.TryReadMetadata(Path.Combine(module.Base, ModuleSource.ShippedFolder), module.FilesHash, inputs.LanguageMode);
            if (shipped is not null) WriteVerbose($"{module.Name}: using the metadata shipped with the module.");
            return shipped ?? QueryMetadata(session, module);
        }, opening);
    }

    private protected LockedEntry Open(ModuleSource module, ProxyKeyInputs inputs, MxcPolicy policy, Func<string> metadata, OpeningEntry? opening = null)
    {
        var key = inputs.ComputeKey();
        var folder = ProxyCache.FolderFor(module, key);
        if ((opening is not null ? opening.Take() : ProxyCache.TryOpen(folder, key, out var found) ? found : null) is { } hit) { WriteVerbose($"{module.Name}: proxy loaded from {folder}."); return hit; }
        // Before the container is asked for anything.
        CacheLinks.RefuseAbove(folder);
        string? json = null;
        if (CacheLinks.Find(folder) is { } link)
            WriteWarning($"{module.Name}: the cached proxy is not used, because {link} is a link. It is generated again without the link.");
        else if (Directory.Exists(folder))
        {
            WriteWarning($"{module.Name}: the cached proxy was changed or damaged, so it is generated again.");
            json = ProxyCache.TryReadMetadata(folder, inputs.FilesHash, inputs.LanguageMode);
        }
        ProxyCache.Write(folder, module, json ?? metadata(), inputs, policy.ToString());
        return ProxyCache.TryOpen(folder, key, out var written) ? written : throw new MxcException("MxcProxyDamaged", $"The proxy written to {folder} could not be read back.");
    }
}
