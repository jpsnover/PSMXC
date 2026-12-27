# What -MxcPolicy on a built-in command refuses, in real containers. CollectAudit.ps1, through RealSetup.ps1, keeps the audit records.
BeforeAll {
    . "$PSScriptRoot/RealSetup.ps1"
    $box = New-Sandbox $TestDrive
    $work = $box.Work
    $secret = $box.Secret
    $policy = $box.Policy
    Set-Location $work

    function New-Named([string] $Prefix) {
        New-MxcPolicy -Name "$Prefix$([guid]::NewGuid().ToString('n').Substring(0, 8))" -ForPowerShell | Add-MxcFileRule -ReadWrite $work
    }
    # Its parameter must not have the name of a variable that the block reads: the block sees this scope.
    function Get-Failure([scriptblock] $Attempt) {
        try { $null = & $Attempt } catch { return $_ }
    }
}

Describe 'A parameter that a contained run cannot honour' {
    It '<Command> -<Parameter> is an error that names it, and nothing runs' -ForEach @(
        @{ Command = 'Start-Process'; Parameter = 'Verb'; Value = 'open' }
        @{ Command = 'Start-Process'; Parameter = 'Credential'; Value = 'credential' }
        @{ Command = 'Start-Process'; Parameter = 'WindowStyle'; Value = 'Hidden' }
        @{ Command = 'Start-Process'; Parameter = 'LoadUserProfile'; Value = $true }
        @{ Command = 'Start-Process'; Parameter = 'UseNewEnvironment'; Value = $true }
        @{ Command = 'Start-Job'; Parameter = 'Credential'; Value = 'credential' }
        @{ Command = 'Start-Job'; Parameter = 'FilePath'; Value = 'x.ps1' }
        @{ Command = 'Start-Job'; Parameter = 'InitializationScript'; Value = { 1 } }
        @{ Command = 'Start-Job'; Parameter = 'PSVersion'; Value = '5.1' }
        @{ Command = 'Invoke-Command'; Parameter = 'ComputerName'; Value = 'elsewhere' }
        @{ Command = 'Invoke-Command'; Parameter = 'FilePath'; Value = 'x.ps1' }
        @{ Command = 'Invoke-Command'; Parameter = 'NoNewScope'; Value = $true }
        @{ Command = 'Invoke-Command'; Parameter = 'ThrottleLimit'; Value = 2 }
        @{ Command = 'Invoke-Command'; Parameter = 'Credential'; Value = 'credential' }
        @{ Command = 'New-PSSession'; Parameter = 'ComputerName'; Value = 'elsewhere' }
        @{ Command = 'New-PSSession'; Parameter = 'Credential'; Value = 'credential' }
        @{ Command = 'Enter-PSSession'; Parameter = 'ComputerName'; Value = 'elsewhere' }
        @{ Command = 'Enter-PSSession'; Parameter = 'Id'; Value = 1 }
    ) {
        if ($Value -is [string] -and $Value -eq 'credential') { $Value = [pscredential]::new('nobody', (ConvertTo-SecureString 'x' -AsPlainText -Force)) }
        $arguments = @{ MxcPolicy = $policy; $Parameter = $Value }
        # What the command would otherwise run, which must not.
        $marker = "Set-Content '$work/refused.txt' x"
        if ($Command -eq 'Start-Process' -and $Parameter -ne 'FilePath') { $arguments.FilePath = 'pwsh'; $arguments.ArgumentList = '-NoProfile', '-Command', $marker }
        if ($Command -in 'Start-Job', 'Invoke-Command' -and $Parameter -ne 'FilePath') { $arguments.ScriptBlock = [scriptblock]::Create($marker) }
        $e = Get-Failure { & $Command @arguments -ErrorAction Stop }
        $e.FullyQualifiedErrorId | Should -BeLike 'MxcUnsupportedParameter,*'
        $e.TargetObject | Should -Be $Parameter
        "$e" | Should -Match "-$Parameter "
        Test-Path "$work/refused.txt" | Should -BeFalse
    }
    It 'refuses it in an abbreviated spelling too' {
        $e = Get-Failure { Invoke-Command -MxcPolicy $policy -Comp elsewhere { 1 } }
        $e.FullyQualifiedErrorId | Should -BeLike 'MxcUnsupportedParameter,*'
        $e.TargetObject | Should -Be ComputerName
    }
    It '<Command> without <Parameter> says that it needs it' -ForEach @(
        @{ Command = 'Start-Process'; Parameter = 'FilePath' }
        @{ Command = 'Start-Job'; Parameter = 'ScriptBlock' }
        @{ Command = 'Invoke-Command'; Parameter = 'ScriptBlock' }
    ) {
        $e = Get-Failure { & $Command -MxcPolicy $policy }
        $e.FullyQualifiedErrorId | Should -BeLike 'MxcParameterRequired,*'
        "$e" | Should -Match $Parameter
    }
}

Describe 'A policy that cannot be used' {
    It '<Command> is refused, and nothing runs' -ForEach @(
        @{ Command = 'Start-Process'; Launch = { param($p) Start-Process pwsh -ArgumentList '-NoProfile', '-Command', "Set-Content '$work/bad.txt' x" -Wait -MxcPolicy $p } }
        @{ Command = 'Start-Job'; Launch = { param($p) Start-Job -MxcPolicy $p { Set-Content "$using:work/bad.txt" x } } }
        @{ Command = 'Invoke-Command'; Launch = { param($p) Invoke-Command -MxcPolicy $p { Set-Content "$using:work/bad.txt" x } } }
        @{ Command = 'New-PSSession'; Launch = { param($p) New-PSSession -MxcPolicy $p } }
    ) {
        foreach ($bad in 'no-such-policy', 42, '') {
            $e = Get-Failure { & $Launch $bad }
            $e | Should -Not -BeNullOrEmpty -Because "'$bad'"
            $e.FullyQualifiedErrorId | Should -Match 'Mxc|ParameterArgumentValidationError' -Because "'$bad'"
        }
        $e = Get-Failure { & $Launch $null }
        $e | Should -Not -BeNullOrEmpty
        Test-Path "$work/bad.txt" | Should -BeFalse
    }
}

