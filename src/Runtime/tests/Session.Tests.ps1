BeforeAll { . "$PSScriptRoot/Helpers.ps1"; $session = New-TestSession }
AfterAll { $session.Dispose() }

Describe 'A contained session' {
    It 'runs an exported command in the container' {
        $info = Get-Output $session (New-Stage Get-LoadInfo)
        $info.LoadMode | Should -Be FullLanguage
        $info.Id | Should -Not -Be $PID
        $session.State | Should -Be Open
    }
    It 'cannot read what the policy does not grant' {
        $secret = Join-Path $TestDrive secret.txt; Set-Content $secret TOPSECRET
        $r = Invoke-Stage $session (New-Stage Test-Read @{ Path = $secret })
        @($r | Where-Object Kind -eq Output).Count | Should -Be 0
        @($r | Where-Object Kind -eq Error).Count | Should -BeGreaterThan 0
    }
    It 'keeps the module''s state between calls' {
        Get-Output $session (New-Stage Add-Count) | Should -Be 1
        Get-Output $session (New-Stage Add-Count) | Should -Be 2
    }
    It 'feeds pipeline input through begin, process and end' {
        Get-Output $session (New-Stage Use-Item) -In 1, 2 | Should -Be 'i:begin', 'i:1', 'i:2', 'i:end'
        Get-Output $session (New-Stage Use-Item) -In @() | Should -Be 'i:begin', 'i:end'
        Get-Output $session (New-Stage Use-Item) | Should -Be 'i:begin', 'i:', 'i:end'
    }
    It 'runs a fused pipeline of several stages, and built-in commands between them' {
        $stages = (New-Stage Write-Many @{ Count = 5 }), (New-Stage Select-Object @{ First = 2 } ''), (New-Stage Use-Item)
        Get-Output $session $stages | Should -Be 'i:begin', 'i:m1', 'i:m2', 'i:end'
    }
    It 'runs the built-in filters under NoLanguage, named by their module' {
        $core = 'Microsoft.PowerShell.Core'; $utility = 'Microsoft.PowerShell.Utility'; $in = 3, 9, 7, 9 | ForEach-Object { [pscustomobject]@{ Id = $_ } }
        $filter = New-Stage Where-Object ([ordered]@{ Property = 'Id'; GT = $true; Value = 5 }) $core
        Get-Output $session ($filter, (New-Stage Sort-Object @{ Property = 'Id' } $utility), (New-Stage ForEach-Object @{ MemberName = 'Id' } $core), (New-Stage Get-Unique @{} $utility)) -In $in | Should -Be 7, 9
        (Get-Output $session (New-Stage Measure-Object @{ Property = 'Id'; Sum = $true } $utility) -In $in).Sum | Should -Be 28
        @(Get-Output $session (New-Stage Group-Object @{ Property = 'Id' } $utility) -In $in).Count | Should -Be 3
        @(Get-Output $session (New-Stage Get-ChildItem @{ LiteralPath = (Join-Path $PSScriptRoot Modules Gadgets) } 'Microsoft.PowerShell.Management')).Count | Should -Be 3
    }
    It 'runs an exported alias' { (Get-Output $session (New-Stage gg @{ Name = 'a' })).Name | Should -Be a }
    It 'ends the upstream, and only that, when a later stage wants no more' {
        $stages = (New-Stage Get-Endless), (New-Stage Select-Object @{ First = 3 } ''), (New-Stage Sort-Object @{ Descending = $true } '')
        Get-Output $session $stages | Should -Be 3, 2, 1
        Get-Output $session (New-Stage Get-Cleaned) | Should -BeTrue
        Get-Output $session (New-Stage Select-Object @{ First = 1 } '') -In 1, 2, 3 | Should -Be 1
    }
    It 'returns null, single items and arrays as they were' {
        $r = @(Invoke-Stage $session (New-Stage Get-Null) | Where-Object Kind -eq Output)
        $r.Count | Should -Be 3
        $r[0].Data | Should -BeNullOrEmpty; $r[1].Data | Should -Be 1; @($r[2].Data).Count | Should -Be 2
    }
    It 'sends an object as it was when written, not as the module changed it later' {
        $r = @(Invoke-Stage $session (New-Stage Get-Mutable) | Where-Object Kind -eq Output)
        $r[0].Data.Count | Should -Be 1; $r[1].Data.Count | Should -Be 2
    }
    It 'evaluates script properties in the module' { (Get-Output $session (New-Stage Get-Scripted)).Calc | Should -Match '^x.*ran$' }
    It 'passes a secure string in and back' {
        Get-Output $session (New-Stage Get-Secret @{ Value = (ConvertTo-SecureString 'pw1' -AsPlainText -Force) }) | Should -Be pw1
    }
    It 'reports $LASTEXITCODE only when the command set it' {
        $null = Invoke-Stage $session (New-Stage Get-Native); $lastExit | Should -Be 5
        $null = Invoke-Stage $session (New-Stage Get-Simple); $lastExit | Should -BeNullOrEmpty
        (Invoke-Stage $session (New-Stage Stop-Exit))[-1].Data | Should -BeNullOrEmpty; $lastExit | Should -Be 7
    }
    It 'refuses a command the module does not export, a script file and a program' {
        foreach ($s in (New-Stage Get-Item), (New-Stage No-Such), (New-Stage pwsh @{} ''), (New-Stage (Join-Path $PSScriptRoot Modules Broken Broken.psm1) @{} '')) {
            (Invoke-Stage $session $s)[-1].Data.ErrorRecord.FullyQualifiedErrorId | Should -Match 'CommandNotFound'
        }
    }
}

Describe 'Streams' {
    BeforeAll { $r = @(Invoke-Stage $session (New-Stage Write-Streams)); $by = $r | Group-Object { "$($_.Kind)" } -AsHashTable -AsString }
    It 'arrive in the order they were written, each once' {
        "$($r.Kind)" | Should -Be 'Output Error Warning Verbose Debug Information Information Progress Output Completed'
        $by.Output.Data | Should -Be 's out', 's last'
    }
    It 'keep their content' {
        $e = $by.Error[0].Data
        $e | Should -BeOfType System.Management.Automation.ErrorRecord
        $e.FullyQualifiedErrorId | Should -Be "Oops,Write-Streams"; $e.TargetObject | Should -Be 42; "$e" | Should -Be 's error'
        $by.Warning[0].Data.Message | Should -Be 's warning'; $by.Verbose[0].Data.Message | Should -Be 's verbose'; $by.Debug[0].Data.Message | Should -Be 's debug'
        $by.Information[0].Data.MessageData.Tag | Should -Be s; $by.Information[0].Data.Tags | Should -Be x, y
        $by.Progress[0].Data.Activity | Should -Be 's activity'; $by.Progress[0].Data.PercentComplete | Should -Be 50
    }
    It 'carry Write-Host once, as a real host message' {
        $h = $by.Information[1].Data
        $h.MessageData | Should -BeOfType System.Management.Automation.HostInformationMessage
        $h.MessageData.Message | Should -Be 's host'; $h.MessageData.ForegroundColor | Should -Be Red; $h.MessageData.NoNewLine | Should -BeTrue
        $h.Tags | Should -Contain PSHOST; $h.Tags | Should -Not -Contain FORWARDED
    }
    It 'name the stage that wrote them' {
        $r = Invoke-Stage $session ((New-Stage Write-Streams @{ Tag = 'a' }), (New-Stage Write-Streams @{ Tag = 'b' }))
        foreach ($x in $r | Where-Object Kind -in Warning, Error) { $x.StageIndex | Should -Be $("$($x.Data)" -like 'a *' ? 0 : 1) }
        @($r | Where-Object Kind -eq Warning).Count | Should -Be 3
        @($r | Where-Object Kind -eq Output).StageIndex | Select-Object -Unique | Should -Be 1
    }
}

Describe 'Terminating errors' {
    It '<Command> has StatementOnly <Only>' -ForEach @(
        @{ Command = 'Stop-Hard'; Only = $false; Id = 'thrown' }, @{ Command = 'Stop-Statement'; Only = $true; Id = 'Ended,Stop-Statement' }, @{ Command = 'Stop-Preference'; Only = $false; Id = 'PathNotFound,Microsoft.PowerShell.Commands.GetItemCommand' }
    ) {
        $e = (Invoke-Stage $session (New-Stage $Command))[-1].Data
        $e | Should -BeOfType Microsoft.PowerShell.Mxc.MxcTerminatingException
        $e.StatementOnly | Should -Be $Only; $e.ErrorRecord.FullyQualifiedErrorId | Should -Be $Id; $e.StageIndex | Should -Be 0
    }
    It 'name the stage, and cannot be caught by an earlier one' {
        $r = @(Invoke-Stage $session ((New-Stage Test-Catch), (New-Stage Stop-Hard)) -In 1)
        $r[-1].Data.StageIndex | Should -Be 1; "$($r[-1].Data.ErrorRecord)" | Should -Be thrown
        @($r | Where-Object Kind -eq Output).Count | Should -Be 0
    }
    It 'leave the session usable' { Get-Output $session (New-Stage Get-Simple) | Should -Be 0 }
}
