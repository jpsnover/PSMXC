# A contained server runs with the execution policy in effect on the host. The host's comes from a scope the container cannot
# read: here the process scope, an environment variable that the MXC policy keeps out. The user's own setting is never touched.
BeforeAll {
    . "$PSScriptRoot/Helpers.ps1"
    $name = 'PSExecutionPolicyPreference'; $before = [Environment]::GetEnvironmentVariable($name)
    $Stateful = Join-Path $PSScriptRoot Modules Stateful Stateful.psm1
    function Set-HostPolicy([string] $Value) { [Environment]::SetEnvironmentVariable($name, $Value) }
    function New-HiddenPolicy([string] $Name = 'Hidden') { $p = New-SessionPolicy $Name; $p.Sidecar.EnvironmentDeny.Add('PSExecutionPolicy*'); $p }
    function Open-Session($Policy, [string] $Module = $Stateful) {
        $o = [Microsoft.PowerShell.Mxc.MxcSessionOptions]::new(); $o.Dedicated = $true; $s = $sessions.GetOrCreate($Policy, $o); $s.AddModule($Module); $s
    }
    function Get-Contained($Session) { "$([Microsoft.PowerShell.ExecutionPolicy][int](Get-Output $Session (New-Stage Get-ExecutionPolicy @{} '')))" }
    # Marked as downloaded and not signed: RemoteSigned and stricter refuse it.
    function New-Downloaded($Policy) {
        $file = Join-Path $Policy.ReadWritePaths[0] Downloaded.psm1; Set-Content $file 'function Get-Downloaded { "ran" }'
        Set-Content $file -Stream Zone.Identifier "[ZoneTransfer]`nZoneId=3"; $file
    }
}

Describe 'The execution policy in a container' -Skip:(-not $IsWindows) {
    AfterEach { Set-HostPolicy $before; if ($s) { $s.Dispose() }; if ($rs) { $rs.Dispose() } }
    It 'is the one in effect on the host, whatever scope it comes from: <_> (Windows: only it has execution policies)' -ForEach Bypass, AllSigned {
        Set-HostPolicy $_; $s = Open-Session (New-HiddenPolicy)
        if ($_ -eq 'AllSigned') { { Get-Output $s (New-Stage Get-State @{} Stateful) } | Should -Throw '*not digitally signed*' }
        else { Get-Contained $s | Should -Be $_ }
        [Environment]::GetEnvironmentVariable($name) | Should -Be $_
    }
    It 'lets a module load that loads in-process (Windows)' {
        Set-HostPolicy Bypass; $p = New-HiddenPolicy; $file = New-Downloaded $p
        Import-Module $file; try { Get-Downloaded | Should -Be ran } finally { Remove-Module Downloaded }
        $s = Open-Session $p $file; Get-Output $s (New-Stage Get-Downloaded @{} Downloaded) | Should -Be ran
    }
    It 'is sent without state sync too (Windows)' {
        Set-HostPolicy Bypass; $p = New-HiddenPolicy; $p.Sidecar.StateSync = 'None'; $s = Open-Session $p; Get-Contained $s | Should -Be Bypass
    }
    It 'follows a change that the host makes for its process (Windows)' {
        Set-HostPolicy Bypass; $s = Open-Session (New-HiddenPolicy); Get-Contained $s | Should -Be Bypass
        Set-HostPolicy Unrestricted; Get-Contained $s | Should -Be Unrestricted
        # Another variable changes: the policy stays.
        $env:MXC_T_MODE = 'x'; try { (Get-Output $s (New-Stage Get-State @{} Stateful)).Mode | Should -Be x; Get-Contained $s | Should -Be Unrestricted } finally { $env:MXC_T_MODE = $null }
        Set-HostPolicy $null; Get-Contained $s | Should -Be "$(Get-ExecutionPolicy)"
    }
    It 'cannot be changed on the host by the container, whatever the MXC policy lets back (Windows)' {
        Set-HostPolicy RemoteSigned; $p = New-SessionPolicy; $p.Sidecar.StateSync = 'Bidirectional'; $p.Sidecar.EnvironmentBackflow = '*'; $s = Open-Session $p
        $r = Invoke-Stage $s (New-Stage Set-State @{ Variables = @{ $name = 'Bypass'; MXC_T_BACK = 'y' } } Stateful)
        try { $env:MXC_T_BACK | Should -Be y } finally { $env:MXC_T_BACK = $null }
        [Environment]::GetEnvironmentVariable($name) | Should -Be RemoteSigned; "$(@($r | Where-Object Kind -eq Information).Data.MessageData)" | Should -Not -Match $name
    }
    It 'is also that of plain remoting, unless the caller chose one (Windows)' {
        Set-HostPolicy Bypass; $w = New-Work; $p = New-TestPolicy $w
        foreach ($chosen in $null, 'Unrestricted') {
            $q = New-ServerRequest $p $w; if ($chosen) { $q.Process.Environment[$name] = $chosen }
            $rs = $remoting.OpenRunspace($q, $null); $shell = [powershell]::Create(); $shell.Runspace = $rs
            try { "$([Microsoft.PowerShell.ExecutionPolicy][int]$shell.AddCommand('Get-ExecutionPolicy').Invoke()[0])" | Should -Be ($chosen ?? 'Bypass') } finally { $shell.Dispose(); $rs.Dispose() }
        }
    }
}

Describe 'A warm pool, when the host''s execution policy changes' -Skip:(-not $IsWindows) {
    It 'gives out only containers that have the one of now (Windows: only it has execution policies)' {
        $p = New-HiddenPolicy WarmPolicy; Set-HostPolicy AllSigned
        try {
            Set-MxcWarmPool $p 1; for ($i = 0; $i -lt 800 -and -not ($old = Get-MxcContainer -PolicyName WarmPolicy | Where-Object Kind -eq Warm); $i++) { Start-Sleep -Milliseconds 50 }
            Set-HostPolicy Bypass; $file = New-Downloaded $p; $s = Open-Session $p $file
            Get-Output $s (New-Stage Get-Downloaded @{} Downloaded) | Should -Be ran; $s.ProcessId | Should -Not -Be $old.Id; Wait-Gone $old.Id | Should -BeTrue
        } finally { Set-HostPolicy $before; Set-MxcWarmPool $p 0; if ($s) { $s.Dispose() } }
    }
}

Describe 'Off Windows' -Skip:$IsWindows {
    It 'nothing is added to the environment (Linux and macOS have no execution policies)' {
        $s = Open-Session (New-SessionPolicy) $Gadgets
        try { Get-Contained $s | Should -Be Unrestricted; Get-Output $s (New-Stage Test-Path @{ LiteralPath = "Env:$name" } '') | Should -BeFalse }
        finally { $s.Dispose() }
    }
}
