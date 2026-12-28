# What Launch's errors say and carry (docs/error-messages.md), where no other file of Launch looks at it: a stable
# ErrorId, the values at hand, what to do next, the cause, and no argument that could be a secret.
BeforeAll {
    . "$PSScriptRoot/TestSetup.ps1"
    $work = (New-Item -ItemType Directory (Join-Path $TestDrive work)).FullName
    $policy = New-TestPolicy $work
    Set-Location $work
    $PSNativeCommandMxcPolicy = $null
    $module = $env:MXC_TEST_MODULE
    $pwshExe = $mxc.Launcher.Pwsh

    # Runs a script in a pwsh of its own, which has this module's command lookup to itself.
    function Invoke-Alone([string] $Script) {
        $file = Join-Path $TestDrive "$([guid]::NewGuid().ToString('n')).ps1"
        Set-Content $file $Script
        & $pwshExe -NoProfile -ExecutionPolicy Bypass -File $file $module $work 2>&1 | ForEach-Object { "$_" }
    }
}

Describe 'A refused launch says why and what to do, and carries the policy' {
    It 'does not repeat a batch argument, which could be a secret (batch files exist only on Windows)' -Skip:(-not $IsWindows) {
        $batch = Join-Path $work tool.cmd
        Set-Content $batch '@echo off'
        $e = Get-TerminatingError { Start-MxcProcess $batch 'one', 'hunter2%x' -MxcPolicy $policy }
        $e.FullyQualifiedErrorId | Should -BeLike 'MxcUnsafeBatchArgument,*'
        $e.Exception.Message | Should -Match 'argument 2 contains a percent sign'
        "$($e.Exception.Message) $($e.ErrorDetails.Message)" | Should -Not -Match 'hunter2'
    }

    It 'says that a file has no execute permission, and how to give it (Unix file modes)' -Skip:$IsWindows {
        Set-Content "$work/noexec" '#!/bin/sh'
        $e = Get-TerminatingError { Start-MxcProcess ./noexec -MxcPolicy $policy }
        $e.Exception.Message | Should -Match 'no execute permission.*chmod \+x'
    }

    It 'says that there is no such file, or no such program on the PATH' {
        (Get-TerminatingError { Start-MxcProcess ./none -MxcPolicy $policy }).Exception.Message | Should -Match 'there is no file'
        (Get-TerminatingError { Start-MxcProcess mxc-none -MxcPolicy $policy }).Exception.Message | Should -Match 'on the PATH'
    }

    It 'names process.env for a variable it cannot pass' {
        $e = Get-TerminatingError { Start-MxcProcess pwsh -MxcPolicy $policy -Environment @{ 'a=b' = '1' } }
        $e.Exception.Message | Should -Match 'process\.env'
        $e.TargetObject.Name | Should -Be 'TestPolicy'
    }

    It 'says which redirect could not be opened, and keeps the cause' {
        $e = Get-TerminatingError { Start-MxcProcess pwsh -MxcPolicy $policy -RedirectStandardOutput (Join-Path $work no/such/out.txt) }
        $e.FullyQualifiedErrorId | Should -BeLike 'MxcRedirectFailed,*'
        $e.Exception.Message | Should -Match '-RedirectStandardOutput .*out\.txt.* to write it'
        $e.Exception.InnerException | Should -BeOfType ([IO.IOException])
        $e.TargetObject.Name | Should -Be 'TestPolicy'
    }
}

Describe 'Errors of a program that the command lookup replaces' {
    It 'keeps a stable ErrorId for a pwsh -MxcPolicy without a value' {
        $e = Get-TerminatingError { pwsh -MxcPolicy $null -Command 1 }
        $e.FullyQualifiedErrorId | Should -BeLike 'MxcPolicyRequired*'
        $e.Exception.Message | Should -Match 'Write pwsh -MxcPolicy'
    }

    It 'keeps a stable ErrorId for a plain pwsh in the statement of one with -MxcPolicy' {
        $out = Invoke-Alone @'
param($Module, $Work)
Import-Module $Module
try { pwsh -NoProfile -Command 1 | pwsh -MxcPolicy nothing -Command 2 } catch { $_.FullyQualifiedErrorId }
'@
        "$out" | Should -Match 'MxcPwshStatementMixed'
    }

    It 'runs nothing, with its cause, when it cannot be decided how to contain the program' {
        $out = Invoke-Alone @'
param($Module, $Work)
Import-Module $Module
Add-Type -IgnoreWarnings -WarningAction SilentlyContinue 'public class Unreadable : System.Management.Automation.PSVariable {
    public Unreadable() : base("PSNativeCommandMxcPolicy") { }
    public override object Value { get { throw new System.InvalidOperationException("cannot-read-it"); } set { } } }'
$ExecutionContext.SessionState.PSVariable.Set([Unreadable]::new())
$pwsh = Join-Path $PSHOME ($IsWindows ? 'pwsh.exe' : 'pwsh')
try { & $pwsh -NoProfile -Command "Set-Content '$Work/ran.txt' ran" }
catch { "id=$($_.FullyQualifiedErrorId)"; "message=$($_.Exception.Message)"; "cause=$($null -ne $_.Exception.InnerException)" }
"ran=$(Test-Path "$Work/ran.txt")"
'@
        $out -join "`n" | Should -Match 'id=MxcContainmentUndecided'
        $out -join "`n" | Should -Match 'was not run: .*cannot-read-it'
        $out | Should -Contain 'cause=True'
        $out | Should -Contain 'ran=False'
    }

    It 'warns once when an earlier lookup handler fails, and still contains the program' {
        $out = Invoke-Alone @'
param($Module, $Work)
$ExecutionContext.InvokeCommand.PostCommandLookupAction = [EventHandler[System.Management.Automation.CommandLookupEventArgs]] { throw 'earlier-handler-broke' }
$WarningPreference = 'Stop'
Import-Module $Module
$global:PSNativeCommandMxcPolicy = 'mxc-no-such-policy'
$pwsh = Join-Path $PSHOME ($IsWindows ? 'pwsh.exe' : 'pwsh')
foreach ($n in 1, 2) { try { & $pwsh -NoProfile -Command "Set-Content '$Work/uncontained.txt' ran" } catch { "refused=$($_.FullyQualifiedErrorId)" } }
"ran=$(Test-Path "$Work/uncontained.txt")"
'@
        @($out -match 'earlier-handler-broke').Count | Should -Be 1
        @($out -match '^refused=').Count | Should -Be 2
        $out | Should -Contain 'ran=False'
    }
}

Describe 'A failure after the launch keeps MXC''s own ErrorId' {
    It 'for <_>' -ForEach 'Start-MxcProcess', 'Invoke-MxcNative' {
        $out = Invoke-Alone @"
. '$PSScriptRoot/TestSetup.ps1'
Add-Type -IgnoreWarnings -WarningAction SilentlyContinue -ReferencedAssemblies (Join-Path (Split-Path `$env:MXC_TEST_MODULE) 'Microsoft.PowerShell.Mxc.Contracts.dll'), 'System.Runtime', 'System.Collections' @'
using System; using System.IO; using System.Threading; using System.Threading.Tasks; using System.Collections.Generic; using Microsoft.PowerShell.Mxc;
public sealed class LostProcess : IMxcProcess {
    public int Id { get { return 1; } } public bool HasExited { get { return true; } }
    public Stream StandardInput { get { return null; } } public Stream StandardOutput { get { return null; } } public Stream StandardError { get { return null; } }
    public Task<int> WaitForExitAsync(CancellationToken c) { return Task.FromException<int>(new MxcException("MxcLaunchFailed", "lost-it")); }
    public void Kill() { } public IReadOnlyList<MxcDenial> GetDenials() { return new MxcDenial[0]; } public void Dispose() { } }
public sealed class LostLauncher : IMxcLauncher {
    public string ResolveContainedPwsh() { return "pwsh"; }
    public IMxcProcess Start(MxcLaunchRequest r) { return new LostProcess(); } }
'@
[Microsoft.PowerShell.Mxc.MxcServices]::Register[Microsoft.PowerShell.Mxc.IMxcLauncher]([LostLauncher]::new())
Set-Location '$work'
`$p = New-TestPolicy '$work'
try {
    if ('$_' -eq 'Start-MxcProcess') { Start-MxcProcess `$mxc.Launcher.Pwsh -MxcPolicy `$p -Wait -ErrorAction Stop }
    else { Invoke-MxcNative -MxcPolicy `$p -MxcFilePath `$mxc.Launcher.Pwsh }
}
catch { "id=`$(`$_.FullyQualifiedErrorId)" }
"@
        "$out" | Should -Match 'id=MxcLaunchFailed,'
    }
}

Describe 'Where the denial report cannot be made (the folders follow the environment only outside Windows)' -Skip:$IsWindows {
    BeforeAll {
        $saved = $env:XDG_DATA_HOME, $env:TMPDIR
        $locked = (New-Item -ItemType Directory (Join-Path $TestDrive locked)).FullName
        chmod 500 $locked
    }
    AfterAll { $env:XDG_DATA_HOME, $env:TMPDIR = $saved; chmod 700 $locked }

    It 'takes the next folder with a warning, and refuses with the cause when there is none' {
        $create = [Microsoft.PowerShell.Mxc.StartMxcProcessCommand].Assembly.GetType('Microsoft.PowerShell.Mxc.MxcDenialCapture', $true).GetMethod('Create')
        $warnings = [Collections.Generic.List[string]]::new()
        $warn = [Action[string]] { param($text) $warnings.Add($text) }
        $env:XDG_DATA_HOME = $locked
        $null = $create.Invoke($null, @($policy.psobject.BaseObject, $warn, $null))
        $warnings.Count | Should -Be 1
        $warnings[0] | Should -Match 'another folder is tried'
        $env:TMPDIR = $locked
        try { $null = $create.Invoke($null, @($policy.psobject.BaseObject, $warn, $null)); $failure = $null }
        catch { $failure = $_.Exception.InnerException }
        $failure.ErrorId | Should -Be 'MxcDenialPathUnusable'
        $failure.InnerException | Should -BeOfType ([UnauthorizedAccessException])
    }
}
