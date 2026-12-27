# Dot-sourced by the Proxy tests: test doubles for the services other components provide, and small module builders.
# The doubles live only here. Nothing in the shipped module can replace a container with them.
Import-Module $env:MXC_TEST_MODULE
# The shipped service, for tests that must not trust a double.
$script:RealPolicies = [Microsoft.PowerShell.Mxc.MxcServices]::Get[Microsoft.PowerShell.Mxc.IMxcPolicyService]()
$script:TestRoot = Join-Path ([IO.Path]::GetTempPath()) "mxcproxy-$([guid]::NewGuid().ToString('n').Substring(0, 8))"
$null = New-Item -ItemType Directory $TestRoot
# The cache follows these, so no test touches the user's real one.
if ($IsWindows) { $env:LOCALAPPDATA = Join-Path $TestRoot cache } else { $env:XDG_CACHE_HOME = Join-Path $TestRoot cache; $env:HOME = $TestRoot }

$contracts = [Microsoft.PowerShell.Mxc.MxcPolicy].Assembly.Location
$source = @'
using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Management.Automation;
using System.Threading;
using System.Threading.Tasks;
using Microsoft.PowerShell.Mxc;

namespace MxcProxyTest {
    public class FakePolicies : IMxcPolicyService {
        public Dictionary<string, MxcPolicy> User = new(StringComparer.OrdinalIgnoreCase), Machine = new(StringComparer.OrdinalIgnoreCase);
        public List<MxcEnforcementGap> Gaps = new();
        public MxcPolicy Resolve(object policy, SessionState s) {
            if (policy is PSObject o) policy = o.BaseObject;
            if (policy is MxcPolicy p) return p;
            var name = (string)policy;
            if (User.TryGetValue(name, out var u)) return u;
            if (File.Exists(name)) return new MxcPolicy { Name = Path.GetFileNameWithoutExtension(name), ReadOnlyPaths = { "file:" + File.ReadAllText(name).Trim() } };
            throw new MxcException("MxcPolicyNotFound", name);
        }
        public MxcPolicy ResolveMachine(string name) => Machine.TryGetValue(name, out var m) ? m : throw new MxcException("MxcPolicyNotFound", name);
        public string ToMxcJson(MxcPolicy policy, MxcProcessSpec process) => "{}";
        public string GetHash(MxcPolicy p) => string.Join("|", p.ReadOnlyPaths.OrderBy(x => x, StringComparer.Ordinal)) + "/" + string.Join("|", p.ReadWritePaths.OrderBy(x => x, StringComparer.Ordinal))
            + "/" + p.EgressDefaultAllow + "/" + p.Sidecar.LanguageMode + "/" + p.Sidecar.EndpointLanguageMode + "/" + p.Sidecar.StateSync + "/" + string.Join("|", p.Sidecar.EnvironmentBackflow);
        public IReadOnlyList<MxcEnforcementGap> GetEnforcementGaps(MxcPolicy policy) => Gaps;
        public IReadOnlyDictionary<string, string> FilterEnvironment(MxcPolicy policy, IReadOnlyDictionary<string, string> e) => e;
        public bool IsPathGranted(MxcPolicy p, string path, bool write) =>
            (write ? p.ReadWritePaths : p.ReadOnlyPaths.Concat(p.ReadWritePaths)).Any(g => path.StartsWith(g, StringComparison.OrdinalIgnoreCase));
        // Policy tests the real rule, links and renames included; HostFolder.Tests.ps1 here uses it.
        public MxcHostFolder FindWritableHostFolder(MxcPolicy p) => MxcHostFolders.All.FirstOrDefault(f => p.ReadWritePaths.Any(g => (f.Path + Path.DirectorySeparatorChar).StartsWith(g + Path.DirectorySeparatorChar, StringComparison.OrdinalIgnoreCase)));
        public MxcPolicy Intersect(MxcPolicy a, MxcPolicy b) {
            var r = new MxcPolicy { Name = a.Name + "&" + b.Name, EgressDefaultAllow = a.EgressDefaultAllow && b.EgressDefaultAllow, UiDisable = a.UiDisable || b.UiDisable, Sidecar = a.Sidecar.Clone() };
            r.ReadOnlyPaths.AddRange(a.ReadOnlyPaths.Union(b.ReadOnlyPaths));   // enough to see that both took part
            r.ReadWritePaths.AddRange(a.ReadWritePaths.Intersect(b.ReadWritePaths));
            if ((int)b.Sidecar.LanguageMode != 0 && a.Sidecar.LanguageMode == PSLanguageMode.FullLanguage) r.Sidecar.LanguageMode = b.Sidecar.LanguageMode;
            return r;
        }
        public IReadOnlyList<MxcDenial> ReadDenials(string json) => Array.Empty<MxcDenial>();
    }

    public class FakeSession : IMxcSession {
        static int s_next;
        public FakeSessions Owner;
        public string Id { get; } = "s" + Interlocked.Increment(ref s_next);
        public string Name => Policy.Name;
        public MxcPolicy Policy { get; set; }
        public string PolicyHash;
        public MxcSessionOptions Options { get; set; }
        public MxcSessionState State { get; set; }
        public int? ProcessId => null;
        public int Starts, MetadataQueries, DynamicQueries, CompletionQueries;
        public List<string> Modules = new();
        public Dictionary<string, IReadOnlyList<MxcComputedMember>> Computed = new();
        public Dictionary<string, string> Metadata => Owner.Metadata;
        public string DynamicJson = "[]", CompletionJson = "[]";
        public Exception QueryError;
        public IReadOnlyList<MxcParameter> LastBound;
        public void EnsureStarted() { if (State == MxcSessionState.NotStarted) { Interlocked.Increment(ref Starts); State = MxcSessionState.Open; } }
        public void AddModule(string path, IReadOnlyList<MxcComputedMember> computed = null) { if (!Modules.Contains(path)) Modules.Add(path); Computed[path] = computed; }
        public void RemoveModule(string path) => Modules.Remove(path);
        public string GetModuleMetadataJson(string path) { EnsureStarted(); MetadataQueries++; return Metadata[Path.GetFileNameWithoutExtension(path)]; }
        public string GetDynamicParametersJson(string path, string command, IReadOnlyList<MxcParameter> bound) { EnsureStarted(); DynamicQueries++; LastBound = bound; if (QueryError != null) throw QueryError; return DynamicJson; }
        public string CompleteArgumentJson(string path, string command, string parameter, string word, IReadOnlyList<MxcParameter> bound) { EnsureStarted(); CompletionQueries++; if (QueryError != null) throw QueryError; return CompletionJson; }
        public IMxcInvocation Invoke(IReadOnlyList<MxcStage> stages, MxcInvocationContext context) => throw new NotSupportedException();
        public void Dispose() { State = MxcSessionState.Closed; Owner.All.Remove(this); }
        public override string ToString() => $"{Name} (Fake, {Options.LanguageMode}, {(State == MxcSessionState.NotStarted ? "not started" : State.ToString())})";
    }

    public class FakeSessions : IMxcSessionService {
        public Dictionary<string, string> Metadata = new(StringComparer.OrdinalIgnoreCase);
        public List<FakeSession> All = new(), Ever = new();
        public IReadOnlyList<IMxcSession> Sessions => All.ToList<IMxcSession>();
        public IMxcSession GetOrCreate(MxcPolicy policy, MxcSessionOptions o) {
            // Once per call, as the real service does: an import is measured with this double.
            var hash = MxcServices.Get<IMxcPolicyService>().GetHash(policy);
            var s = o.Dedicated ? null : All.FirstOrDefault(x => !x.Options.Dedicated && x.Options.LanguageMode == o.LanguageMode && x.Options.EndpointLanguageMode == o.EndpointLanguageMode && x.PolicyHash == hash);
            if (s == null) { s = new FakeSession { Policy = policy, PolicyHash = hash, Options = o, Owner = this }; All.Add(s); Ever.Add(s); }
            return s;
        }
    }

    public class FakeLauncher : IMxcLauncher {
        public IMxcProcess Start(MxcLaunchRequest request) => throw new NotSupportedException();
        public string ResolveContainedPwsh() => Path.Combine(AppContext.BaseDirectory, "pwsh");
    }
}
'@
$invoker = @'

namespace Microsoft.PowerShell.Mxc {
    // Stands in for Fusion's class when that component is not built.
    public class MxcProxyInvoker : IDisposable {
        PSCmdlet _c; System.Collections.IDictionary _b;
        public static MxcProxyInvoker Begin(PSCmdlet c, System.Collections.IDictionary b) => new() { _c = c, _b = b };
        public object Process(object o) => null;
        public object End() => _c.MyInvocation.MyCommand.Name + "(" + string.Join(",", _b.Keys.Cast<string>().OrderBy(k => k, StringComparer.Ordinal)) + ")";
        public void Dispose() { }
    }
}
'@
if (-not ('Microsoft.PowerShell.Mxc.MxcProxyInvoker' -as [type])) { $source += $invoker }
# Naming any reference drops the defaults, so list what the doubles use.
Add-Type $source -ReferencedAssemblies $contracts, ([psobject].Assembly.Location), System.Runtime, System.Collections, System.Linq, System.Threading, System.Runtime.Extensions, netstandard -IgnoreWarnings -WarningAction Ignore
$script:Policies = [MxcProxyTest.FakePolicies]::new()
$script:Sessions = [MxcProxyTest.FakeSessions]::new()

function Register-Fake {
    # Generic methods with an explicit type argument.
    [Microsoft.PowerShell.Mxc.MxcServices]::Register[Microsoft.PowerShell.Mxc.IMxcPolicyService]($Policies)
    [Microsoft.PowerShell.Mxc.MxcServices]::Register[Microsoft.PowerShell.Mxc.IMxcSessionService]($Sessions)
    [Microsoft.PowerShell.Mxc.MxcServices]::Register[Microsoft.PowerShell.Mxc.IMxcLauncher]([MxcProxyTest.FakeLauncher]::new())
}
Register-Fake

# Reaches an internal member of the Proxy assembly.
function Invoke-Internal([string] $Type, [string] $Method, [object[]] $Arguments = @()) {
    $t = [Microsoft.PowerShell.Mxc.ProxyGeneration.ProxyMetadata].Assembly.GetType("Microsoft.PowerShell.Mxc.$Type", $true)
    $m = $t.GetMethods([Reflection.BindingFlags]'Static,Public,NonPublic') | Where-Object { $_.Name -eq $Method -and $_.GetParameters().Count -ge $Arguments.Count } | Select-Object -First 1
    $a = @($Arguments | ForEach-Object { $_ -is [psobject] ? $_.psobject.BaseObject : $_ })
    foreach ($p in $m.GetParameters() | Select-Object -Skip $a.Count) { $a += $p.DefaultValue }
    # Unary comma keeps an empty or single-item list from unrolling.
    try { , $m.Invoke($null, $a) } catch { $e = $_.Exception; while ($e.InnerException -and $e -isnot [Microsoft.PowerShell.Mxc.MxcException]) { $e = $e.InnerException }; throw $e }
}

function New-Parameter([string] $Name, [string] $Type = 'System.String', [hashtable] $With = @{}) {
    $p = @{ name = $Name; typeName = $Type; aliases = @(); sets = @(@{ name = '__AllParameterSets' }) }
    foreach ($k in $With.Keys) { $p[$k] = $With[$k] }
    $p
}

function New-Metadata([string] $Name = 'Widgets', [string] $Version = '1.2.3', [object[]] $Commands, [object[]] $Aliases = @(), [hashtable] $With = @{}) {
    if (-not $PSBoundParameters.ContainsKey('Commands')) {
        $Commands = @(
            @{
                name = 'Get-Widget'; kind = 'Function'; defaultParameterSet = 'ByName'; supportsShouldProcess = $true; confirmImpact = 'High'; outputTypes = @('Widgets.Widget')
                parameters = @(
                    (New-Parameter Name 'System.String[]' @{ sets = @(@{ name = 'ByName'; position = 0; valueFromPipeline = $true }) })
                    (New-Parameter Id 'System.Guid' @{ sets = @(@{ name = 'ById'; mandatory = $true }) })
                    (New-Parameter Color 'Widgets.Color' @{ enumNames = @('Red', 'Green') })
                    (New-Parameter Size 'System.String' @{ validateSet = @('Small', 'Extra Large') })
                    (New-Parameter Path)
                )
            }
            @{ name = 'Set-Widget'; kind = 'Cmdlet'; parameters = @((New-Parameter InputObject 'Widgets.Widget' @{ sets = @(@{ name = '__AllParameterSets'; valueFromPipeline = $true }) })) }
        )
        $Aliases = @(@{ name = 'gwd'; target = 'Get-Widget' })
    }
    @{ schema = 1; module = @{ name = $Name; version = $Version; guid = '3f6a4a53-5a4e-4b52-9b1c-3f1d1c0e7a51' }; commands = $Commands; aliases = $Aliases; scriptProperties = @() } + $With |
        ConvertTo-Json -Depth 12
}

# A module whose code would leave a marker if the host ever ran it.
function New-TestModule([string] $Name = 'Widgets', [string] $Version = '1.2.3', [string] $Manifest = '', [hashtable] $Files = @{}, [string] $Root = (Join-Path $TestRoot modules), [string] $Body = '') {
    $folder = Join-Path $Root $Name
    if (Test-Path $folder) { Remove-Item $folder -Recurse -Force }
    $null = New-Item -ItemType Directory $folder -Force
    Set-Content (Join-Path $folder "$Name.psm1") "Set-Content '$(Join-Path $TestRoot ran-in-host.txt)' x`n$Body"
    Set-Content (Join-Path $folder "$Name.psd1") "@{ RootModule = '$Name.psm1'; ModuleVersion = '$Version'; GUID = '3f6a4a53-5a4e-4b52-9b1c-3f1d1c0e7a51'`n$Manifest }"
    foreach ($f in $Files.Keys) {
        $path = Join-Path $folder $f
        $null = New-Item -ItemType Directory (Split-Path $path) -Force
        Set-Content $path $Files[$f]
    }
    $folder
}

function New-TestPolicy([string] $Name = 'BuildTools') {
    $p = [Microsoft.PowerShell.Mxc.MxcPolicy]::new(); $p.Name = $Name; $p.ReadOnlyPaths.Add($TestRoot); $p.UiDisable = $false
    $p
}
function Remove-TestRoot { Set-Location ([IO.Path]::GetTempPath()); Remove-Item $TestRoot -Recurse -Force -ErrorAction Ignore }

function Get-MxcErrorId([scriptblock] $Script) {
    try { $null = & $Script; 'none' }
    catch { $_.FullyQualifiedErrorId.Split(',')[0] }
}
