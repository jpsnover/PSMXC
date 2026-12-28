using System.Diagnostics;
using System.Net.Sockets;
using System.Runtime.Versioning;
using System.Text;

namespace Microsoft.PowerShell.Mxc.Runtime;

/// <summary>
/// Records each launch with its policy hash: the "Windows PowerShell" event log on Windows, syslog elsewhere.
/// Arguments are never recorded, because they can carry secrets. A log that cannot be written never fails a launch.
/// </summary>
internal static class AuditLog
{
    private const int EventId = 4200;

    // Only for tests, which collect the records, and make the log unreachable. Nothing a user can set turns auditing off.
    internal static Action<string> Writer { get; set; } = WriteToOperatingSystem;
    internal static string SyslogPath { get; set; } = OperatingSystem.IsMacOS() ? "/var/run/syslog" : "/dev/log";

    /// <summary>Records a process that has started. Never throws.</summary>
    internal static void Write(MxcLaunchRequest request, IMxcPolicyService policies, int processId)
    {
        var policy = request.Policy;
        var hash = "-";
        try { hash = policies.GetHash(policy); }
        catch (Exception e)
        {
            Report($"The policy '{policy}' of the MXC launch could not be hashed for the system log: {ContainerFault.Clause(e.Message)}. The record has no hash. Check the policy with Test-MxcPolicy.");
        }
        try
        {
            Writer($"MXC launch: kind={Clean(request.Kind ?? "-")} policy=\"{Clean(policy.Name ?? "")}\" hash={hash} containment={Clean(policy.Containment)}" +
                   $" pid={processId} executable=\"{Clean(request.Executable ?? "-")}\"" + (request.Permissive ? " permissive=true" : "") +
                   (request.AllowUnenforced ? " allowUnenforced=true" : ""));
        }
        catch (Exception e)
        {
            Report($"The MXC launch under policy '{policy}' (process {processId}) could not be written to the system log: {ContainerFault.Clause(e.Message)}. " +
                $"The container runs, and there is no record of it. Check that {(OperatingSystem.IsWindows() ? "you can write to the 'Windows PowerShell' event log" : $"a system log listens at '{SyslogPath}'")}.");
        }

        // The container runs already, and only the caller of Start can end it. So this must not keep it from them.
        void Report(string text)
        {
            try { request.AuditFailed?.Invoke(text); }
            catch (Exception) { /* The warning is what failed, so there is nowhere left to say it. */ }
        }
    }

    private static string Clean(string value) =>
        new(value.Select(c => char.IsControl(c) || c == '"' ? '?' : c).ToArray());

    private static void WriteToOperatingSystem(string message)
    {
        if (OperatingSystem.IsWindows()) WriteEvent(message);
        else WriteSyslog(message);
    }

    // The "PowerShell" source is registered by Windows and writable without elevation.
    [SupportedOSPlatform("windows")]
    private static void WriteEvent(string message) =>
        EventLog.WriteEntry("PowerShell", message, EventLogEntryType.Information, EventId);

    private static void WriteSyslog(string message)
    {
        using var socket = new Socket(AddressFamily.Unix, SocketType.Dgram, ProtocolType.Unspecified) { Blocking = false };
        // <14> is facility "user", severity "informational".
        var datagram = Encoding.UTF8.GetBytes($"<14>powershell-mxc[{Environment.ProcessId}]: {message}");
        socket.SendTo(datagram, new UnixDomainSocketEndPoint(SyslogPath));
    }
}
