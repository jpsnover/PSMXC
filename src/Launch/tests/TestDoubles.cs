// TEST CODE ONLY. These doubles start real, UNCONTAINED processes so that the Launch cmdlets' own behaviour can be
// tested without MXC. Nothing here is compiled into the module.
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Management.Automation;
using System.Management.Automation.Host;
using System.Management.Automation.Runspaces;
using System.Reflection;
using System.Threading;
using System.Threading.Tasks;
using Microsoft.PowerShell.Mxc;

namespace MxcLaunchTests
{
    public sealed class TestPolicyService : IMxcPolicyService
    {
        public readonly Dictionary<string, MxcPolicy> Named = new Dictionary<string, MxcPolicy>();

        public MxcPolicy Resolve(object policy, SessionState sessionState)
        {
            if (policy is MxcPolicy p) return p;
            MxcPolicy found;
            if (policy is string name && Named.TryGetValue(name, out found)) return found;
            throw new MxcException("MxcPolicyNotFound", "No policy named '" + policy + "'.");
        }

        public MxcPolicy ResolveMachine(string nameOrPath) { throw new NotSupportedException(); }
        public string ToMxcJson(MxcPolicy policy, MxcProcessSpec process) { throw new NotSupportedException(); }

        public string GetHash(MxcPolicy policy)
        {
            var text = policy.Name + "|" + string.Join(";", policy.ReadOnlyPaths) + "|" + string.Join(";", policy.ReadWritePaths);
            return Convert.ToHexString(System.Security.Cryptography.SHA256.HashData(System.Text.Encoding.UTF8.GetBytes(text))).ToLowerInvariant();
        }

        public IReadOnlyList<MxcEnforcementGap> GetEnforcementGaps(MxcPolicy policy) { return new MxcEnforcementGap[0]; }

        public IReadOnlyDictionary<string, string> FilterEnvironment(MxcPolicy policy, IReadOnlyDictionary<string, string> environment)
        {
            var comparer = OperatingSystem.IsWindows() ? StringComparer.OrdinalIgnoreCase : StringComparer.Ordinal;
            var deny = policy.Sidecar.EnvironmentDeny.Select(d => WildcardPattern.Get(d, WildcardOptions.IgnoreCase)).ToList();
            return environment.Where(kv => !deny.Any(d => d.IsMatch(kv.Key))).ToDictionary(kv => kv.Key, kv => kv.Value, comparer);
        }

        public bool IsPathGranted(MxcPolicy policy, string fullPath, bool write)
        {
            var comparison = OperatingSystem.IsWindows() ? StringComparison.OrdinalIgnoreCase : StringComparison.Ordinal;
            Func<string, bool> under = root =>
            {
                var trimmed = root.TrimEnd(Path.DirectorySeparatorChar);
                return fullPath.Equals(trimmed, comparison) || fullPath.StartsWith(trimmed + Path.DirectorySeparatorChar, comparison);
            };
            if (policy.DeniedPaths.Any(under)) return false;
            return policy.ReadWritePaths.Any(under) || (!write && policy.ReadOnlyPaths.Any(under));
        }

        public MxcPolicy Intersect(MxcPolicy left, MxcPolicy right) { throw new NotSupportedException(); }
        public IReadOnlyList<MxcDenial> ReadDenials(string json) { throw new NotSupportedException(); }
    }

    public sealed class TestProcess : IMxcProcess
    {
        private readonly Process _process;
        private readonly bool _redirected;
        public readonly List<MxcDenial> Denials = new List<MxcDenial>();
        public bool Disposed;
        public bool Killed;
        public MxcException DenialFailure;

        public TestProcess(Process process, bool redirected) { _process = process; _redirected = redirected; Id = process.Id; }

        public int Id { get; private set; }
        public Process Process { get { return _process; } }
        public Stream StandardInput { get { return _redirected ? _process.StandardInput.BaseStream : null; } }
        public Stream StandardOutput { get { return _redirected ? _process.StandardOutput.BaseStream : null; } }
        public Stream StandardError { get { return _redirected ? _process.StandardError.BaseStream : null; } }
        public bool HasExited { get { return _process.HasExited; } }

        public async Task<int> WaitForExitAsync(CancellationToken cancellationToken)
        {
            await _process.WaitForExitAsync(cancellationToken).ConfigureAwait(false);
            return _process.ExitCode;
        }

        public void Kill()
        {
            Killed = true;
            try { _process.Kill(true); }
            catch (InvalidOperationException) { }
        }

        public IReadOnlyList<MxcDenial> GetDenials() { if (DenialFailure != null) throw DenialFailure; return Denials; }
        public void Dispose() { Disposed = true; }
    }

    public sealed class TestLauncher : IMxcLauncher
    {
        public readonly List<MxcLaunchRequest> Requests = new List<MxcLaunchRequest>();
        public readonly List<TestProcess> Processes = new List<TestProcess>();
        public readonly List<MxcDenial> Denials = new List<MxcDenial>();
        public MxcException Refusal;
        public string Pwsh;
        /// <summary>What the launcher could not record, told to the caller as the real one tells it.</summary>
        public string AuditFailure;
        /// <summary>
        /// A command line run in place of the request's, with the test's own environment, where the request names a
        /// program of a Linux container and so nothing here could run it.
        /// </summary>
        public string StandIn;

        public string ResolveContainedPwsh() { return Pwsh; }

        public IMxcProcess Start(MxcLaunchRequest request)
        {
            Requests.Add(request);
            if (Refusal != null) throw Refusal;
            var process = Run(request, !request.InheritConsole, StandIn);
            if (AuditFailure != null) request.AuditFailed(AuditFailure);
            var started = new TestProcess(process, !request.InheritConsole);
            started.Denials.AddRange(Denials);
            Processes.Add(started);
            return started;
        }

        // Interprets the command line as the real backends do: CreateProcess on Windows, sh -c elsewhere.
        internal static Process Run(MxcLaunchRequest request, bool redirect, string standIn = null)
        {
            var info = new ProcessStartInfo { UseShellExecute = false, WorkingDirectory = request.Process.WorkingDirectory };
            var line = standIn ?? request.Process.CommandLine;
            if (OperatingSystem.IsWindows())
            {
                var end = line.IndexOf('"', 1);
                info.FileName = line.Substring(1, end - 1);
                info.Arguments = line.Substring(end + 1).TrimStart();
            }
            else
            {
                info.FileName = "/bin/sh";
                info.ArgumentList.Add("-c");
                info.ArgumentList.Add(line);
            }
            if (standIn == null)
            {
                info.Environment.Clear();
                foreach (var kv in request.Process.Environment) info.Environment[kv.Key] = kv.Value;
            }
            info.RedirectStandardInput = info.RedirectStandardOutput = info.RedirectStandardError = redirect;
            return System.Diagnostics.Process.Start(info);
        }
    }

    public sealed class TestRemoting : IMxcRemotingService
    {
        public readonly List<MxcLaunchRequest> Requests = new List<MxcLaunchRequest>();
        public readonly List<TestProcess> Processes = new List<TestProcess>();
        public readonly List<Runspace> Runspaces = new List<Runspace>();
        public readonly List<MxcDenial> Denials = new List<MxcDenial>();
        public MxcException Refusal;
        public MxcException DenialFailure;
        public string AuditFailure;
        /// <summary>Run in each new session before the caller gets it, to stage what a container could already hold.</summary>
        public string Arrange;

        public Runspace OpenRunspace(MxcLaunchRequest request, PSHost host, Action<IMxcProcess> started, CancellationToken cancellationToken)
        {
            Requests.Add(request);
            if (Refusal != null) throw Refusal;
            if (AuditFailure != null) request.AuditFailed(AuditFailure);
            const BindingFlags Any = BindingFlags.Instance | BindingFlags.Public | BindingFlags.NonPublic;
            var type = typeof(PSObject).Assembly.GetType("System.Management.Automation.Runspaces.NewProcessConnectionInfo");
            var info = (RunspaceConnectionInfo)Activator.CreateInstance(type, Any, null, new object[] { null }, null);
            var instance = new PowerShellProcessInstance();
            var start = instance.Process.StartInfo;
            start.Environment.Clear();
            foreach (var kv in request.Process.Environment) start.Environment[kv.Key] = kv.Value;
            start.WorkingDirectory = request.Process.WorkingDirectory;
            type.GetProperty("Process", Any).SetValue(info, instance);

            var runspace = RunspaceFactory.CreateRunspace(info, host, TypeTable.LoadDefaultTypeFiles());
            runspace.Open();
            if (Arrange != null)
                using (var shell = System.Management.Automation.PowerShell.Create())
                {
                    shell.Runspace = runspace;
                    shell.AddScript(Arrange);
                    shell.Invoke();
                }
            var process = new TestProcess(instance.Process, false);
            process.Denials.AddRange(Denials);
            process.DenialFailure = DenialFailure;
            Processes.Add(process);
            Runspaces.Add(runspace);
            runspace.StateChanged += (s, e) =>
            {
                if (e.RunspaceStateInfo.State == RunspaceState.Closed || e.RunspaceStateInfo.State == RunspaceState.Broken)
                {
                    process.Kill();
                    instance.Process.WaitForExit();
                }
            };
            if (started != null) started(process);
            return runspace;
        }
    }
}
