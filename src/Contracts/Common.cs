using System.Collections.Concurrent;
using System.Management.Automation;
using System.Runtime.CompilerServices;

namespace Microsoft.PowerShell.Mxc;

/// <summary>Marks a generated proxy function. Its session comes from <see cref="MxcProxyModules"/>, not from here.</summary>
[AttributeUsage(AttributeTargets.Class | AttributeTargets.Method)]
public sealed class MxcProxyAttribute : Attribute
{
    public string Module { get; set; } = "";
    public string Command { get; set; } = "";
    public bool NoFusion { get; set; }
    /// <summary>
    /// The contained command is a function without CmdletBinding. It gets no common parameters, and the proxy's
    /// MxcArguments values are sent as positional arguments.
    /// </summary>
    public bool IsSimple { get; set; }
}

/// <summary>What a loaded proxy module is connected to.</summary>
public sealed record MxcProxyBinding(IMxcSession Session, string ModuleName, string ModuleManifestPath);

/// <summary>
/// Links a loaded proxy module to its session. Generated files are cached and shared between sessions, so they
/// cannot name one. A proxy with no binding must throw; it never picks a session by name.
/// </summary>
public static class MxcProxyModules
{
    private static readonly ConditionalWeakTable<PSModuleInfo, MxcProxyBinding> s_bindings = new();

    public static void Bind(PSModuleInfo proxy, MxcProxyBinding binding) => s_bindings.AddOrUpdate(proxy, binding);

    public static MxcProxyBinding? Find(PSModuleInfo? proxy) =>
        proxy is not null && s_bindings.TryGetValue(proxy, out var binding) ? binding : null;
}

/// <summary>Marks a parameter the host resolves to a full path before sending.</summary>
[AttributeUsage(AttributeTargets.Property | AttributeTargets.Field | AttributeTargets.Parameter)]
public sealed class MxcPathAttribute : Attribute { }

/// <summary>A refusal by MXC or by this module. Field names the policy field at fault, when there is one.</summary>
public sealed class MxcException : Exception
{
    public string ErrorId { get; }
    public string? Field { get; }
    public MxcPolicy? Policy { get; }
    public MxcException(string errorId, string message, string? field = null, MxcPolicy? policy = null, Exception? inner = null)
        : base(message, inner) { ErrorId = errorId; Field = field; Policy = policy; }
}

/// <summary>
/// Component wiring. Each component registers its implementation from an IModuleAssemblyInitializer, so
/// components reference only this assembly. Tests may replace a service.
/// </summary>
public static class MxcServices
{
    private static readonly ConcurrentDictionary<Type, object> s_services = new();

    public static void Register<T>(T service) where T : class => s_services[typeof(T)] = service;

    public static T Get<T>() where T : class =>
        s_services.TryGetValue(typeof(T), out var s)
            ? (T)s
            : throw new MxcException("MxcServiceMissing", $"No component provides {typeof(T).Name}. Import Microsoft.PowerShell.Mxc, not one of its assemblies.");
}

/// <summary>A folder whose files the host trusts, so no container may write there (docs/design.md D34).</summary>
/// <param name="Name">What it is, for error messages, such as "the proxy cache".</param>
public sealed record MxcHostFolder(string Name, string Path);

/// <summary>Each component registers the folders it trusts when the module is imported.</summary>
public static class MxcHostFolders
{
    private static readonly ConcurrentDictionary<string, Func<IEnumerable<string>>> s_folders = new();

    /// <param name="path">Called at every check, because the folder can depend on the environment. Null when there is nothing
    /// to protect, such as a program that is not installed. A path that is not absolute counts as writable.</param>
    public static void Register(string name, Func<string?> path) =>
        s_folders[name] = () => path() is { } one ? new[] { one } : Array.Empty<string>();

    /// <summary>For something found by searching several folders: name each one whose files could be picked up.</summary>
    public static void Register(string name, Func<IEnumerable<string>> paths) => s_folders[name] = paths;

    public static IReadOnlyList<MxcHostFolder> All =>
        s_folders.OrderBy(f => f.Key, StringComparer.Ordinal)
            .SelectMany(f => f.Value().Select(path => new MxcHostFolder(f.Key, path))).ToList();
}
