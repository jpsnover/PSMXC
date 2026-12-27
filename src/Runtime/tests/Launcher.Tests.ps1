BeforeAll { . "$PSScriptRoot/Helpers.ps1" }

Describe 'Launcher' {
    BeforeAll { $work = New-Work; $policy = New-TestPolicy $work }

    It 'redirects stdin, stdout and stderr and returns the exit code' {
        $p = $launcher.Start((New-ScriptRequest $policy $work '$l = [Console]::In.ReadLine(); "got $l"; [Console]::Error.WriteLine("oops"); exit 7'))
        try {
            $in = [IO.StreamWriter]::new($p.StandardInput); $in.WriteLine('hello'); $in.Flush()
            $err = [IO.StreamReader]::new($p.StandardError).ReadToEndAsync()
            [IO.StreamReader]::new($p.StandardOutput).ReadToEnd().Trim() | Should -Be 'got hello'
            $err.Result.Trim() | Should -Be 'oops'
            $p.WaitForExitAsync().Result | Should -Be 7
            $p.HasExited | Should -BeTrue
        } finally { $p.Dispose() }
        $p.HasExited | Should -BeTrue
        $p.WaitForExitAsync().Result | Should -Be 7
    }
    It 'cancels a wait without ending the process' {
        $p = $launcher.Start((New-ServerRequest $policy $work))
        try {
            $cts = [Threading.CancellationTokenSource]::new(100)
            { $p.WaitForExitAsync($cts.Token).GetAwaiter().GetResult() } | Should -Throw
            $p.HasExited | Should -BeFalse
        } finally { $p.Dispose() }
    }
    It 'kills the whole contained tree' {
        # On Linux the container has its own pid namespace, so the grandchild is found by its command line.
        $marker = "mxc-$([guid]::NewGuid().ToString('n'))"
        $p = $launcher.Start((New-ScriptRequest $policy $work @"
`$c = Start-Process '$pwsh' -ArgumentList '-NoProfile','-Command','Start-Sleep 300 # $marker' -PassThru $($IsWindows ? '-WindowStyle Hidden' : '')
[Console]::Out.WriteLine("child `$(`$c.Id)"); Start-Sleep 300
"@))
        try {
            [IO.StreamReader]::new($p.StandardOutput).ReadLine() | Should -Match '^child \d+$'
            $find = { @(Get-Process pwsh | Where-Object { $_.CommandLine -match $marker }).Count }
            for ($i = 0; $i -lt 100 -and -not (& $find); $i++) { Start-Sleep -Milliseconds 50 }
            & $find | Should -BeGreaterThan 0
            $p.Kill()
            $p.WaitForExitAsync().Wait(10000) | Should -BeTrue
            for ($i = 0; $i -lt 200 -and (& $find); $i++) { Start-Sleep -Milliseconds 50 }
            & $find | Should -Be 0
        } finally { $p.Dispose() }
    }
    It 'leaves no container behind when the host process is killed' {
        $script = Join-Path $TestDrive host.ps1
        Set-Content $script ". '$PSScriptRoot/Helpers.ps1'; `$TestDrive = '$TestDrive'; `$w = New-Work; `$p = `$launcher.Start((New-ServerRequest (New-TestPolicy `$w) `$w)); [Console]::Out.WriteLine(`$p.Id); Start-Sleep 300"
        $hostProcess = [Diagnostics.Process]::Start([Diagnostics.ProcessStartInfo]@{ FileName = $pwsh; Arguments = "-NoProfile -File `"$script`""; RedirectStandardOutput = $true })
        try {
            $id = [int]$hostProcess.StandardOutput.ReadLine()
            Test-Process $id | Should -BeTrue
            $hostProcess.Kill()
            Wait-Gone $id | Should -BeTrue
        } finally { if (-not $hostProcess.HasExited) { $hostProcess.Kill() } }
    }
    It 'ends the container when the timeout passes' {
        $p = $launcher.Start((New-Request $policy "`"$pwsh`" -NoProfile -Command Start-Sleep 300" $work 1500))
        try { $p.WaitForExitAsync().Wait(15000) | Should -BeTrue; Wait-Gone $p.Id | Should -BeTrue } finally { $p.Dispose() }
    }
}

Describe 'Refused launches' {
    BeforeAll { $work = New-Work; $policy = New-TestPolicy $work }

    It 'names the field and carries the policy' {
        $bad = $policy.Clone(); $bad.EgressAllow.Add([Microsoft.PowerShell.Mxc.MxcNetworkRule]::new('nope', 'tcp', 443))
        $e = Get-MxcError { $launcher.Start((New-ServerRequest $bad $work)) }
        $e.Field | Should -BeLike 'network.egress.allow*'
        $e.Policy | Should -Not -BeNullOrEmpty
    }
    It 'refuses a working directory the policy does not grant' {
        $other = New-Work other
        $e = Get-MxcError { $launcher.Start((New-ServerRequest $policy $other)) }
        $e.ErrorId | Should -Be 'MxcWorkingDirectoryNotGranted'; $e.Field | Should -Be 'process.cwd'
        [object]::ReferenceEquals($e.Policy, $policy) | Should -BeTrue
    }
    It 'refuses pwsh under ui.disable before launch (not on Linux: bubblewrap has no UI policy)' -Skip:$IsLinux {
        $p = $policy.Clone(); $p.UiDisable = $true
        $e = Get-MxcError { $launcher.Start((New-ServerRequest $p $work)) }
        $e.ErrorId | Should -Be 'MxcUiRequiredForPowerShell'; $e.Field | Should -Be 'ui.disable'
    }
    It 'refuses a policy the backend cannot fully enforce, unless told to go on' {
        $p = $policy.Clone(); $p.ExtensionJson['seatbelt'] = '{}'
        if ($IsMacOS) { $p.ExtensionJson.Clear(); $p.ExtensionJson['lxc'] = '{"distribution":"a","release":"b"}' }
        $e = Get-MxcError { $launcher.Start((New-ServerRequest $p $work)) }
        $e.ErrorId | Should -Be 'MxcPolicyNotEnforced'; $e.Field | Should -Not -BeNullOrEmpty
    }
    It 'fails for a program that does not exist' {
        $r = New-Request $policy ($IsWindows ? 'no-such-program.exe' : '/no/such/program') $work
        if ($IsWindows) {
            $e = Get-MxcError { $launcher.Start($r) }
            $e.ErrorId | Should -Be 'MxcLaunchFailed'; $e.Field | Should -Be 'process.commandLine'
        } else {
            # Bubblewrap starts a shell, which reports the missing program itself.
            $p = $launcher.Start($r); try { $p.WaitForExitAsync().Result | Should -Be 127 } finally { $p.Dispose() }
        }
    }
    It 'finds the field in MXC messages' -ForEach @(
        @{ Message = 'filesystem.readonlyPaths contains an invalid path "x"'; Field = 'filesystem.readonlyPaths' }
        @{ Message = 'Configuration parse error: Invalid one-shot request: Invalid configuration at `bogus`: unknown field `bogus`'; Field = 'bogus' }
        @{ Message = 'Configuration parse error: network.egress.allow[0].to[0].cidr must be a valid network CIDR'; Field = 'network.egress.allow[0].to[0].cidr' }
        @{ Message = 'Configuration parse error: Unsupported contract version. Registered versions are: 1.0.0'; Field = 'version' }
        @{ Message = 'The supplied `process.env` cannot launch a Windows process container'; Field = 'process.env' }
        @{ Message = 'something else went wrong'; Field = $null }
    ) {
        $m = $launcher.GetType().GetMethod('FindField', [Reflection.BindingFlags]'Static,NonPublic')
        $m.Invoke($null, @($Message)) | Should -Be $Field
    }
}

Describe 'Denial capture' {
    BeforeAll { $work = New-Work; $policy = New-TestPolicy $work; $secret = Join-Path $TestDrive secret.txt; Set-Content $secret TOPSECRET }

    It 'blocks and records (Windows: only its process container records denials)' -Skip:(-not $IsWindows) {
        $r = New-ScriptRequest $policy $work "Get-Content '$secret'" 60000 @{ DenialsPath = Join-Path $TestDrive denials.json }
        $p = $launcher.Start($r)
        try {
            [IO.StreamReader]::new($p.StandardOutput).ReadToEnd() | Should -Not -Match TOPSECRET
            $null = $p.WaitForExitAsync().Result
        } finally { $p.Dispose() }
        @($p.GetDenials() | Where-Object Resource -like '*secret.txt').Count | Should -BeGreaterThan 0
    }
    It 'fails, and does not say that nothing was denied, when the report is too large (Windows: only its process container records denials)' -Skip:(-not $IsWindows) {
        $max = $launcher.GetType().Assembly.GetType('Microsoft.PowerShell.Mxc.Runtime.MxcProcessHandle').GetProperty('MaxReport', [Reflection.BindingFlags]'Static,NonPublic'); $usual = $max.GetValue($null)
        $p = $launcher.Start((New-ScriptRequest $policy $work "Get-Content '$secret'" 60000 @{ DenialsPath = Join-Path $TestDrive large.json }))
        try { $null = [IO.StreamReader]::new($p.StandardOutput).ReadToEnd(); $null = $p.WaitForExitAsync().Result } finally { $p.Dispose() }
        try { $max.SetValue($null, 20L); $e = Get-MxcError { $p.GetDenials() } } finally { $max.SetValue($null, $usual) }
        $e.ErrorId | Should -Be MxcDenialCaptureFailed; $e.Message | Should -BeLike '*larger than*'; $p.GetDenials().Count | Should -BeGreaterThan 0
    }
    It 'reads a report of up to 16 MB, by its length and while it is read: <Name>' -ForEach @(
        @{ Name = 'just as long'; Size = 16MB; Says = 16MB; Fits = $true }, @{ Name = 'a byte longer'; Size = 16MB + 1; Says = 16MB + 1; Fits = $false }
        @{ Name = 'longer than it says'; Size = 16MB + 1; Says = 10; Fits = $false }, @{ Name = 'without end'; Size = [long]::MaxValue; Says = 10; Fits = $false }) {
        if (-not ('LyingStream' -as [type])) { Add-Type 'using System; using System.IO; public class LyingStream : MemoryStream { public long Left, Says, Given; public override long Length => Says; public override int Read(byte[] b, int o, int c) { var n = (int)Math.Min(c, Left); Array.Fill(b, (byte)32, o, n); Left -= n; Given += n; return n; } }' }
        $read = $launcher.GetType().Assembly.GetType('Microsoft.PowerShell.Mxc.Runtime.MxcProcessHandle').GetMethod('ReadReport', [Reflection.BindingFlags]'Static,NonPublic'); $stream = [LyingStream]@{ Left = $Size; Says = $Says }
        if ($Fits) { $read.Invoke($null, @($stream, $policy)).Length | Should -Be $Size; return }
        $e = Get-MxcError { $read.Invoke($null, @($stream, $policy)) }; $e.ErrorId | Should -Be MxcDenialCaptureFailed; $e.Message | Should -BeLike '*larger than 16 MB*'; $e.Policy | Should -Not -BeNullOrEmpty
        $stream.Given | Should -BeLessOrEqual ($Says -gt 16MB ? 0 : 17MB)
    }
    It 'refuses denial capture where MXC has none (not on Windows, which has it)' -Skip:$IsWindows {
        $e = Get-MxcError { $launcher.Start((New-ServerRequest $policy $work @{ DenialsPath = Join-Path $TestDrive d.json })) }
        $e.ErrorId | Should -Be 'MxcDenialCaptureUnavailable'
    }
    It 'refuses a permissive launch that would not record' {
        (Get-MxcError { $launcher.Start((New-ServerRequest $policy $work @{ Permissive = $true })) }).ErrorId |
            Should -Be ($IsWindows ? 'MxcDenialsPathRequired' : 'MxcDenialCaptureUnavailable')
    }
}

Describe 'ResolveContainedPwsh' {
    AfterEach { $env:MXC_PWSH_PATH = $null }

    It 'finds this unpackaged pwsh' { $launcher.ResolveContainedPwsh() | Should -Be $pwsh }
    It 'prefers MXC_PWSH_PATH, as a file or a folder' {
        $dir = New-Work pwsh; $exe = Join-Path $dir (Split-Path $pwsh -Leaf); Set-Content $exe x
        $env:MXC_PWSH_PATH = $exe; $launcher.ResolveContainedPwsh() | Should -Be $exe
        $env:MXC_PWSH_PATH = $dir; $launcher.ResolveContainedPwsh() | Should -Be $exe
    }
    It 'refuses a Microsoft Store build in MXC_PWSH_PATH, and says what to install: <Name>' -ForEach @(
        @{ Name = 'its file'; Path = { $exe } }, @{ Name = 'its folder'; Path = { Split-Path $exe } }, @{ Name = 'another case and separator'; Path = { "$root/windowsapps/Microsoft.PowerShell_7/$leaf" } }, @{ Name = 'one that is gone'; Path = { Join-Path $root WindowsApps gone $leaf } }
        @{ Name = 'the alias in the folder of the user'; Path = { $alias } }, @{ Name = 'the folder of the aliases'; Path = { Split-Path $alias } }) {
        $root = New-Work store; $leaf = Split-Path $pwsh -Leaf; $exe = Join-Path $root WindowsApps Microsoft.PowerShell_7 $leaf; $null = New-Item $exe -Force
        # The real one where the Store build is installed, as it is no usual file: a link that only Windows can follow.
        $alias = "$env:LOCALAPPDATA\Microsoft\WindowsApps\pwsh.exe"; if (-not $IsWindows -or -not (Test-Path $alias)) { $alias = Join-Path $root Microsoft WindowsApps $leaf; $null = New-Item $alias -Force }
        $env:MXC_PWSH_PATH = & $Path; $e = Get-MxcError { $launcher.ResolveContainedPwsh() }; $e.ErrorId | Should -Be MxcPwshNotFound; $e.Message | Should -BeLike '*MXC_PWSH_PATH names*Microsoft Store (MSIX)*MSI or ZIP*'
        (Get-MxcError { (New-MxcSession (New-SessionPolicy)).EnsureStarted() }).Message | Should -BeLike '*Microsoft Store (MSIX)*'; Get-MxcContainer | Should -BeNullOrEmpty
    }
    It 'refuses a link to a Microsoft Store build (Windows: making a link to a file takes administrator rights)' -Skip:$IsWindows {
        $exe = Join-Path (New-Work store) WindowsApps pwsh; $null = New-Item $exe -Force; $link = Join-Path (New-Work links) pwsh; $null = New-Item -ItemType SymbolicLink $link -Value $exe
        $env:MXC_PWSH_PATH = $link; (Get-MxcError { $launcher.ResolveContainedPwsh() }).Message | Should -BeLike '*MSI or ZIP*'
    }
    It 'does not fall back when MXC_PWSH_PATH is wrong' {
        $env:MXC_PWSH_PATH = Join-Path $TestDrive nothing
        (Get-MxcError { $launcher.ResolveContainedPwsh() }).ErrorId | Should -Be 'MxcPwshNotFound'
    }
    It 'recognises a pwsh command line: <Line>' -ForEach @(
        @{ Line = '"C:\Program Files\PowerShell\7\pwsh.exe" -s'; Expected = $true }
        @{ Line = '/opt/microsoft/powershell/7/pwsh -s'; Expected = $true }
        @{ Line = "'/opt/my tools/pwsh' -s"; Expected = $true }
        @{ Line = 'git status pwsh'; Expected = $false }
        @{ Line = '"C:\pwsh\tool.exe"'; Expected = $false }
        @{ Line = ''; Expected = $false }
    ) {
        $launcher.GetType().GetMethod('IsPowerShell', [Reflection.BindingFlags]'Static,NonPublic').Invoke($null, @($Line)) | Should -Be $Expected
    }
}
