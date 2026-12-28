# What Launch opens over PowerShell remoting, in real WSL containers. They need an image with PowerShell in the store of
# MXC's daemon, which is not the store of one-off containers, so these tests need no turns.
BeforeDiscovery { . "$PSScriptRoot/../../Runtime/tests/WslcImage.ps1"; $hasPwsh = Test-WslcPwsh }

Describe 'PowerShell in a WSL container (Windows with wslc and a PowerShell image)' -Skip:(-not $hasPwsh) {
    BeforeAll {
        . "$PSScriptRoot/../../Runtime/tests/CollectAudit.ps1"
        . "$PSScriptRoot/../../Runtime/tests/WslcImage.ps1"
        $work = (New-Item -ItemType Directory (Join-Path $TestDrive 'Wslc Work')).FullName
        $secret = Join-Path (New-Item -ItemType Directory (Join-Path $TestDrive secret)).FullName s.txt
        Set-Content $secret TOPSECRET
        $policy = New-MxcPolicy -Containment Wslc | Add-MxcFileRule -ReadWrite $work
        $policy.ExtensionJson['wslc'] = @{ image = $wslcImage } | ConvertTo-Json -Compress

        function ConvertTo-ContainerPath([string] $Path) {
            '/mnt/' + $Path.Substring(0, 1).ToLowerInvariant() + $Path.Substring(2).Replace('\', '/')
        }
        $there = ConvertTo-ContainerPath $work
        $start = "$PWD"
    }
    BeforeEach { Set-Location $work }
    AfterAll { Set-Location $start }

    It 'Invoke-MxcCommand runs contained, in the current folder under the container''s name for it' {
        $tag = 'from-host'
        $hidden = ConvertTo-ContainerPath $secret
        $r = Invoke-MxcCommand -MxcPolicy $policy {
            [pscustomobject]@{ Linux = $IsLinux; Location = "$PWD"; Tag = $using:tag; Sees = (Test-Path $using:hidden) }
            Set-Content made.txt made
        }
        $r.Linux | Should -BeTrue
        $r.Location | Should -BeExactly $there
        $r.Tag | Should -Be 'from-host'
        $r.Sees | Should -BeFalse
        Get-Content (Join-Path $work made.txt) | Should -Be 'made'
    }

    It 'runs under the policy''s language mode, set after the location' {
        $restricted = $policy.psobject.BaseObject.Clone()
        $restricted.Sidecar.LanguageMode = 'ConstrainedLanguage'
        Invoke-MxcCommand -MxcPolicy $restricted { "$($ExecutionContext.SessionState.LanguageMode) $PWD" } |
            Should -BeExactly "ConstrainedLanguage $there"
    }

    It 'Start-MxcJob runs contained' {
        Start-MxcJob -MxcPolicy $policy { "$IsLinux $PWD" } | Receive-Job -Wait -AutoRemoveJob | Should -BeExactly "True $there"
    }

    It 'New-PSSession gives a session for Invoke-Command' {
        $session = New-PSSession -MxcPolicy $policy
        try { Invoke-Command -Session $session { "$IsLinux $PWD" } | Should -BeExactly "True $there" }
        finally { Remove-PSSession $session }
    }

    It '<Verb> takes typed input, and exit comes back and ends the container' -ForEach @(
        @{ Verb = 'Enter-MxcSession' }
        @{ Verb = 'Enter-PSSession' }
    ) {
        $image = $policy.ExtensionJson['wslc']
        $typed = @(
            ". '$PSScriptRoot/../../Runtime/tests/CollectAudit.ps1'"
            "Set-Location '$work'"
            "`$p = New-MxcPolicy -Containment Wslc | Add-MxcFileRule -ReadWrite '$work'"
            "`$p.ExtensionJson['wslc'] = '$image'"
            "$Verb -MxcPolicy `$p"
            '"inside $IsLinux $PWD"'
            'exit'
            # The shell may read this line while the session is still closing, and then drops it.
            'Start-Sleep 1'
            'for ($i = 0; @(Get-MxcContainer).Count -and $i -lt 300; $i++) { Start-Sleep -Milliseconds 100 }'
            '"outside $IsLinux $(@(Get-MxcContainer).Count)"'
        )
        $info = [Diagnostics.ProcessStartInfo]::new((Join-Path $PSHOME pwsh.exe))
        foreach ($argument in '-NoProfile', '-NoLogo', '-Command', '-') { $info.ArgumentList.Add($argument) }
        $info.RedirectStandardInput = $info.RedirectStandardOutput = $info.RedirectStandardError = $true
        $child = [Diagnostics.Process]::Start($info)
        $out = $child.StandardOutput.ReadToEndAsync()
        $err = $child.StandardError.ReadToEndAsync()
        foreach ($line in $typed) { $child.StandardInput.WriteLine($line) }
        $child.StandardInput.Close()
        if (-not $child.WaitForExit(120000)) { $child.Kill($true); throw 'The shell did not end.' }
        $out.Result | Should -Match ([regex]::Escape("inside True $there")) -Because $err.Result
        $out.Result | Should -Match 'outside False 0' -Because $err.Result
    }
}
