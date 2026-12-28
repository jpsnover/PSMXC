using System.Management.Automation;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Runtime.Loader;

namespace Microsoft.PowerShell.Mxc.Runtime;

public sealed class ModuleInitializer : IModuleAssemblyInitializer, IModuleAssemblyCleanup
{
    private static readonly MxcSessionService s_sessions = new();
    internal static MxcSessionService Sessions => s_sessions;
    private static int s_done;

    public void OnRemove(PSModuleInfo psModuleInfo) 
    {
        WarmPool.Clear();
        s_sessions.DisposeAll();
    }

    public void OnImport()
    {
        if (Interlocked.Exchange(ref s_done, 1) != 0) return;
        AssemblyLoadContext.Default.ResolvingUnmanagedDll += ResolveMxc;
        // The next PowerShell runs what is in these, uncontained (docs/design.md D34).
        MxcHostFolders.Register("this module's own folder", static () => Path.GetDirectoryName(typeof(ModuleInitializer).Assembly.Location)!);
        MxcHostFolders.Register("PowerShell's own folder", static () => s_home);
        // One container could otherwise replace it for all others. Where it is a link, both folders count.
        MxcHostFolders.Register("the folder of the PowerShell that containers start", static () => ContainedHome(real: false));
        MxcHostFolders.Register("the folder the PowerShell that containers start is linked to", static () => ContainedHome(real: true));
        MxcServices.Register<IMxcLauncher>(new MxcLauncher());
        MxcServices.Register<IMxcRemotingService>(new MxcRemotingService());
        MxcServices.Register<IMxcSessionService>(s_sessions);
    }

    private static readonly string s_home = Path.GetDirectoryName(typeof(PSObject).Assembly.Location)!;

    /// <returns>Null when there is none, or when it is a folder that is registered already.</returns>
    private static string? ContainedHome(bool real)
    {
        try
        {
            var pwsh = MxcServices.Get<IMxcLauncher>().ResolveContainedPwsh();
            if (real)
            {
                if (File.ResolveLinkTarget(pwsh, returnFinalTarget: true) is not { } target) return null;
                pwsh = target.FullName;
            }
            var home = Path.GetDirectoryName(pwsh)!;
            return home == s_home ? null : home;
        }
        catch (Exception e) when (e is MxcException or IOException or UnauthorizedAccessException) { return null; }   // a launch that needs it fails anyway
    }

    /// <summary>pwsh does not probe runtimes/&lt;rid&gt;/native, which is where the SDK package keeps its library.</summary>
    private static IntPtr ResolveMxc(Assembly assembly, string name)
    {
        if (name != "mxc_ffi") return IntPtr.Zero;
        var path = MxcLibrary();
        return File.Exists(path) ? NativeLibrary.Load(path) : IntPtr.Zero;
    }

    /// <summary>Where MXC's native library for this system must be.</summary>
    internal static string MxcLibrary()
    {
        var (os, file) = OperatingSystem.IsWindows() ? ("win", "mxc_ffi.dll")
            : OperatingSystem.IsMacOS() ? ("osx", "libmxc_ffi.dylib") : ("linux", "libmxc_ffi.so");
        var arch = RuntimeInformation.ProcessArchitecture.ToString().ToLowerInvariant();
        return Path.Combine(Path.GetDirectoryName(typeof(ModuleInitializer).Assembly.Location)!, "runtimes", $"{os}-{arch}", "native", file);
    }
}
