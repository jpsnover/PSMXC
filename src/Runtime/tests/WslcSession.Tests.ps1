# Sessions in real WSL containers. They need an image with PowerShell in the store of MXC's daemon, which is not the
# store of create-and-run containers, so these files need no turns.
BeforeDiscovery { . "$PSScriptRoot/WslcImage.ps1"; $hasPwsh = Test-WslcPwsh }
BeforeAll {
    . "$PSScriptRoot/Helpers.ps1"; . "$PSScriptRoot/WslcImage.ps1"
    $Stateful = Join-Path $PSScriptRoot Modules Stateful Stateful.psm1; $start = "$PWD"
}
AfterAll { Set-Location $start }

Describe 'A session in a WSL container (Windows with wslc and a PowerShell image)' -Skip:(-not $hasPwsh) {
    BeforeAll { $p = New-WslcPolicy; $s = New-WslcSession $p $Gadgets, $Stateful; $work = $p.ReadWritePaths[0] }
    AfterAll { $s.Dispose() }
    AfterEach { Set-Location $start }
    It 'runs the image''s pwsh, one for all calls' {
        $info = Get-Output $s (New-Stage Get-LoadInfo); $info.Machine | Should -BeLike '/mnt/c/*'
        1..3 | ForEach-Object { Get-Output $s (New-Stage Add-Count) } | Should -Be 1, 2, 3
        (Get-Output $s (New-Stage Get-LoadInfo)).Id | Should -Be $info.Id; $s.State | Should -Be Open; $s.ProcessId | Should -BeNullOrEmpty
        @(Get-WslcContainer).Count | Should -Be 1
    }
    It 'passes pipeline input and several stages' {
        Get-Output $s ((New-Stage Write-Many @{ Count = 5 }), (New-Stage Select-Object @{ First = 2 } ''), (New-Stage Use-Item)) | Should -Be 'i:begin', 'i:m1', 'i:m2', 'i:end'
    }
    It 'follows the caller''s location, under the name that the container has for it' {
        $sub = (New-Item -ItemType Directory (Join-Path $work 'MiXed [1]')).FullName; Set-Location -LiteralPath $sub.ToLowerInvariant()
        $there = '/mnt/' + $sub.Substring(0, 1).ToLowerInvariant() + $sub.Substring(2).Replace('\', '/')
        $state = Get-Output $s (New-Stage Get-State @{} Stateful); $state.Location | Should -BeLike "*/MiXed ``[1``]"; $state.Location | Should -Be $there; $state.Cwd | Should -Be $there
    }
    It 'takes a changed variable but never this computer''s PATH' {
        $old = $env:PATH; $env:MXC_T_OWN = 'now'; $env:PATH += ';C:\added'
        try { (Get-Output $s (New-Stage Get-State @{} Stateful)).Own | Should -Be now; Get-Output $s (New-Stage Get-Item @{ Path = 'env:PATH' } Microsoft.PowerShell.Management) | ForEach-Object Value | Should -Not -BeLike '*added*' }
        finally { $env:PATH = $old; $env:MXC_T_OWN = $null }
    }
    It 'cannot see a folder that is not granted' {
        $secret = Join-Path $TestDrive secret; $null = New-Item -ItemType Directory $secret; Set-Content (Join-Path $secret s.txt) TOPSECRET
        $there = '/mnt/' + $secret.Substring(0, 1).ToLowerInvariant() + $secret.Substring(2).Replace('\', '/') + '/s.txt'
        $r = Invoke-Stage $s (New-Stage Test-Read @{ Path = $there }); @($r | Where-Object Kind -eq Output).Count | Should -Be 0; @($r | Where-Object Kind -eq Error).Count | Should -BeGreaterThan 0
    }
    It 'cannot write to a folder that is granted to read only' {
        $there = '/mnt/c' + $PSScriptRoot.Substring(2).Replace('\', '/') + '/Modules/written.txt'
        $null = Invoke-Stage $s (New-Stage Set-Content @{ Path = $there; Value = 'x' } Microsoft.PowerShell.Management); Join-Path $PSScriptRoot Modules written.txt | Should -Not -Exist
    }
    It 'is listed, and stopped by the name of its policy but not by the id 0' {
        $c = Get-MxcContainer -PolicyName $p.Name; $c.Kind | Should -Be Session; "$c" | Should -BeLike 'WSL container (*'
        Stop-MxcContainer -Id 0 -ErrorAction SilentlyContinue -ErrorVariable e; $e.FullyQualifiedErrorId | Should -BeLike 'MxcContainerNotFound*'; $s.State | Should -Be Open
        Stop-MxcContainer -PolicyName $p.Name; Wait-WslcGone | Should -BeTrue; $s.State | Should -Be Closed
    }
}

Describe 'What a module in a WSL container changes (Windows with wslc and a PowerShell image)' -Skip:(-not $hasPwsh) {
    It 'reaches the caller where the policy lets it, as a folder of this computer' {
        $p = New-WslcPolicy; $p.Sidecar.StateSync = 'Bidirectional'; $s = New-WslcSession $p $Stateful
        try {
            $sub = (New-Item -ItemType Directory (Join-Path $p.ReadWritePaths[0] sub)).FullName; Set-Location $p.ReadWritePaths[0]; $null = Get-Output $s (New-Stage Get-State @{} Stateful)
            $null = Invoke-Stage $s (New-Stage Set-State @{ Path = 'sub' } Stateful); "$PWD" | Should -Be $sub
            $null = Invoke-Stage $s (New-Stage Set-State @{ Path = '/opt' } Stateful); "$PWD" | Should -Be $sub
        } finally { Set-Location $start; $s.Dispose() }
    }
}
