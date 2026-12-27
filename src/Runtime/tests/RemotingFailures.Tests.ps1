BeforeAll {
    . "$PSScriptRoot/Helpers.ps1"
    $service = $remoting.GetType()
    function Set-OpenTimeout([int] $Seconds) { $service.GetProperty('OpenTimeout', [Reflection.BindingFlags]'Static,NonPublic').SetValue($null, [timespan]::FromSeconds($Seconds)) }
    $started = [Action[Microsoft.PowerShell.Mxc.IMxcProcess]] { param($p) $script:process = $p }
}

Describe 'Remoting failures leave nothing behind' {
    BeforeAll { $work = New-Work; $policy = New-TestPolicy $work }
    BeforeEach { $script:process = $null }
    AfterEach { Set-OpenTimeout 60 }

    It 'refuses InheritConsole' {
        (Get-MxcError { $remoting.OpenRunspace((New-ServerRequest $policy $work @{ InheritConsole = $true }), $null, $started) }).ErrorId | Should -Be 'MxcInheritConsoleNotSupported'
        $process | Should -BeNullOrEmpty
    }
    It 'passes on a refused launch' {
        (Get-MxcError { $remoting.OpenRunspace((New-ServerRequest $policy (New-Work other)), $null, $started) }).Field | Should -Be 'process.cwd'
        $process | Should -BeNullOrEmpty
    }
    It 'fails when the server <Name>' -ForEach @(
        @{ Name = 'exits at once'; Script = '[Console]::Error.WriteLine("bad start"); exit 3'; Match = 'exit code 3.*bad start' }
        @{ Name = 'sends malformed PSRP'; Script = '$null = [Console]::In.ReadLine(); [Console]::Out.WriteLine("<Data Stream=''Default'' PSGuid=''00000000-0000-0000-0000-000000000000''>!!!!</Data>"); Start-Sleep 300'; Match = '.' }
        @{ Name = 'sends a broken fragment'; Script = '$null = [Console]::In.ReadLine(); [Console]::Out.WriteLine("<Data Stream=''Default'' PSGuid=''00000000-0000-0000-0000-000000000000''>AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA</Data>"); Start-Sleep 300'; Match = '.' }
    ) {
        Set-OpenTimeout 20
        $e = Get-MxcError { $remoting.OpenRunspace((New-ScriptRequest $policy $work $Script 0), $null, $started) }
        $e.ErrorId | Should -BeIn 'MxcServerFailed', 'MxcServerNotResponding'
        $e.Message | Should -Match $Match
        Test-Process $process.Id | Should -BeFalse
    }
    It 'can be cancelled' {
        $cts = [Threading.CancellationTokenSource]::new(2500)
        { $remoting.OpenRunspace((New-ScriptRequest $policy $work 'Start-Sleep 300' 0), $null, $started, $cts.Token) } | Should -Throw '*cancel*'
        Test-Process $process.Id | Should -BeFalse
    }
    It 'keeps denials readable after Dispose (Windows: only its process container records denials)' -Skip:(-not $IsWindows) {
        $secret = Join-Path $TestDrive secret2.txt; Set-Content $secret TOPSECRET
        $r = $remoting.OpenRunspace((New-ServerRequest $policy $work @{ DenialsPath = Join-Path $TestDrive rd.json }), $null, $started)
        $ps = [powershell]::Create(); $ps.Runspace = $r
        $null = $ps.AddCommand('Get-Content').AddParameter('LiteralPath', $secret).AddParameter('ErrorAction', 'SilentlyContinue').Invoke()
        $r.Dispose()
        @($process.GetDenials() | Where-Object Resource -like '*secret2.txt').Count | Should -BeGreaterThan 0
    }
}
