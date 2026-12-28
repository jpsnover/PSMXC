# What an error of this component says (docs/error-messages.md): what was attempted, what went wrong with the actual
# values, and what to do. The other files test when each error occurs.
BeforeAll {
    . "$PSScriptRoot/Helpers.ps1"
    $flags = [Reflection.BindingFlags]'Instance,Static,Public,NonPublic'; $runtime = $remoting.GetType().Assembly
    function Get-Type([string] $Name) { $runtime.GetType("Microsoft.PowerShell.Mxc.Runtime.$Name") }
    Add-Type -Path (Join-Path (Split-Path $env:MXC_TEST_MODULE) Microsoft.Mxc.Sdk.dll)
    $policy = [Microsoft.PowerShell.Mxc.MxcPolicy]@{ Name = 'Told' }
}

Describe 'A refusal by MXC' {
    It 'with <Code> is <ErrorId>, and says what to do' -ForEach @(
        @{ Code = 'PolicyValidation'; Text = 'filesystem.readwritePaths[0] is not absolute.'; ErrorId = 'MxcPolicyRejected'; Field = 'filesystem.readwritePaths[0]'; Say = "MXC refused policy 'Told': * is not absolute. Correct filesystem.readwritePaths``[0``]*Test-MxcPolicy." }
        @{ Code = 'BackendUnavailable'; Text = 'no such thing'; ErrorId = 'MxcBackendUnavailable'; Field = $null; Say = "*containment '*' of policy 'Told'*: no such thing. Get-MxcBackend *" }
        @{ Code = 'BackendError'; Text = 'CreateProcess failed: 2'; ErrorId = 'MxcLaunchFailed'; Field = 'process.commandLine'; Say = "*under policy 'Told' (process.commandLine): CreateProcess failed: 2. Check that the program exists*" }
        @{ Code = 'BackendError'; Text = 'it broke'; ErrorId = 'MxcLaunchFailed'; Field = $null; Say = "*under policy 'Told': it broke. Check the policy with Test-MxcPolicy*" }
    ) {
        $cause = [Microsoft.Mxc.Sdk.V1.MxcException]::new([Microsoft.Mxc.Sdk.V1.ErrorCode]$Code, $Text)
        $e = (Get-Type MxcLauncher).GetMethod('Refused', $flags).Invoke($null, @($cause, $policy))
        $e.ErrorId | Should -Be $ErrorId; $e.Field | Should -Be $Field; $e.Message.Replace('MxcPolicy ', '') | Should -BeLike $Say
        [object]::ReferenceEquals($e.InnerException, $cause) | Should -BeTrue; $e.Policy.Name | Should -Be Told
    }
}

Describe 'What no container is found by' {
    It 'is named, with where to look' {
        Get-MxcContainer -Id 2147483647 -ErrorAction SilentlyContinue -ErrorVariable e; "$e" | Should -BeLike '*2147483647*Get-MxcContainer lists*'; $e.FullyQualifiedErrorId | Should -BeLike 'MxcContainerNotFound,*'
        Get-MxcContainer NoSuchPolicy -ErrorAction SilentlyContinue -ErrorVariable e; "$e" | Should -BeLike "*'NoSuchPolicy'*Get-MxcContainer lists*"
    }
    It 'is explained for the id 0, which WSL containers have' { Get-MxcContainer -Id 0 -ErrorAction SilentlyContinue -ErrorVariable e; "$e" | Should -BeLike '*WSL container*-PolicyName*' }
}

Describe 'The end of a contained server' {
    It 'is reported with its exit code and advice, and the container''s own words come last' {
        $work = New-Work; $p = New-TestPolicy $work Ending
        $e = Get-MxcError { $remoting.OpenRunspace((New-ScriptRequest $p $work '[Console]::Error.WriteLine("said so"); exit 3' 0), $null) }
        $e.ErrorId | Should -Be MxcServerFailed; $e.Message | Should -BeLike "*'Ending' ended (exit code 3).*Measure-MxcStartup*It reported: said so"
    }
    It 'is told to whoever uses the session afterwards, with how to go on and why it ended' {
        $s = New-TestSession; $null = Invoke-Stage $s (New-Stage Stop-Server)
        $e = Get-MxcError { Start-Stage $s (New-Stage Get-Simple) }
        $e.ErrorId | Should -Be MxcSessionBroken; $e.Message | Should -BeLike 'The command was not run:*New-MxcSession. Why it ended:*exit code 4*'; $e.InnerException | Should -Not -BeNullOrEmpty; $s.Dispose()
    }
    It 'by Dispose is told apart from a failure' {
        $s = New-TestSession; $s.Dispose(); $e = Get-MxcError { Start-Stage $s (New-Stage Get-Simple) }
        $e.ErrorId | Should -Be MxcSessionClosed; $e.Message | Should -BeLike "*'Test' is closed.*New-MxcSession."
    }
}

Describe 'Text of the container in an error about it' {
    It 'is shortened, and cannot drive the terminal' {
        $shown = (Get-Type MxcSession).GetMethod('Shown', $flags).Invoke($null, @("a`e[2J`n$('x' * 100)"))
        $shown.Length | Should -BeLessOrEqual 41; $shown | Should -Not -Match '[\x00-\x1f]'
    }
}

Describe 'An error in the container' {
    BeforeAll { $s = New-TestSession }
    AfterAll { $s.Dispose() }
    It 'about a command that is not there names it and its module' {
        { Get-Output $s (New-Stage Get-Missing) } | Should -Throw "*no cmdlet, function or alias 'Get-Missing' in module 'Gadgets'*Check the name*"
    }
    It 'about a module that is not there names those that are' { { $s.GetModuleMetadataJson('nowhere.psd1') } | Should -Throw "*metadata question about 'nowhere.psd1'*Import-MxcModule -MxcSession*" }
}
