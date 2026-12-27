# The information records of a contained script, in real containers. The source Microsoft.PowerShell.Mxc and the tag
# MxcStateBackflow say what the host applied to the user's session, so nothing from a container may carry them.
BeforeAll {
    . "$PSScriptRoot/RealSetup.ps1"
    $box = New-Sandbox $TestDrive
    $work = $box.Work
    $policy = $box.Policy
    Set-Location $work

    # Each record says which one it is, so that nothing can pass because a record went missing.
    $forge = {
        # PowerShell's -eq and -contains skip characters that are not shown, and ignore case.
        $like = @{
            plain  = 'MxcStateBackflow'
            space  = "Mxc$([char]0x200b)StateBackflow"
            hyphen = "MxcState$([char]0x00ad)Backflow"
            case   = 'MXCSTATEBACKFLOW'
        }
        $sources = @{
            plain  = 'Microsoft.PowerShell.Mxc'
            space  = "Microsoft.PowerShell.$([char]0x200b)Mxc"
            hyphen = "Microsoft.Power$([char]0x00ad)Shell.Mxc"
            case   = 'microsoft.powershell.mxc'
        }
        foreach ($kind in $like.Keys) {
            $record = [Management.Automation.InformationRecord]::new("forged $kind", $sources[$kind])
            $record.Tags.AddRange([string[]] @($like[$kind], 'own', $like[$kind]))
            $PSCmdlet.WriteInformation($record)
        }
        $record = [Management.Automation.InformationRecord]::new('honest', 'its own source')
        $record.Tags.Add('MxcStateBackflowNot')
        $PSCmdlet.WriteInformation($record)
    }
    # $PSCmdlet exists only in an advanced script block.
    $forge = [scriptblock]::Create("[CmdletBinding()] param() $forge")

    function Test-Records($Records) {
        @($Records).Count | Should -Be 5 -Because 'each record arrives once'
        $byData = @{}
        foreach ($r in $Records) { $byData["$($r.MessageData)"] = $r }
        $byData.Keys | Sort-Object | Should -Be 'forged case', 'forged hyphen', 'forged plain', 'forged space', 'honest'
        foreach ($kind in 'plain', 'space', 'hyphen', 'case') {
            $r = $byData["forged $kind"]
            $r | Should -BeOfType ([Management.Automation.InformationRecord])
            $r.Tags | Should -Contain own -Because $kind
            $r.Tags | Should -Not -Contain MxcStateBackflow -Because $kind
            $r.Source | Should -BeExactly '' -Because $kind
        }
        $byData['honest'].Tags | Should -Contain MxcStateBackflowNot
        $byData['honest'].Source | Should -BeExactly 'its own source'
    }
}

Describe 'A contained record cannot claim to be the host''s' {
    It 'through Invoke-MxcCommand' {
        Test-Records @(Invoke-MxcCommand -MxcPolicy $policy $forge 6>&1)
    }
    It 'through Invoke-MxcCommand with pipeline input' {
        $each = [scriptblock]::Create("[CmdletBinding()] param() end { `$null = @(`$input); & { $forge } }")
        Test-Records @(1, 2 | Invoke-MxcCommand -MxcPolicy $policy $each 6>&1)
    }
    # The redirection of the caller's stream 6 is what once took the records round the check, so: every form of it.
    It 'through Invoke-MxcCommand with <Name>' -ForEach @(
        @{ Name = 'a caller''s -InformationVariable, without a redirection'; Run = {
                function Invoke-Outer { [CmdletBinding()] param() Invoke-MxcCommand -MxcPolicy $policy $forge }
                Invoke-Outer -InformationVariable seen
                Invoke-MxcCommand -MxcPolicy $policy $forge -InformationVariable own
                Test-Records @($own)
                $seen
            }
        }
        @{ Name = '*>&1'; Run = { Invoke-MxcCommand -MxcPolicy $policy $forge *>&1 } }
        @{ Name = 'a redirection around the call'; Run = { & { Invoke-MxcCommand -MxcPolicy $policy $forge } 6>&1 } }
        @{ Name = '-InformationAction Continue'; Run = { Invoke-MxcCommand -MxcPolicy $policy $forge -InformationAction Continue 6>&1 } }
    ) {
        Test-Records @(. $Run)
    }
    It 'through Start-MxcJob' {
        $job = Start-MxcJob -MxcPolicy $policy $forge
        try { Test-Records @($job | Receive-Job -Wait 6>&1) }
        finally { $job | Remove-Job -Force }
    }
    It 'in the Information stream of the Start-MxcJob job' {
        $job = Start-MxcJob -MxcPolicy $policy $forge
        try {
            $null = $job | Wait-Job
            Test-Records @($job.Information)
        }
        finally { $job | Remove-Job -Force }
    }
    It 'through Invoke-MxcLearning (only Windows has learning mode)' -Skip:(-not $IsWindows) {
        $all = @(Invoke-MxcLearning -MxcPolicy $policy $forge 6>&1 3>$null)
        Test-Records @($all | Where-Object { $_ -is [Management.Automation.InformationRecord] })
    }
}

Describe 'Checking the records changes nothing else' {
    It 'passes output as it is: order, nulls, collections and records that are only output' {
        $out = @(Invoke-MxcCommand -MxcPolicy $policy {
                1
                $null
                , @(2, 3)
                Write-Information 'merged in the container' -Tags MxcStateBackflow 6>&1
                4
            } 6>$null)
        $out.Count | Should -Be 5
        $out[0] | Should -Be 1
        $out[1] | Should -BeNullOrEmpty
        @($out[2]) | Should -Be 2, 3
        # Data that looks like a record is no record: the stream it is in says what it is.
        $out[3] | Should -Not -BeOfType ([Management.Automation.InformationRecord])
        "$($out[3])" | Should -Be 'merged in the container'
        $out[4] | Should -Be 4
    }
    It 'keeps errors in the error stream, and $? false' {
        $out = @(Invoke-MxcCommand -MxcPolicy $policy { 'a'; Write-Error 'boom'; Write-Information 'i'; 'b' } 2>&1 6>$null)
        $succeeded = $?
        $out.Count | Should -Be 3
        $out[1] | Should -BeOfType ([Management.Automation.ErrorRecord])
        "$($out[1])" | Should -Be 'boom'
        $succeeded | Should -BeFalse
    }
    It 'drops the records under -InformationAction Ignore' {
        @(Invoke-MxcCommand -MxcPolicy $policy { Write-Information 'x'; Write-Host 'y' } -InformationAction Ignore 6>&1).Count | Should -Be 0
    }
    # Under Continue, Write-Host's text appears twice: once from the container's host call and once from the record
    # that Invoke-Command writes. It did so before the records were checked, so only its presence is required there.
    It 'still shows Write-Host and Write-Information on the console, for <Name>' -ForEach @(
        @{ Name = 'the default'; More = '' }
        @{ Name = '-InformationAction Continue'; More = '-InformationAction Continue' }
        @{ Name = 'the preference Continue'; More = ''; Preference = "`$InformationPreference = 'Continue'" }
    ) {
        $quoted = $work.Replace("'", "''")
        # The child keeps its audit records itself, as this process does, and so off this computer's log.
        $collect = "$PSScriptRoot/../../Runtime/tests/CollectAudit.ps1".Replace("'", "''")
        $script = @"
. '$collect'
Set-Location '$quoted'
`$policy = New-MxcPolicy -Name Shown -ForPowerShell | Add-MxcFileRule -ReadWrite '$quoted'
$Preference
Invoke-MxcCommand -MxcPolicy `$policy { Write-Host ('host' + 'mark'); Write-Information ('info' + 'mark') } $More
"audited=`$(`$auditRecords.Count)"
"@
        Set-Content "$work/shown.ps1" $script
        $text = (& $pwshExe -NoProfile -NonInteractive -File "$work/shown.ps1" 2>&1) -join "`n"
        $text | Should -Match 'audited=[1-9]'
        $hostShown = [regex]::Matches($text, 'hostmark').Count
        if ($Name -eq 'the default') { $hostShown | Should -Be 1 -Because $text }
        else { $hostShown | Should -BeGreaterThan 0 -Because $text }
        [regex]::Matches($text, 'infomark').Count | Should -Be ($Name -eq 'the default' ? 0 : 1) -Because $text
    }
}
