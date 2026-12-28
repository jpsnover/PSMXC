# How sessions in real WSL containers end, and what else runs a server in one.
BeforeDiscovery { . "$PSScriptRoot/WslcImage.ps1"; $hasPwsh = Test-WslcPwsh }
BeforeAll {
    . "$PSScriptRoot/Helpers.ps1"; . "$PSScriptRoot/WslcImage.ps1"
    $Stateful = Join-Path $PSScriptRoot Modules Stateful Stateful.psm1
}

Describe 'The end of a session in a WSL container (Windows with wslc and a PowerShell image)' -Skip:(-not $hasPwsh) {
    It 'leaves no container on Dispose, even while a command runs that cannot be stopped' {
        $s = New-WslcSession (New-WslcPolicy) $Gadgets; $i = Start-Stage $s (New-Stage Wait-Forever); $r = $null; $null = $i.TryRead([ref] $r, 30000)
        @(Get-WslcContainer).Count | Should -Be 1; $clock = [Diagnostics.Stopwatch]::StartNew(); $s.Dispose(); $clock.Elapsed.TotalSeconds | Should -BeLessThan 8
        Wait-WslcGone | Should -BeTrue; (Read-All $i 10)[-1].Data | Should -BeOfType Microsoft.PowerShell.Mxc.MxcException
    }
    It 'is reported when its server dies' {
        $s = New-WslcSession (New-WslcPolicy) $Gadgets; $e = (Invoke-Stage $s (New-Stage Stop-Server))[-1].Data
        $e.Message | Should -Match 'exit code 4'; $s.State | Should -Be Broken; Wait-WslcGone | Should -BeTrue
    }
    It 'comes with the end of this process, also without the module''s own cleanup' {
        $file = Join-Path $TestDrive host.ps1; $mark = Join-Path $TestDrive marker.txt
        Set-Content $file "`$TestDrive = '$TestDrive'; . '$PSScriptRoot/Helpers.ps1'; . '$PSScriptRoot/WslcImage.ps1'; `$s = New-WslcSession (New-WslcPolicy) `$Gadgets; `$s.EnsureStarted(); Set-Content '$mark' @(Get-WslcContainer).Count; [Environment]::Exit(0)"
        & $pwsh -NoProfile -File $file; Get-Content $mark | Should -Be 1; Wait-WslcGone | Should -BeTrue
    }
    It 'is not needed for a policy with <Field>, which starts none' -ForEach @{ Field = 'wslc.cpuCount'; Set = '"cpuCount":2' }, @{ Field = 'wslc.storagePath'; Set = '"storagePath":"C:\\none"' } {
        $p = New-WslcPolicy; $p.ExtensionJson['wslc'] = $p.ExtensionJson['wslc'].Replace('{', "{$Set,"); $s = New-WslcSession $p $Gadgets
        $e = Get-MxcError { $s.EnsureStarted() }; $e.ErrorId, $e.Field | Should -Be MxcNotSupportedInSession, $Field; @(Get-WslcContainer).Count | Should -Be 0; $s.Dispose()
    }
}

Describe 'Servers in WSL containers (Windows with wslc and a PowerShell image)' -Skip:(-not $hasPwsh) {
    It 'can be kept warm' {
        $p = New-WslcPolicy; Set-MxcWarmPool $p 1
        try {
            for ($i = 0; $i -lt 600 -and -not ($w = Get-MxcContainer -PolicyName $p.Name | Where-Object Kind -eq Warm); $i++) { Start-Sleep -Milliseconds 50 }; $w | Should -Not -BeNullOrEmpty; Start-Sleep 2
            $s = New-WslcSession $p $Gadgets; Get-Output $s (New-Stage Add-Count) | Should -Be 1; (Get-MxcContainer -PolicyName $p.Name | Where-Object Kind -eq Session).StartTime | Should -Be $w.StartTime; $s.Dispose()
        } finally { Set-MxcWarmPool $p 0 }
        Wait-WslcGone | Should -BeTrue
    }
    It 'serve remoting, from a folder of the container''s own' {
        $p = New-WslcPolicy; $e = [Collections.Generic.Dictionary[string, string]]::new()
        $request = [Microsoft.PowerShell.Mxc.MxcLaunchRequest]::new($p, [Microsoft.PowerShell.Mxc.MxcProcessSpec]::new('pwsh -NoProfile -NoLogo -s', '/opt', $e, 0)); $request.GetType().GetProperty('AllowUnenforced').SetValue($request, $true)
        $r = $remoting.OpenRunspace($request, $null)
        try { $shell = [powershell]::Create(); $shell.Runspace = $r; $shell.AddScript('[Environment]::CurrentDirectory; $IsLinux').Invoke() | Should -Be '/opt', $true } finally { $shell.Dispose(); $r.Dispose() }
        Wait-WslcGone | Should -BeTrue
    }
}
