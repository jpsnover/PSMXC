# Statements of the specification that no other file proves (t/73). Real containers.
BeforeAll {
    . "$PSScriptRoot/Helpers.ps1"; $Statements = Join-Path $PSScriptRoot Modules Statements Statements.psm1; $flags = [Reflection.BindingFlags]'Instance,Static,Public,NonPublic'
    function Get-FromIt([string] $Command, [hashtable] $With = @{}, $From = $s) { Get-Output $From (New-Stage $Command $With Statements) }
}

Describe 'What the caller has set' {
    BeforeAll { $s = New-TestSession -Module $Statements }
    AfterAll { $s.Dispose() }
    It 'reaches the module at the next call: all eight preference variables' {
        $names = 'Error', 'Warning', 'Verbose', 'Debug', 'Information', 'Progress', 'WhatIf', 'Confirm'
        foreach ($set in @('Stop', 'Ignore', 'Continue', 'Continue', 'Continue', 'Ignore', $true, 'Low'), @('Continue', 'Stop', 'Ignore', 'Ignore', 'Stop', 'Stop', $false, 'None')) {
            $seen = & {
                $ErrorActionPreference, $WarningPreference, $VerbosePreference, $DebugPreference, $InformationPreference, $ProgressPreference, $WhatIfPreference, $ConfirmPreference = $set
                Get-FromIt Get-Preferences
            }
            for ($n = 0; $n -lt 8; $n++) { $seen[$names[$n]] | Should -Be "$($set[$n])" -Because $names[$n] }
        }
    }
    It 'reaches the module at the next call: the encoding of the console' {
        $old = [Console]::OutputEncoding
        try { foreach ($name in 'iso-8859-1', 'utf-8', 'us-ascii') { [Console]::OutputEncoding = [Text.Encoding]::GetEncoding($name); Get-FromIt Get-Encoding | Should -Be $name } } finally { [Console]::OutputEncoding = $old }
        Get-FromIt Get-Encoding | Should -Be $old.WebName
    }
}

Describe 'The environment of a container' {
    BeforeAll {
        $secret = 'MXC_T_TOKEN_1', 'MXC_T_MYSECRET', 'MXC_T_PASSWORD', 'MXC_T_APIKEY', 'MXC_T_CREDENTIALS'; $names = @($secret) + 'MXC_T_PLAIN'
        function Set-All($Value) { foreach ($n in $names) { [Environment]::SetEnvironmentVariable($n, $Value) } }
    }
    AfterEach { Set-All $null; $s.Dispose() }
    # Set before the start they would come with the start, and set after it with the next call.
    It 'has no variable that the default filter names, whether set before the start or after it' {
        Set-All 'before'; $s = New-TestSession -Module $Statements
        Get-FromIt Get-Variables @{ Name = $names } | Should -Be (@($secret -replace '$', '=') + 'MXC_T_PLAIN=before')
        Set-All 'after'; Get-FromIt Get-Variables @{ Name = $names } | Should -Be (@($secret -replace '$', '=') + 'MXC_T_PLAIN=after')
    }
    It 'follows the filter of the policy instead when it has one' {
        Set-All 'before'; $p = New-SessionPolicy; $p.Sidecar.EnvironmentDeny = [string[]]'*PLAIN*'; $o = [Microsoft.PowerShell.Mxc.MxcSessionOptions]@{ Dedicated = $true }
        $s = $sessions.GetOrCreate($p, $o); $s.AddModule($Statements)
        Get-FromIt Get-Variables @{ Name = $names } | Should -Be (@($secret -replace '$', '=before') + 'MXC_T_PLAIN=')
        Set-All 'after'; Get-FromIt Get-Variables @{ Name = $names } | Should -Be (@($secret -replace '$', '=after') + 'MXC_T_PLAIN=')
    }
}

Describe 'The server of a session' {
    It 'needs no network and no folder to write to: PSRP goes over its standard pipes' {
        $p = [Microsoft.PowerShell.Mxc.MxcPolicy]@{ Name = 'Pipes'; UiDisable = $false }
        foreach ($folder in $PSHOME, (Join-Path (Split-Path $env:MXC_TEST_MODULE) container), (Split-Path $Statements)) { $p.ReadOnlyPaths.Add($folder) }
        $p.EgressAllow.Count + $p.IngressAllow.Count + $p.ReadWritePaths.Count | Should -Be 0; $p.Sidecar.OnUngrantedLocation = 'Ignore'
        $s = $sessions.GetOrCreate($p, [Microsoft.PowerShell.Mxc.MxcSessionOptions]@{ Dedicated = $true }); $s.AddModule($Statements)
        $listener = [Net.Sockets.TcpListener]::new([ipaddress]::Loopback, 0); $listener.Start(); $port = $listener.LocalEndpoint.Port
        try {
            Get-Output $s (New-Stage Use-Text @{ Text = '!' } Statements) -In a, b | Should -Be 'a!', 'b!'
            (Get-FromIt Get-Launch)[-1] | Should -BeIn '-s', '-ServerMode'
            $c = [Net.Sockets.TcpClient]::new(); $c.Connect('127.0.0.1', $port); $c.Connected | Should -BeTrue; $c.Dispose()       # from here it can be reached
            Get-FromIt Connect-Port @{ Port = $port } | Should -Be 'not connected'
        } finally { $listener.Stop(); $s.Dispose() }
    }
}

Describe 'Stages of a pipeline' {
    # Each text would leave a file, or another output, if anything put it into a script.
    It 'are sent as names and values, and no text in them is run' {
        $s = New-TestSession -Module $Statements; $work = $s.Policy.ReadWritePaths[0]; $mark = Join-Path $work ran.txt
        try {
            foreach ($text in "`$(Set-Content '$mark' x)", "'; Set-Content '$mark' x; '", "`"; Set-Content '$mark' x #", "| Set-Content '$mark'", "`n Set-Content '$mark' x`n", '$PID', '-Text') {
                $stages = (New-Stage Use-Text @{ Text = $text } Statements), (New-Stage Select-Object @{ First = 1 } ''), (New-Stage Use-Text @{ Text = $text } Statements)
                Get-Output $s $stages -In @('in') | Should -BeExactly "in$text$text"
                foreach ($stage in (New-Stage "Use-Text$text" @{} Statements), (New-Stage "Use-Text $text" @{} ''), (New-Stage Use-Text @{ "Text $text" = 1 } Statements)) {
                    (Invoke-Stage $s @((New-Stage Use-Text @{ Text = 'x' } Statements), $stage))[-1].Data | Should -Not -BeNullOrEmpty -Because $text
                }
            }
            Test-Path $mark | Should -BeFalse; $s.State | Should -Be Open
            Get-Output $s (New-Stage Set-Content @{ Path = $mark; Value = 'x' } Microsoft.PowerShell.Management); Test-Path $mark | Should -BeTrue      # it could have been written
        } finally { $s.Dispose() }
    }
}

Describe 'An object from a container' {
    It 'has as many levels as its type says there, and one level when it says nothing: <Type>' -ForEach @(
        @{ Type = 'Statements.Deep'; Levels = 5 }, @{ Type = 'Statements.Flat'; Levels = 2 }, @{ Type = 'Statements.Plain'; Levels = 2 }) {
        $s = New-TestSession -Module $Statements
        try { $o = Get-FromIt Get-Nested @{ Type = $Type }; $levels = 0; while ($o -isnot [string]) { $levels++; $o.Level | Should -Be $levels; $o = $o.Next }; $levels | Should -Be $Levels } finally { $s.Dispose() }
    }
}

Describe 'A session that is used thousands of times' {
    It 'stays correct, and neither side keeps what is over' {
        $s = New-TestSession -Module $Statements; $n = 0; $text = 'x' * 20KB
        function Use-It([int] $Times) { for ($i = 0; $i -lt $Times; $i++) { $script:n++; $r = Get-Output $s (New-Stage Add-Call @{ InputObject = "$script:n $text" } Statements); if ($r -cne "$script:n $text") { throw "Call $script:n returned '$("$r"[0..20] -join '')'." } } }
        function Get-Both { [GC]::Collect(); [GC]::WaitForPendingFinalizers(); [GC]::GetTotalMemory($true); Get-FromIt Get-Memory }
        try {
            $script:n = 0; Use-It 500; $before = Get-Both; Use-It 2500; $after = Get-Both
            Get-FromIt Get-Calls | Should -Be 3000; $s.State | Should -Be Open
            # What went through was 100 MB on each side (20 KB of text take 40 KB in memory).
            ($after[0] - $before[0]) / 1MB | Should -BeLessThan 20 -Because 'this side'; ($after[1] - $before[1]) / 1MB | Should -BeLessThan 20 -Because 'the container'
        } finally { $s.Dispose() }
    }
}

Describe 'A PowerShell from the Microsoft Store (MSIX)' {
    # Its folder is below WindowsApps, by which it is known. Here is one: the same files, under such a folder.
    It 'is not used for a container, and the error says what to install' {
        $there = Join-Path (New-Work store) WindowsApps Microsoft.PowerShell_7; $null = New-Item -ItemType Directory $there; $exe = Split-Path $pwsh -Leaf
        foreach ($i in Get-ChildItem $PSHOME) {
            if ($i.Name -eq $exe) { Copy-Item $i.FullName $there }
            elseif ($i.PSIsContainer) { $null = New-Item -ItemType ($IsWindows ? 'Junction' : 'SymbolicLink') (Join-Path $there $i.Name) -Value $i.FullName }
            elseif ($IsWindows) { $null = New-Item -ItemType HardLink (Join-Path $there $i.Name) -Value $i.FullName }
            else { Copy-Item $i.FullName $there }       # .NET would follow a link, and find its real folder
        }
        $script = Join-Path $TestDrive store.ps1
        Set-Content $script "`$env:MXC_PWSH_PATH = `$null; `"home=`$PSHOME`"; . '$PSScriptRoot/Helpers.ps1'; try { `"found=`$(`$launcher.ResolveContainedPwsh())`" } catch { `"error=`$(`$_.Exception.GetBaseException().ErrorId) `$(`$_.Exception.GetBaseException().Message)`" }"
        $out = (& (Join-Path $there $exe) -NoProfile -File $script) -join "`n"; $out | Should -Match 'home=.*WindowsApps'
        # Where another PowerShell is installed for the whole computer, that one is used.
        $installed = @($IsWindows ? "$env:ProgramFiles/PowerShell/*/$exe" : $IsMacOS ? "/usr/local/microsoft/powershell/7/$exe" : "/opt/microsoft/powershell/7/$exe" | Get-Item -ErrorAction Ignore)
        if ($installed) { $out | Should -Match 'found='; $out | Should -Not -Match 'found=.*WindowsApps' } else { $out | Should -Match 'error=MxcPwshNotFound .*MSI or ZIP.*MXC_PWSH_PATH' }
    }
}
