# How a session's WSL container is made and ended, with a double in the place of MXC, and how its paths are named.
# WslcSession.Tests.ps1 has the real containers.
BeforeAll {
    . "$PSScriptRoot/Helpers.ps1"
    $flags = [Reflection.BindingFlags]'Instance,Static,Public,NonPublic'
    $runtime = $remoting.GetType().Assembly
    $server = $runtime.GetType('Microsoft.PowerShell.Mxc.Runtime.WslcServer'); $paths = $runtime.GetType('Microsoft.PowerShell.Mxc.Runtime.WslcPaths')
    $callsType = $runtime.GetType('Microsoft.PowerShell.Mxc.Runtime.WslcCalls'); $command = $runtime.GetType('Microsoft.PowerShell.Mxc.Runtime.WslcCommand')
    $sdk = Join-Path (Split-Path $env:MXC_TEST_MODULE) Microsoft.Mxc.Sdk.dll
    Add-Type -Path $sdk
    Add-Type -CompilerOptions '-nowarn:CS1701' -ReferencedAssemblies $sdk, System.Runtime, System.Collections, System.Collections.Concurrent, System.Threading, System.Memory, System.Text.Json @'
using System; using System.Collections.Generic; using System.Collections.Concurrent; using System.IO; using System.Threading; using System.Threading.Tasks; using Microsoft.Mxc.Sdk.V1;
/// Records what it is asked for, and fails where it is told to.
public class FakeMxc : IMxcProcess {
    public ConcurrentQueue<string> Log = new ConcurrentQueue<string>(); public Dictionary<string, string> Json = new Dictionary<string, string>();
    public string Fails = ""; public ErrorCode Code = ErrorCode.BackendError; public bool KillWorks = true;
    public ManualResetEventSlim Removal = new ManualResetEventSlim(true); public string Folder;
    TaskCompletionSource<WaitResult> _end = new TaskCompletionSource<WaitResult>(TaskCreationOptions.RunContinuationsAsynchronously);
    void Do(string phase, string json) { Json[phase] = json; Log.Enqueue(phase); if (Array.IndexOf(Fails.Split(' '), phase) >= 0) throw new MxcException(Code, phase + " failed"); }
    public Func<string, string> Provision => j => { Do("provision", j); return "{\"result\":{\"sandboxId\":\"wslc:00ff\"}}"; };
    public Action<string> Start => j => Do("start", j);
    public Func<string, IMxcProcess> Execute => j => { Do("exec", j); return this; };
    public Action<string> Deprovision => j => { Removal.Wait(); Do("deprovision", j); };
    public Func<string, bool> KillContainer => f => { Folder = f; Log.Enqueue("wslc kill"); if (KillWorks) Break(); return KillWorks; };
    public void End(int code) => _end.TrySetResult(new WaitResult { ExitCode = code });
    public void Break() => _end.TrySetException(new MxcException(ErrorCode.BackendError, "the container has gone"));
    public Task<WaitResult> WaitAsync(CancellationToken c) => _end.Task;
    public WaitResult Wait() => _end.Task.Result; public bool TryGetExitCode(out int code) { code = 0; return false; }
    public Task<(WaitResult, byte[], byte[])> WaitForExitWithOutputAsync(CancellationToken c) => throw new NotSupportedException();
    public void Kill() { Log.Enqueue("MXC kill"); End(9); }
    public uint Id => 0; public Stream StandardInput { get; } = new MemoryStream(); public Stream StandardOutput { get; } = new MemoryStream(); public Stream StandardError { get; } = new MemoryStream();
    public IMxcStreamCloser StandardOutputCloser => null; public IMxcStreamCloser StandardErrorCloser => null;
    public IReadOnlyList<string> Warnings => Array.Empty<string>(); public ExecutionMetadata OutputMetadata => null;
    public void Dispose() => Log.Enqueue("dispose");
}
'@
    # The folder that only this container gets.
    function Get-Marker($Fake) { @(($Fake.Json.provision | ConvertFrom-Json).filesystem.readonlyPaths)[-1] }
    $json = '{"version":"1.0.0","containment":"wslc","filesystem":{"readonlyPaths":["C:\\r"],"readwritePaths":["C:\\w"]},"network":{"egress":{"defaultAction":"deny"}},"wslc":{"image":"some:1"},"process":{"commandLine":"pwsh -s","cwd":"C:\\w","env":["A=1"],"inheritDefaultEnv":true,"timeout":7}}'
    function Start-Server($Fake, [string] $Json = $json, [string] $Folder = '/mnt/c/w', [int] $Timeout = 0) {
        $policy = [Microsoft.PowerShell.Mxc.MxcPolicy]@{ Name = 'Unit'; Containment = 'wslc' }
        $request = [Microsoft.PowerShell.Mxc.MxcLaunchRequest]::new($policy, [Microsoft.PowerShell.Mxc.MxcProcessSpec]::new('pwsh -s', $null, [Collections.Generic.Dictionary[string, string]]::new(), $Timeout))
        $calls = [Activator]::CreateInstance($callsType, $true)
        foreach ($n in 'Provision', 'Start', 'Execute', 'Deprovision') { $callsType.GetProperty($n, $flags).SetValue($calls, $Fake.$n) }
        $callsType.GetProperty('Kill', $flags).SetValue($calls, $Fake.KillContainer)
        $server.GetMethod('Start', $flags).Invoke($null, @($request, $Json, $(if ($Folder) { $Folder }), $calls))
    }
    function Invoke-Static($Type, [string] $Name, [object[]] $With) { $Type.GetMethod($Name, $flags).Invoke($null, $With) }
}

Describe 'The WSL container of a session' {
    BeforeEach { $fake = [FakeMxc]::new() }
    It 'is made, started and entered in that order, and goes when its server ends' {
        $s = Start-Server $fake; $marker = Get-Marker $fake; $marker | Should -Exist
        $s.HasExited | Should -BeFalse; $s.Id | Should -Be 0; [object]::ReferenceEquals($s.StandardOutput, $fake.StandardOutput) | Should -BeTrue
        $fake.End(3); $s.WaitForExitAsync().Wait(10000) | Should -BeTrue
        $s.WaitForExitAsync().Result | Should -Be 3; $fake.Log.ToArray() | Should -Be 'provision', 'start', 'exec', 'deprovision'; $marker | Should -Not -Exist
        $s.Dispose()
    }
    It 'gets the policy when it is made, and only the process when it is entered' {
        $s = Start-Server $fake; $fake.End(0); $null = $s.WaitForExitAsync().Result
        $p = $fake.Json.provision | ConvertFrom-Json
        $p.version, $p.phase, $p.containment, $p.wslc.provision.image | Should -Be '1.0.0', 'provision', 'wslc', 'some:1'
        $p.filesystem.readwritePaths | Should -Be 'C:\w'; $p.filesystem.readonlyPaths[0] | Should -Be 'C:\r'; $p.filesystem.readonlyPaths.Count | Should -Be 2
        $p.network.egress.defaultAction | Should -Be deny; $p.PSObject.Properties.Name | Should -Not -Contain process
        foreach ($phase in 'start', 'exec', 'deprovision') { ($fake.Json.$phase | ConvertFrom-Json).sandboxId | Should -Be 'wslc:00ff' }
        $e = $fake.Json.exec | ConvertFrom-Json
        $e.process.commandLine, $e.process.cwd, $e.process.env, $e.process.inheritDefaultEnv | Should -Be 'pwsh -s', '/mnt/c/w', 'A=1', $true
        $e.process.PSObject.Properties.Name | Should -Not -Contain timeout; $e.PSObject.Properties.Name | Should -Not -Contain filesystem
    }
    It 'is not over before it has been removed' {
        $fake.Removal.Reset(); $s = Start-Server $fake; $fake.End(0)
        $s.WaitForExitAsync().Wait(300) | Should -BeFalse; $s.HasExited | Should -BeFalse
        $fake.Removal.Set(); $s.WaitForExitAsync().Wait(10000) | Should -BeTrue
    }
    It 'is removed when <_> fails, and the failure is the one reported' -ForEach start, exec {
        $fake.Fails = "$_ deprovision"
        { Start-Server $fake } | Should -Throw "*$_ failed*"
        $fake.Log.ToArray()[-1] | Should -Be deprovision; Get-Marker $fake | Should -Not -Exist
    }
    It 'leaves nothing when it cannot be made' {
        $fake.Fails = 'provision'
        { Start-Server $fake } | Should -Throw '*provision failed*'
        $fake.Log.ToArray() | Should -Be 'provision'; Get-Marker $fake | Should -Not -Exist
    }
    It 'reports a removal that fails, unless MXC had removed it already (<Code>)' -ForEach @(
        @{ Code = 'BackendError'; Reported = $true }, @{ Code = 'NotProvisioned'; Reported = $false }, @{ Code = 'StaleId'; Reported = $false }
    ) {
        $fake.Fails = 'deprovision'; $fake.Code = $Code; $s = Start-Server $fake; $fake.End(5)
        if ($Reported) { (Get-MxcError { $s.WaitForExitAsync().GetAwaiter().GetResult() }).ErrorId | Should -Be MxcLaunchFailed }
        else { $s.WaitForExitAsync().Result | Should -Be 5 }
    }
    It 'is ended through WSL, by the folder only it has, with exit code 137' {
        $s = Start-Server $fake; $s.Kill()
        $s.WaitForExitAsync().Result | Should -Be 137; $fake.Folder | Should -Be (Split-Path -Leaf (Get-Marker $fake)); $fake.Log.ToArray() | Should -Not -Contain 'MXC kill'
        $s.Kill(); @($fake.Log.ToArray() -eq 'wslc kill').Count | Should -Be 1
    }
    It 'is ended by MXC when WSL cannot' {
        $fake.KillWorks = $false; $s = Start-Server $fake; $s.Kill()
        $s.WaitForExitAsync().Result | Should -Be 9; $fake.Log.ToArray() | Should -Contain 'MXC kill'
    }
    It 'reports a failure of MXC that nobody caused' {
        $s = Start-Server $fake; $fake.Break()
        (Get-MxcError { $s.WaitForExitAsync().GetAwaiter().GetResult() }).Message | Should -BeLike '*the container has gone*'; $fake.Log.ToArray() | Should -Contain deprovision
    }
    It 'is ended at its time limit, and by Dispose' {
        $s = Start-Server $fake -Timeout 200; $s.WaitForExitAsync().Wait(10000) | Should -BeTrue; $s.WaitForExitAsync().Result | Should -Be 137
        $fake = [FakeMxc]::new(); $s = Start-Server $fake; $s.Dispose(); $s.HasExited | Should -BeTrue
        for ($i = 0; $i -lt 100 -and $fake.Log.ToArray() -notcontains 'dispose'; $i++) { Start-Sleep -Milliseconds 50 }; $fake.Log.ToArray()[-1] | Should -Be dispose
    }
    It 'refuses <Field>, which MXC cannot apply here, before anything is started' -ForEach @(
        @{ Field = 'wslc.cpuCount'; Set = '"cpuCount":2' }, @{ Field = 'wslc.memoryMb'; Set = '"memoryMb":512' }, @{ Field = 'wslc.gpu'; Set = '"gpu":true' }
        @{ Field = 'wslc.storagePath'; Set = '"storagePath":"C:\\s"' }, @{ Field = 'wslc.targetOs'; Set = '"targetOs":"windows"' }, @{ Field = 'wslc.unknown'; Set = '"unknown":1' }
    ) {
        $e = Get-MxcError { Start-Server $fake -Json $json.Replace('"image":"some:1"', "`"image`":`"some:1`",$Set") }
        $e.ErrorId, $e.Field, $e.Policy.Name | Should -Be MxcNotSupportedInSession, $Field, Unit; $fake.Log.Count | Should -Be 0
    }
    It 'refuses a section it does not know: <_>' -ForEach '"ui":{"disable":true}', '"lifecycle":{"destroyOnExit":false}', '"experimental":{}' {
        $e = Get-MxcError { Start-Server $fake -Json $json.Replace('"network"', "$_,`"network`"") }
        $e.ErrorId, $e.Field | Should -Be MxcNotSupportedInSession, ($_ -replace '^"(\w+)".*', '$1'); $fake.Log.Count | Should -Be 0
    }
    It 'asks for the version that has port mappings only when there are some' {
        $s = Start-Server $fake -Json $json.Replace('"image":"some:1"', '"image":"some:1","portMappings":[{"windowsPort":8080,"containerPort":80}]')
        $p = $fake.Json.provision | ConvertFrom-Json; $p.version | Should -Be '1.1.0-alpha'; $p.wslc.provision.portMappings[0].containerPort | Should -Be 80; $s.Dispose()
    }
}

Describe 'Finding the container to end' {
    BeforeAll { $a = 'a' * 64; $b = 'b' * 64 }
    It 'goes by the folders WSL has mounted, not by a name' {
        [string]$list = ConvertTo-Json -Depth 5 @(@{ Id = $a; Name = '/mxc-wslc-1'; Mounts = @(@{ Source = 'C:\t\mxc-wslc-2' }) }, @{ Id = $b; Mounts = @(@{ Source = 'C:\r' }, @{ Source = 'C:\t\mxc-wslc-1' }) })
        Invoke-Static $command Find @($list, 'mxc-wslc-1') | Should -Be $b; Invoke-Static $command Find @($list, 'mxc-wslc-3') | Should -BeNullOrEmpty
    }
    It 'finds none in <_>' -ForEach '', 'no json', '{}', '[{"Id":5,"Mounts":[]}]', '[{"Id":"--all","Mounts":[{"Source":"C:\\t\\m"}]}]', '[{"Mounts":7}]' {
        Invoke-Static $command Find @($_, 'm') | Should -BeNullOrEmpty
    }
}

Describe 'The names of folders in a WSL container' {
    It '<HostPath> is <Path>' -ForEach @(
        @{ HostPath = 'C:\Work\a b'; Path = '/mnt/c/Work/a b' }, @{ HostPath = 'D:\'; Path = '/mnt/d' }, @{ HostPath = 'C:\x\[y]'; Path = '/mnt/c/x/[y]' }
    ) { Invoke-Static $paths Mount @($HostPath) | Should -BeExactly $Path }
    It '<Path> is <HostPath> here' -ForEach @(
        @{ Path = '/mnt/c/Work/a b'; HostPath = 'C:\Work\a b' }, @{ Path = '/mnt/d'; HostPath = 'D:\' }, @{ Path = '/mnt/d/'; HostPath = 'D:\' }
    ) { Invoke-Static $paths ToHost @($Path) | Should -BeExactly $HostPath }
    It 'a container''s "<_>" is no folder of this computer' -ForEach @(
        '', '/', '/opt', '/mnt', '/mnt/', '/mnt/C/x', '/mnt/cc/x', '/mnt/c//x', '/mnt/c/x/', '/mnt/c/..', '/mnt/c/a/../b', '/mnt/c/./b', '/mnt/c/a\..\b', '/mnt/c/x:stream', '/mnt/c/nul.', '/mnt/c/x '
        '/mnt/c/a*', '/mnt/c/a?', '/mnt/c/a|b', "/mnt/c/a`nb", 'C:\x', '\\server\share', '//server/share', '/mnt/c/a"b', '/mnt/c/<a>', 'mnt/c/x'
    ) { Invoke-Static $paths ToHost @($_) | Should -BeNullOrEmpty }
}
