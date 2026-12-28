# Real WSL containers, from the threads that callers use: pwsh runs commands on a single-threaded apartment by default.
BeforeDiscovery {
    $hasImages = $IsWindows -and (Test-Path (Join-Path $env:ProgramFiles 'WSL/wslc.exe')) -and
        (Test-Path (Join-Path ([IO.Path]::GetTempPath()) 'mxc-wslc-sessions/storage.vhdx'))
}
BeforeAll {
    . "$PSScriptRoot/Helpers.ps1"
    . "$PSScriptRoot/WslcStore.ps1"
    # Runs the block in a runspace whose thread has this apartment, and returns what it writes.
    function Invoke-In([string] $Apartment, [scriptblock] $Block, [object[]] $Arguments) {
        $runspace = [runspacefactory]::CreateRunspace(); $runspace.ApartmentState = $Apartment; $runspace.ThreadOptions = 'ReuseThread'; $runspace.Open()
        $shell = [powershell]::Create(); $shell.Runspace = $runspace
        try {
            $null = $shell.AddScript($Block); foreach ($a in $Arguments) { $null = $shell.AddArgument($a) }
            $shell.Invoke(); if ($shell.HadErrors) { throw $shell.Streams.Error[0] }
        } finally { $shell.Dispose(); $runspace.Dispose() }
    }
}

Describe 'A create-and-run WSL container (Windows with wslc and pulled images)' {
    BeforeAll {
        Enter-WslcStore
        $work = New-Work
        $policy = New-TestPolicy $work; $policy.Containment = 'wslc'; $policy.ReadOnlyPaths.Clear()
        $policy.UiDisable = $false; $policy.UiInjection = $true; $policy.Clipboard = 'All'
        function New-WslRequest([string] $CommandLine) {
            [Microsoft.PowerShell.Mxc.MxcLaunchRequest]::new($policy, [Microsoft.PowerShell.Mxc.MxcProcessSpec]::new($CommandLine, $work, [Collections.Generic.Dictionary[string, string]]::new(), 0))
        }
    }
    AfterAll { Exit-WslcStore }
    It 'gives its output and exit code to a caller on an <Apartment> thread that <How> (Windows with wslc and pulled images)' -Skip:(-not $hasImages) -ForEach @(
        @{ Apartment = 'STA'; How = 'waits' }, @{ Apartment = 'STA'; How = 'asks until it has ended' }, @{ Apartment = 'MTA'; How = 'waits' }
    ) {
        $out = Invoke-In $Apartment {
            param($launcher, $request, $how)
            "$([Threading.Thread]::CurrentThread.GetApartmentState())"
            $p = $launcher.Start($request)
            try {
                $exit = if ($how -eq 'waits') { $p.WaitForExitAsync() }
                [IO.StreamReader]::new($p.StandardOutput).ReadToEnd().Trim()
                $end = [datetime]::Now.AddSeconds(20); while (-not $exit -and -not $p.HasExited -and [datetime]::Now -lt $end) { Start-Sleep -Milliseconds 50 }
                $p.WaitForExitAsync().Result; $p.HasExited
            } finally { $p.Dispose() }
        } $launcher, (New-WslRequest "/bin/sh -c 'echo hi; exit 3'"), $How
        $out | Should -Be $Apartment, 'hi', 3, $true
    }
    It 'is refused with a clear error while another uses the image store (Windows with wslc and pulled images)' -Skip:(-not $hasImages) {
        $first = $launcher.Start((New-WslRequest "/bin/sh -c 'echo up; sleep 100'"))
        try {
            [IO.StreamReader]::new($first.StandardOutput).ReadLine() | Should -Be up
            $e = Get-MxcError { $second = $launcher.Start((New-WslRequest "/bin/sh -c 'echo two'")); try { $second.WaitForExitAsync().GetAwaiter().GetResult() } finally { $second.Dispose() } }
            $e.ErrorId, $e.Field, $e.Policy.Name | Should -Be MxcWslcStoreBusy, wslc.storagePath, $policy.Name; $e.Message | Should -BeLike '*Wait until*'
        } finally { $first.Dispose() }
        $third = $launcher.Start((New-WslRequest "/bin/sh -c 'echo three'")); try { [IO.StreamReader]::new($third.StandardOutput).ReadToEnd().Trim() | Should -Be three } finally { $third.Dispose() }
    }
    It 'is ended by a caller on an STA thread (Windows with wslc and pulled images)' -Skip:(-not $hasImages) {
        $out = Invoke-In STA {
            param($launcher, $request)
            $p = $launcher.Start($request)
            try { [IO.StreamReader]::new($p.StandardOutput).ReadLine(); $p.Kill(); $p.WaitForExitAsync().Wait(10000); $p.HasExited } finally { $p.Dispose() }
        } $launcher, (New-WslRequest "/bin/sh -c 'echo up; sleep 100'")
        $out | Should -Be 'up', $true, $true
    }
}
