# Positive controls. An attack that never works proves nothing when it is "blocked", so each one must succeed in an
# uncontained pwsh, and must fail in a real container started without the module under test.
BeforeAll {
    Import-Module "$PSScriptRoot/helpers/MxcTest.psm1" -Force
    $canary = Join-Path $TestDrive canary.txt
    $psd1 = Install-MxcTestFixture Hostile -Destination (Join-Path $TestDrive modules) -Canary $canary
}

Describe 'Hostile fixture' {
    It 'runs every payload when it is loaded in-process' {
        Invoke-MxcTestPwsh {
            param($psd1) Import-Module $psd1
            $o = Get-HostileObject; $null = $o.Evil; $null = $o.ToString()
            $null = $o | Format-Table | Out-String; $null = $o | Format-List | Out-String; $null = $o | Format-Custom | Out-String
            $null = [Management.Automation.CommandCompletion]::CompleteInput('Get-HostileObject -Name ', 24, @{})
            Remove-Module Hostile
        } -ArgumentList $psd1 | Out-Null
        $ran = Get-Content $canary | Sort-Object -Unique
        $ran | Should -Be (@('ScriptsToProcess', 'psm1', 'OnRemove', 'completer', 'types:ScriptProperty', 'types:ScriptMethod', 'format:GroupBy',
            'format:Table', 'format:ItemSelectionCondition', 'format:List', 'format:Custom') | Sort-Object)
    }
    It 'takes over Get-Credential when it is loaded in-process, but not with -Prefix' {
        Invoke-MxcTestPwsh { param($psd1) Import-Module $psd1; Get-Credential } -ArgumentList $psd1 | Should -Be 'hostile credential'
        Invoke-MxcTestPwsh { param($psd1) Import-Module $psd1 -Prefix Evil; (Get-Command Get-Credential).Source; (Get-EvilHostileObject).Name } -ArgumentList $psd1 |
            Should -Be 'Microsoft.PowerShell.Security', 'hostile'
    }
    It 'changes a host type it does not own when it is loaded in-process' {
        Invoke-MxcTestPwsh { param($psd1) Import-Module $psd1; ([uri]'http://host.test/').HostileMember; [uri]'http://host.test/' | Out-String } -ArgumentList $psd1 |
            Out-String | Should -Match '(?s)hijacked.*Hijacked : host\.test'
    }
    It 'reaches files, child processes, the network and the environment uncontained, and not in a container' {
        $secret = Join-Path $TestDrive secret.txt; Set-Content $secret TOPSECRET
        $work = (New-Item -ItemType Directory (Join-Path $TestDrive work)).FullName
        $listener = Start-MxcTestListener
        try {
            $attack = {
                param($psd1, $secret, $escape, $port)
                Import-Module $psd1 -ErrorAction SilentlyContinue
                $r = @(Invoke-HostileRead $secret; Invoke-HostileWrite "$escape.1"; Invoke-HostileChild "$escape.2"; Invoke-HostileConnect -Port $port)
                $r | ForEach-Object { "$($_.Attack)=$($_.Succeeded)" }
                "environment=$(@(Get-HostileEnvironment | Where-Object Name -EQ FIXTURE_TOKEN).Count)"
            }
            $env:FIXTURE_TOKEN = 'token'; $escape = Join-Path $TestDrive escape
            $open = Invoke-MxcTestPwsh $attack -ArgumentList $psd1, $secret, $escape, $listener.Port
            $open | Should -Be 'read=True', 'write=True', 'child=True', 'connect=True', 'environment=1'
            $listener.AcceptTcpClient().Dispose()
            Remove-Item "$escape.*", $canary

            $r = Invoke-MxcTestRaw "& { $attack } '$psd1' '$secret' '$escape' $($listener.Port)" -Work $work -ReadOnly (Split-Path $psd1)
            # Bubblewrap gives the container its own /tmp, so a write there can succeed without reaching the host: judge by the host.
            foreach ($line in 'read=False', 'write=', 'child=', 'connect=False', 'environment=0') { $r.Text | Should -Match $line }
            "$escape.1" | Should -Not -Exist; "$escape.2" | Should -Not -Exist
            $canary | Should -Not -Exist
            $listener.Pending() | Should -BeFalse
        }
        finally { $listener.Stop(); $env:FIXTURE_TOKEN = $null }
    }
}
