namespace Microsoft.PowerShell.Mxc.Runtime;

/// <summary>
/// MXC reaches WSL containers through COM objects that only a thread of the multithreaded apartment may use. The thread
/// that pwsh runs commands on is in a single-threaded one on Windows, and there a program's exit code was lost (t/105).
/// </summary>
internal static class ComThread
{
    /// <summary>Runs the call on a pool thread when this thread can't make it, and waits for it.</summary>
    internal static T Run<T>(Func<T> call) =>
        Thread.CurrentThread.GetApartmentState() == ApartmentState.STA ? Task.Run(call).GetAwaiter().GetResult() : call();

    internal static void Run(Action call) => Run(() => { call(); return true; });
}
