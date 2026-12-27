using System.Management.Automation;

namespace Microsoft.PowerShell.Mxc.ProxyGeneration;

/// <summary>Names the proxy cache as a folder whose files the host trusts (design D34).</summary>
public sealed class ModuleInitializer : IModuleAssemblyInitializer
{
    public void OnImport() => MxcHostFolders.Register("the proxy cache", static () => ProxyCache.Root);
}
