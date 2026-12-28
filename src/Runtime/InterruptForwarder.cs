using System.Globalization;
using System.Runtime.InteropServices;

namespace Microsoft.PowerShell.Mxc.Runtime;

/// <summary>
/// Ctrl+C for a contained program that has this console. Bubblewrap gives the container a session of its own, so that it
/// cannot type into the terminal. The terminal's SIGINT then reaches only this process, which passes it on to the
/// processes that the terminal would have signalled.
/// </summary>
internal static class InterruptForwarder
{
    private const int SigInt = 2;       // the same number in every Linux architecture

    /// <summary>Forwards until the result is disposed. Null where the container gets Ctrl+C from the console itself.</summary>
    internal static IDisposable? Attach(IMxcProcess process) => !OperatingSystem.IsLinux() ? null
        // What this process does with the signal is for its other handlers: Cancel stays as it is.
        : PosixSignalRegistration.Create(PosixSignal.SIGINT, _ => Interrupt(process));

    private static void Interrupt(IMxcProcess process)
    {
        try
        {
            if (process.HasExited) return;
            foreach (var target in Targets(process.Id, "/proc")) _ = kill(target, SigInt);
        }
        catch (Exception) { /* This is a signal thread, where any exception would end the host. */ }
    }

    private readonly record struct Entry(int Id, int Parent, int Group);

    /// <summary>
    /// The process group of the container without its two helpers: its first process, which is bubblewrap's, and the
    /// "sh -c" that runs the command line. The container ends with either. As with a terminal, a process that has left
    /// the group is not interrupted. A process that starts while this runs can be missed.
    /// </summary>
    internal static List<int> Targets(int id, string proc)
    {
        var all = new List<Entry>();
        foreach (var folder in Directory.EnumerateDirectories(proc))
            if (int.TryParse(Path.GetFileName(folder), NumberStyles.None, CultureInfo.InvariantCulture, out var pid) && Read(proc, pid) is { } entry)
                all.Add(entry);

        // The first process below ours that is number 1 in a process namespace of its own.
        var below = new Queue<int>(new[] { id });
        var first = 0;
        while (first == 0 && below.TryDequeue(out var parent))
            foreach (var child in all.Where(e => e.Parent == parent))
            {
                // Only a group that the container's first process leads is sure to have nobody else in it.
                if (NumberInside(proc, child.Id) == 1) { if (child.Group != child.Id) return new(); first = child.Id; break; }
                below.Enqueue(child.Id);
            }
        return first == 0 ? new() : all.Where(e => e.Group == first && e.Id != first && !IsWrapper(proc, e, first)).Select(e => e.Id).ToList();
    }

    private static Entry? Read(string proc, int id)
    {
        // "id (name) state parent group …". The name is the program's choice and can hold anything, also a parenthesis.
        if (Text(proc, id, "stat") is not { } stat) return null;
        var fields = stat[(stat.LastIndexOf(')') + 1)..].Split(' ', StringSplitOptions.RemoveEmptyEntries);
        return fields.Length > 2 && int.TryParse(fields[1], out var parent) && int.TryParse(fields[2], out var group) ? new Entry(id, parent, group) : null;
    }

    /// <summary>The process's own number in the innermost namespace, or 0 when it is in the one that /proc shows.</summary>
    private static int NumberInside(string proc, int id)
    {
        var line = Text(proc, id, "status")?.Split('\n').FirstOrDefault(l => l.StartsWith("NSpid:", StringComparison.Ordinal));
        var numbers = line?["NSpid:".Length..].Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries);
        return numbers is { Length: > 1 } && int.TryParse(numbers[^1], out var number) ? number : 0;
    }

    /// <summary>Some shells become the program instead of starting it. Then this process is the program.</summary>
    private static bool IsWrapper(string proc, Entry entry, int first) =>
        entry.Parent == first && NumberInside(proc, entry.Id) == 2 && Text(proc, entry.Id, "cmdline")?.StartsWith("sh\0-c\0", StringComparison.Ordinal) == true;

    /// <summary>Null when the process has gone.</summary>
    private static string? Text(string proc, int id, string file)
    {
        try { return File.ReadAllText(Path.Combine(proc, id.ToString(CultureInfo.InvariantCulture), file)); }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { return null; }
    }

    [DllImport("libc", EntryPoint = "kill")]
    private static extern int kill(int pid, int signal);
}
