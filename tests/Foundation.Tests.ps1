Describe 'Foundation' {
    It 'stages an importable module' {
        (Import-Module $env:MXC_TEST_MODULE -PassThru).Name | Should -Be 'Microsoft.PowerShell.Mxc'
    }
    It 'runs in an unpackaged pwsh, which MXC can contain' {
        $PSHOME | Should -Not -BeLike '*\WindowsApps\*'
    }
    It 'denies ungranted reads, writes and network inside a real container' {
        $work = (New-Item -ItemType Directory (Join-Path $TestDrive work)).FullName
        $secret = Join-Path $TestDrive secret.txt; Set-Content $secret TOPSECRET
        $escape = Join-Path $TestDrive escape.txt
        Set-Content "$work/t.ps1" @"
'started'
Get-Content '$secret'
Set-Content '$escape' x
try { [Net.Sockets.TcpClient]::new('1.1.1.1', 443); 'NET-OPEN' } catch { 'net-denied' }
Set-Content '$work/ok.txt' x
"@
        $exe = Join-Path $PSHOME ($IsWindows ? 'pwsh.exe' : 'pwsh')
        $envBlock = if ($IsWindows) { "SYSTEMROOT=$env:SystemRoot", "LOCALAPPDATA=$env:LOCALAPPDATA", "TEMP=$work", "TMP=$work" }
                    else { 'PATH=/usr/bin:/bin', "HOME=$work", "TMPDIR=$work" }
        $policy = @{
            version = '1.0.0'; containment = $IsWindows ? 'processcontainer' : $IsMacOS ? 'seatbelt' : 'bubblewrap'
            process = @{ commandLine = "`"$exe`" -NoProfile -ExecutionPolicy Bypass -File `"$work/t.ps1`""; cwd = $work; timeout = 60000; env = $envBlock }
            filesystem = @{ readonlyPaths = @($PSHOME); readwritePaths = @($work) }
        }
        if (-not $IsLinux) { $policy.ui = @{ disable = $false } }
        $policy | ConvertTo-Json -Depth 5 | Set-Content "$TestDrive/p.json"
        $out = & $env:MXC_EXEC_PATH --config "$TestDrive/p.json" 2>&1 | Out-String
        $out | Should -Match 'started'
        $out | Should -Match 'net-denied'
        $out | Should -Not -Match 'TOPSECRET'
        "$work/ok.txt" | Should -Exist
        $escape | Should -Not -Exist
    }
}
