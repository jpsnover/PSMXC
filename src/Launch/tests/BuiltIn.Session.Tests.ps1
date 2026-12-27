# -MxcPolicy on New-PSSession and Enter-PSSession, in real containers. CollectAudit.ps1, through RealSetup.ps1, keeps the audit records.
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

Describe 'New-PSSession -MxcPolicy' {
    It 'is a session that Invoke-Command uses, keeps its state, is listed, and ends its container when removed' {
        $mine = New-Named Session
        $s = New-PSSession -MxcPolicy $mine -Name contained
        try {
            $s | Should -BeOfType ([Management.Automation.Runspaces.PSSession])
            $s.Name | Should -Be 'contained'
            (Get-PSSession -Name contained).InstanceId | Should -Be $s.InstanceId
            @(Get-MxcContainer -PolicyName $mine.Name).Count | Should -Be 1
            Invoke-Command -Session $s { $kept = 'kept' }
            Invoke-Command -Session $s { $kept; Get-Content $using:secret -ErrorAction Ignore; (Get-Location).Path } | Should -Be 'kept', $work
        }
        finally { Remove-PSSession $s }
        $limit = [datetime]::Now.AddSeconds(30)
        while (@(Get-MxcContainer -PolicyName $mine.Name -ErrorAction Ignore) -and [datetime]::Now -lt $limit) { Start-Sleep -Milliseconds 100 }
        @(Get-MxcContainer -PolicyName $mine.Name -ErrorAction Ignore).Count | Should -Be 0
        Get-PSSession -Name contained -ErrorAction Ignore | Should -BeNullOrEmpty
    }
    It 'runs in the language mode of the policy' {
        $constrained = New-Named Mode
        $constrained.Sidecar.LanguageMode = 'ConstrainedLanguage'
        $s = New-PSSession -MxcPolicy $constrained
        try { Invoke-Command -Session $s { "$($ExecutionContext.SessionState.LanguageMode)" } | Should -Be 'ConstrainedLanguage' }
        finally { Remove-PSSession $s }
    }
    It 'fills -MxcDenialVariable when the session is removed (not on Linux or macOS: only Windows records denials)' -Skip:(-not $IsWindows) {
        $s = New-PSSession -MxcPolicy $policy -MxcDenialVariable denied
        Invoke-Command -Session $s { Get-Content $using:secret -ErrorAction Ignore }
        Remove-PSSession $s
        $limit = [datetime]::Now.AddSeconds(30)
        while (-not @($denied).Count -and [datetime]::Now -lt $limit) { Start-Sleep -Milliseconds 100 }
        @($denied).Resource -match [regex]::Escape((Split-Path $secret -Leaf)) | Should -Not -BeNullOrEmpty
    }
    It 'refuses two names' {
        (Get-Failure { New-PSSession -MxcPolicy $policy -Name a, b }).FullyQualifiedErrorId | Should -BeLike 'MxcUnsupportedParameter,*'
    }
}

Describe 'Enter-PSSession -MxcPolicy' {
    It 'enters a contained session that "exit" leaves' {
        $setup = "$work/enter.ps1"
        Set-Content $setup @"
`$env:MXC_TEST_MODULE = '$($env:MXC_TEST_MODULE.Replace("'", "''"))'
. '$PSScriptRoot/RealSetup.ps1'
`$inHost = 'host'
Set-Location '$work'
`$policy = New-MxcPolicy -Name Typed -ForPowerShell | Add-MxcFileRule -ReadWrite '$work'
"@
        $out = Invoke-TypedHost $pwshExe @(
            ". '$setup'"
            'Enter-PSSession -MxcPolicy $policy'
            "`"inside=`$([bool]`$inHost) secret=`$(Get-Content '$secret' -ErrorAction Ignore)`""
            'exit'
            'Start-Sleep 2'
            '"back=$([bool]$inHost)"'
        )
        $out | Should -Match 'inside=False secret=(\r|\n|$)'
        $out | Should -Match 'back=True'
    }
}

