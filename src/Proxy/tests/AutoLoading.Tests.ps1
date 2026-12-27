# Contained auto-loading (design D51), with doubles for the policy and session services.
BeforeAll {
    . $PSScriptRoot/ProxyTest.ps1; . $PSScriptRoot/ContainedAsk.ps1
    # The double can't run a command, so a call through a proxy ends with this error, after the import.
    function Get-Outcome([scriptblock] $Do) { try { "$(& $Do)" } catch { $_.FullyQualifiedErrorId.Split(',')[0] } }
}
AfterAll { Remove-Ask }

Describe 'Auto-loading' {
    BeforeEach { Reset-Ask }
    It 'loads an ordinary module as before' {
        Get-AskPlain | Should -Be 'host AskPlain'
        AskPlain\Get-AskPlain | Should -Be 'host AskPlain'
        $MxcRanInHost | Should -Be AskPlain
    }
    It 'contains a module that asks for it: <Case>' -ForEach @(@{ Case = 'by name'; Do = { Get-AskYes } }, @{ Case = 'qualified'; Do = { AskYes\Get-AskYes } }, @{ Case = 'through an alias'; Do = { Set-Alias ask Get-AskYes; ask } }
        @{ Case = 'without Get-'; Do = { AskYes } }, @{ Case = 'by a string'; Do = { & 'Get-AskYes' } }, @{ Case = 'Get-Command'; Do = { Get-Command Get-AskYes } }, @{ Case = 'from a module'; Do = { & (New-Module { }) { Get-AskYes } } }) {
        $null = Get-Outcome $Do
        (Get-Module AskYes).MxcPolicy.Name | Should -Be own
        # Auto-loading imports into the global scope, wherever the command is used.
        Test-Path function:global:Get-AskYes | Should -BeTrue
        $MxcRanInHost | Should -BeNullOrEmpty
    }
    It 'contains what a rule in $PSModuleMxcPolicy matches, and nothing else' {
        $global:PSModuleMxcPolicy = @{ Match = @{ Name = 'AskPl*' }; MxcPolicy = 'Untrusted' }
        $null = Get-Outcome { Get-AskPlain }
        (Get-Module AskPlain).MxcPolicy.Name | Should -Be Untrusted
        Get-AskOther | Should -Be 'host AskOther'
        $MxcRanInHost | Should -Be AskOther
    }
    It 'sees $PSModuleMxcPolicy set in a function that calls the command' {
        function Use-Rule { $PSModuleMxcPolicy = @{ MxcPolicy = 'Untrusted' }; Get-Outcome { Get-AskPlain } }
        $null = Use-Rule
        (Get-Module AskPlain).MxcPolicy.Name | Should -Be Untrusted
    }
    It 'refuses the command when the module can''t be contained: <Case>' -ForEach @(@{ Case = 'no policy'; Do = { Get-AskNoPolicy -Any 1 }; Id = 'MxcPolicyRequired' }, @{ Case = 'a broken key'; Do = { Get-AskBroken }; Id = 'MxcManifestKeyInvalid' }
        @{ Case = 'qualified'; Do = { AskNoPolicy\Get-AskNoPolicy }; Id = 'MxcPolicyRequired' }, @{ Case = 'it would load a contained one'; Do = { Get-AskNeeds }; Id = 'MxcRequiredModuleContained' }) {
        foreach ($i in 1..2) { Get-Outcome $Do | Should -Be $Id }
        $MxcRanInHost | Should -BeNullOrEmpty
    }
    It 'says which command, why, and with which policy' {
        $e = try { Get-AskNoPolicy } catch { $_ }
        "$e" | Should -BeLike "'Get-AskNoPolicy' was not run, because its module was not loaded: AskNoPolicy must be contained*"
        $e.Exception | Should -BeOfType Microsoft.PowerShell.Mxc.MxcException
    }
    It 'refuses every module, but no program, while $PSModuleMxcPolicy can''t be used' {
        $global:PSModuleMxcPolicy = @{ Match = @{ Nam = 'x' }; MxcPolicy = 'Untrusted' }
        Get-Outcome { Get-AskPlain } | Should -Be MxcDefaultPolicyInvalid
        hostname | Should -Not -BeNullOrEmpty
        $MxcRanInHost | Should -BeNullOrEmpty
    }
    It 'refuses a command that the module turns out not to have in its container' {
        $before = $Sessions.Metadata['AskYes']
        New-AskModule AskTwin $asks -Commands Get-AskTwin, Get-AskGone
        $Sessions.Metadata['AskTwin'] = New-Metadata -Name AskTwin -Version 1.0 -Commands @(@{ name = 'Get-AskTwin'; kind = 'Function'; parameters = @() })
        Get-Outcome { Get-AskGone } | Should -Be MxcCommandNotProxied
        $MxcRanInHost | Should -BeNullOrEmpty
    }
    It 'leaves PowerShell''s own commands alone under a rule for <Case> (design D52)' -ForEach @(@{ Case = 'every module'; Rule = "@{ MxcPolicy = 'Untrusted' }" }, @{ Case = 'unsigned modules'; Rule = "@{ Match = @{ Signed = `$false }; MxcPolicy = 'Untrusted' }" }) {
        # In a new process, where these modules are not loaded yet.
        $script = "Microsoft.PowerShell.Core\Import-Module '$env:MXC_TEST_MODULE'; `$PSModuleMxcPolicy = $Rule; '[1]' | ConvertFrom-Json; (Get-Item .).Exists; [bool](ConvertTo-SecureString x -AsPlainText -Force); try { Get-AskPlain } catch { `$_.FullyQualifiedErrorId }"
        $r = & ([Environment]::ProcessPath) -NoProfile -NonInteractive -Command $script
        $r[0..2] | Should -Be 1, True, True
        $r[3] | Should -BeLike 'MxcPolicyNotFound*'
    }
    It 'reports an unknown command as before' {
        Get-Outcome { Get-NoSuchThingAnywhere } | Should -Be CommandNotFoundException
        $global:PSModuleMxcPolicy = @{ MxcPolicy = 'Untrusted' }
        Get-Outcome { Get-NoSuchThingAnywhere } | Should -Be CommandNotFoundException
    }
    It 'stays off with $PSModuleAutoLoadingPreference None, and for unqualified names with ModuleQualified' {
        foreach ($preference in 'None', 'ModuleQualified') {
            $global:PSModuleAutoLoadingPreference = $preference
            try { Get-Outcome { Get-AskYes } | Should -Be CommandNotFoundException; Get-Module AskYes | Should -BeNullOrEmpty }
            finally { Remove-Variable PSModuleAutoLoadingPreference -Scope Global }
        }
    }
    It 'notices a module that is added, and a new version that asks' {
        Get-Outcome { Get-AskTwin2 } | Should -Be CommandNotFoundException
        New-AskModule AskTwin2 $asks AskTwin2/1.0
        $null = Get-Outcome { Get-AskTwin2 }
        (Get-Module AskTwin2).MxcPolicy.Name | Should -Be own
        $MxcRanInHost | Should -BeNullOrEmpty
    }
}

Describe 'The lookup handler' {
    BeforeAll {
        # Each in a runspace of its own, because the handler belongs to one.
        function Invoke-Fresh([string] $Script, [switch] $IgnoreErrors) {
            $ps = [powershell]::Create()
            try { $ps.AddScript($Script).AddArgument($env:MXC_TEST_MODULE).Invoke(); if ($ps.HadErrors -and -not $IgnoreErrors) { throw $ps.Streams.Error[0] } } finally { $ps.Dispose() }
        }
    }
    It 'calls the one that was there, and puts it back when our module is removed' {
        $r = Invoke-Fresh @'
param($module)
$global:seen = 0; $x = $ExecutionContext.InvokeCommand
$x.PreCommandLookupAction = { $global:seen++ }; $mine = $x.PreCommandLookupAction
Import-Module $module; $ours = $x.PreCommandLookupAction -ne $mine
$global:seen = 0; $null = Get-Date; $during = $seen
Remove-Module Microsoft.PowerShell.Mxc
$ours; $during -gt 0; $x.PreCommandLookupAction -eq $mine; (Get-Command Import-Module).Source
'@
        $r | Should -Be $true, $true, $true, 'Microsoft.PowerShell.Core'
    }
    It 'respects an answer that the earlier handler gave' {
        Invoke-Fresh @'
param($module)
$ExecutionContext.InvokeCommand.PreCommandLookupAction = { param($n, $e) if ($n -eq 'Get-Answer') { $e.CommandScriptBlock = { 'answered' } } }
Import-Module $module; Get-Answer
'@ | Should -Be answered
    }
    It 'survives an earlier handler that throws' {
        Invoke-Fresh @'
param($module)
$ExecutionContext.InvokeCommand.PreCommandLookupAction = { throw 'no' }
Import-Module $module; $PSModuleMxcPolicy = @{ Match = @{ Nam = 'x' }; MxcPolicy = 'x' }
try { Get-NoSuchThingAnywhere } catch { $_.FullyQualifiedErrorId }
'@ -IgnoreErrors | Should -Be MxcDefaultPolicyInvalid
    }
    It 'leaves a handler alone that was set after it' {
        Invoke-Fresh @'
param($module)
Import-Module $module; $x = $ExecutionContext.InvokeCommand; $global:ours = $x.PreCommandLookupAction
$x.PreCommandLookupAction = { param($n, $e) $global:later++; $ours.Invoke($n, $e) }; $later1 = $x.PreCommandLookupAction
Remove-Module Microsoft.PowerShell.Mxc
$x.PreCommandLookupAction -eq $later1; (Get-Date) -is [datetime]
'@ | Should -Be $true, $true
    }
    It 'is there again after our module is imported again' {
        Invoke-Fresh @'
param($module)
Import-Module $module; Import-Module $module -Force; Remove-Module Microsoft.PowerShell.Mxc; $null -eq $ExecutionContext.InvokeCommand.PreCommandLookupAction
Import-Module $module; $null -ne $ExecutionContext.InvokeCommand.PreCommandLookupAction
'@ | Should -Be $true, $true
    }
}
