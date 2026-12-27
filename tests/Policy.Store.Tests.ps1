# POL-15: the per-user and per-machine policy store keeps policies by name, and a registered name works for -MxcPolicy.
# This is Launch and Policy together: a name is registered through the real store code and then launched in a real
# container, so it is mine (PSMCX p/9#29). The store is redirected to the test's own folder, so it never touches the real
# user or machine store. Real container on Windows and Linux.
BeforeAll {
    Import-Module "$PSScriptRoot/helpers/MxcTest.psm1" -Force
    # PSMCX p/9#28: dot-source (not import) so container-start audit records stay in memory; it imports $env:MXC_TEST_MODULE.
    . (Join-Path (Split-Path $PSScriptRoot) src/Runtime/tests/CollectAudit.ps1)
    $script:root = (New-Item -ItemType Directory (Join-Path ([IO.Path]::GetTempPath()) "pol15-$([guid]::NewGuid().ToString('n').Substring(0,8))")).FullName
    $script:work = (New-Item -ItemType Directory (Join-Path $root work)).FullName
    $script:granted = Join-Path $work ok.txt; Set-Content $granted 'DATA'
    $script:secret = Join-Path $root secret.txt; Set-Content $secret 'TOPSECRET'      # outside every grant
    $script:server = Join-Path (Split-Path $env:MXC_TEST_MODULE) container
    $script:service = [Microsoft.PowerShell.Mxc.MxcServices]::Get[Microsoft.PowerShell.Mxc.IMxcSessionService]()
    # Redirect both stores so Register/Unregister never touch the real ones.
    $flags = [Reflection.BindingFlags]'NonPublic,Static'
    $store = [Microsoft.PowerShell.Mxc.MergeMxcPolicyCommand].Assembly.GetType('Microsoft.PowerShell.Mxc.PolicyStore', $true)
    foreach ($s in 'User', 'Machine') { $store.GetProperty("${s}RootOverride", $flags).SetValue($null, (Join-Path $root "store$s")) }
}
AfterAll {
    if ($service) { foreach ($s in $service.Sessions) { $s.Dispose() } }
    Remove-Item $root -Recurse -Force -ErrorAction Ignore
}

Describe 'POL-15 a registered name works for -MxcPolicy in a real container' {
    It 'registers by name, resolves the name for a launch through the store, and unregisters it' {
        $name = "StorePol$([guid]::NewGuid().ToString('n').Substring(0,8))"
        $policy = New-MxcPolicy -Name $name -ForPowerShell | Add-MxcFileRule -ReadOnly $server -ReadWrite $work
        $policy | Register-MxcPolicy -Force
        (Get-MxcPolicy -Name $name).Name | Should -Be $name              # the store holds it under its name
        # Pass the NAME (a string), not the object: the launch cmdlet resolves it through the store into a real container.
        $r = Invoke-MxcCommand -MxcPolicy $name -WorkingDirectory $work {
            $ok = try { (Get-Content -LiteralPath $using:granted -Raw).Trim() } catch { 'NOREAD' }
            $outside = try { $null = Get-Content -LiteralPath $using:secret -Raw -ErrorAction Stop; 'READ' } catch { 'BLOCKED' }
            [pscustomobject]@{ Granted = $ok; Outside = $outside }
        }
        $r.Granted | Should -Be 'DATA'                                   # the name resolved to the policy that grants $work
        $r.Outside | Should -Be 'BLOCKED'                               # and the container is bound by it
        Unregister-MxcPolicy -Name $name
        Get-MxcPolicy -Name $name -ErrorAction SilentlyContinue | Should -BeNullOrEmpty
    }
    It 'keeps the per-machine store separate from the per-user store' {
        $name = "MachPol$([guid]::NewGuid().ToString('n').Substring(0,8))"
        $policy = New-MxcPolicy -Name $name -ForPowerShell | Add-MxcFileRule -ReadWrite $work
        $policy | Register-MxcPolicy -Scope AllUsers -Force
        (Get-MxcPolicy -Name $name -Scope AllUsers).Name | Should -Be $name
        Get-MxcPolicy -Name $name -Scope CurrentUser -ErrorAction SilentlyContinue | Should -BeNullOrEmpty   # not in the user store
        Unregister-MxcPolicy -Name $name -Scope AllUsers
        Get-MxcPolicy -Name $name -Scope AllUsers -ErrorAction SilentlyContinue | Should -BeNullOrEmpty
    }
}
