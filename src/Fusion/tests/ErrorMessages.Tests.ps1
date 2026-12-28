# What the errors of this component say (docs/error-messages.md): the goal, the problem with its values, and what to do.
BeforeAll {
    . $PSScriptRoot/Common.ps1
    $PSMxcFusionPreference = 'None'
    $s = [TestSession]::new('BuildTools', $WidgetsPath); $null = Import-TestProxy $s
    $other = [TestSession]::new('Other', $WidgetsPath); $null = Import-TestProxy $other -Module OtherWidgets -Prefix Other
    $null = Import-TestProxy $s -Module Loose -Prefix Loose -Unbound
    function Use-Failure([Exception] $Failure, [scriptblock] $Do) {
        $bad = [TestSession]::new('Broken', $WidgetsPath); $bad.StartFailure = $Failure; $null = Import-TestProxy $bad -Module BadWidgets -Prefix Bad
        try { $Do | Should -Throw -PassThru } finally { Remove-Module BadWidgets; $bad.Dispose() }
    }
}
AfterAll { Remove-Module Widgets, OtherWidgets, Loose -Force -ErrorAction Ignore; $s, $other | ForEach-Object Dispose }

Describe 'Errors of Invoke-MxcPipeline' {
    It 'say what is wrong with <Name>, and what to do' -ForEach @(
        @{ Name = 'two statements'; Do = { Invoke-MxcPipeline { Get-Widget; Get-Widget } }; Says = 'the block has 2 statements'; Next = 'Pass one pipeline' }
        @{ Name = 'an empty block'; Do = { Invoke-MxcPipeline { } }; Says = 'the block has 0 statements'; Next = 'Pass one pipeline' }
        @{ Name = 'a param block'; Do = { Invoke-MxcPipeline { param($a) Get-Widget } }; Says = 'has a param block'; Next = 'Pass one pipeline' }
        @{ Name = 'a process block'; Do = { Invoke-MxcPipeline { process { Get-Widget } } }; Says = 'has a begin, process'; Next = 'Pass one pipeline' }
        @{ Name = 'a clean block beside an end block'; Do = { Invoke-MxcPipeline { end { Get-Widget } clean { 'x' } } }; Says = 'has a begin, process, clean'; Next = 'Pass one pipeline' }
        @{ Name = 'a trap'; Do = { Invoke-MxcPipeline { trap { } Get-Widget } }; Says = 'has a trap'; Next = 'Pass one pipeline' }
        @{ Name = 'an assignment'; Do = { Invoke-MxcPipeline { $x = Get-Widget } }; Says = 'line * is an assignment'; Next = 'Pass one pipeline' }
        @{ Name = 'a chain'; Do = { Invoke-MxcPipeline { Get-Widget && Get-Widget } }; Says = 'a chain with && or ||'; Next = 'Pass one pipeline' }
        @{ Name = 'a loop'; Do = { Invoke-MxcPipeline { while ($true) { } } }; Says = 'is not a pipeline'; Next = 'Pass one pipeline' }
        @{ Name = 'two inputs'; Do = { 1 | Invoke-MxcPipeline { 'a' | Get-Widget } }; Says = "the expression ''a'' and also gets pipeline input"; Next = 'Remove one' }
        @{ Name = 'only an expression'; Do = { Invoke-MxcPipeline { 1 + 1 } }; Says = "only the expression '1 + 1'"; Next = 'Pipe it' }
        @{ Name = 'a name that is not in the text'; Do = { $n = 'Get-Widget'; Invoke-MxcPipeline { & $n } }; Says = 'stage 1 ($n)'; Next = 'Write the command''s name' }
        @{ Name = 'the dot operator'; Do = { Invoke-MxcPipeline { Get-Widget | . Set-Widget } }; Says = 'stage 2 (Set-Widget) is called with the dot'; Next = 'Remove the dot' }
        @{ Name = 'a redirection'; Do = { Invoke-MxcPipeline { Get-Widget | Set-Widget 2>&1 } }; Says = "stage 2 (Set-Widget) has the redirection '2>&1'"; Next = 'on Invoke-MxcPipeline' }
        @{ Name = 'splatting'; Do = { Invoke-MxcPipeline { Get-Widget @a } }; Says = 'stage 1 (Get-Widget) gets its arguments from @a'; Next = 'Write each parameter out' }
        @{ Name = 'an unknown command'; Do = { Invoke-MxcPipeline { Get-Widget | No-Such } }; Says = 'stage 2 (No-Such) was not found'; Next = 'Import-MxcModule' }
        @{ Name = 'a function of the caller'; Do = { function HostOnly { }; Invoke-MxcPipeline { Get-Widget | HostOnly } }; Says = 'stage 2 (HostOnly) is a Function that exists only here'; Next = 'move the command out' }
        @{ Name = 'a module that is not loaded'; Do = { Invoke-MxcPipeline -Module NoSuch { Get-Widget } }; Says = 'NoSuch, given with -Module, is not loaded'; Next = 'Import-MxcModule NoSuch' }
        @{ Name = 'a module that is not contained'; Do = { Invoke-MxcPipeline -Module Pester { Get-Widget } }; Says = 'Pester, given with -Module, is loaded, but'; Next = 'Import-MxcModule Pester' }
        @{ Name = 'an unbound proxy'; Do = { Invoke-MxcPipeline { Get-LooseWidget } }; Says = 'stage 1 (Get-LooseWidget) is not connected'; Next = 'Import-MxcModule Widgets' }
        @{ Name = 'two sessions'; Do = { Invoke-MxcPipeline { Get-Widget | Set-OtherWidget } }; Says = "stage 2 (Set-OtherWidget) runs in session 'Other'*in session 'BuildTools'"; Next = 'one Invoke-MxcPipeline for each session' }
        @{ Name = 'no contained command'; Do = { Invoke-MxcPipeline { Get-Date | Out-String } }; Says = '(Get-Date, Out-String)'; Next = '-Module' }
        @{ Name = 'an unknown parameter'; Do = { Invoke-MxcPipeline { Get-Widget -Nope 1 } }; Says = "stage 1 (Get-Widget)*'Nope'"; Next = 'Get-Command Get-Widget -Syntax' }
        @{ Name = '-OutVariable'; Do = { Invoke-MxcPipeline { Get-Widget -OutVariable x } }; Says = 'stage 1 (Get-Widget) has -OutVariable'; Next = 'Use -OutVariable on Invoke-MxcPipeline' }
    ) {
        $e = $Do | Should -Throw -PassThru
        $e.FullyQualifiedErrorId | Should -Match '^Mxc\w+,Microsoft\.PowerShell\.Mxc\.InvokeMxcPipelineCommand$'
        $m = $e.Exception.Message
        $m | Should -BeLike "Invoke-MxcPipeline did not start the pipeline: *$Says*$Next*"
        if ($Name -eq 'an unknown parameter') { $e.Exception.InnerException | Should -BeOfType Management.Automation.ParameterBindingException }
        $s.Sent.Count + $other.Sent.Count | Should -Be 0
    }
}

Describe 'Errors of a proxy' {
    It 'name the command and the module of a proxy without a container' {
        $e = { Get-LooseWidget } | Should -Throw -ErrorId 'MxcProxyNotBound,Get-LooseWidget' -PassThru
        $e.Exception.Message | Should -BeLike 'Running Get-LooseWidget failed: *not connected to a container*Import-MxcModule Widgets*'
    }
    It 'name the argument that is a script block' {
        $e = { Find-Widget -Filter { $true } } | Should -Throw -ErrorId 'MxcScriptBlockNotAllowed,Find-Widget' -PassThru
        $e.Exception.Message | Should -BeLike 'Sending -Filter of Find-Widget to the container failed: *NoLanguage*-EndpointLanguageMode ConstrainedLanguage*'
    }
    It 'name the variable through which a script block reads itself' {
        $s.Options.EndpointLanguageMode = 'ConstrainedLanguage'; $loop = $null; $loop = { & $loop }
        try { $e = { Find-Widget -Filter $loop } | Should -Throw -ErrorId 'MxcScriptBlockRecursive,*' -PassThru } finally { $s.Options.EndpointLanguageMode = 'NoLanguage' }
        $e.Exception.Message | Should -BeLike 'Sending -Filter of Find-Widget *reads $loop,*Take $loop out*'
    }
    It 'show an invalid $PSMxcFusionPreference and the valid ones' {
        $PSMxcFusionPreference = 'Sometimes'
        $e = { Get-Widget | Set-Widget } | Should -Throw -ErrorId 'MxcInvalidFusionPreference,*' -PassThru
        $e.Exception.Message | Should -BeLike "*is 'Sometimes'*Proxies, ProxiesAndPureFilters or None*"
    }
    It 'give an unexpected failure an id, the command, the session and its cause: <_>' -ForEach 'Get-BadWidget', 'Invoke-MxcPipeline { Get-BadWidget }' {
        $cause = [IO.IOException]::new('the pipe is gone')
        $e = Use-Failure $cause ([scriptblock]::Create($_))
        $e.FullyQualifiedErrorId | Should -BeLike 'MxcInvocationFailed,*'
        $e.Exception.Message | Should -BeLike "Running Get-Widget in session 'Broken' failed: the pipe is gone (IOException*Get-MxcContainer*Import-MxcModule -Force*"
        $e.Exception.InnerException | Should -Be $cause
    }
    It 'name the policy field of a refused launch, once' {
        $p = [Microsoft.PowerShell.Mxc.MxcPolicy]@{ Name = 'Bad' }
        $e = Use-Failure ([Microsoft.PowerShell.Mxc.MxcException]::new('MxcLaunchRefused', 'a folder is missing', 'filesystem.readonlyPaths', $p, $null)) { Get-BadWidget }
        "$e" | Should -Be 'a folder is missing (policy field: filesystem.readonlyPaths)'
        $e.CategoryInfo.Category | Should -Be SecurityError; $e.TargetObject | Should -Be $p
        $e = Use-Failure ([Microsoft.PowerShell.Mxc.MxcException]::new('MxcLaunchRefused', 'filesystem.readonlyPaths is wrong', 'filesystem.readonlyPaths', $p, $null)) { Get-BadWidget }
        "$e" | Should -Be 'filesystem.readonlyPaths is wrong'
    }
}

Describe 'Reasons for keeping a filter in the host' {
    It 'show what is not pure in <Filter>' -ForEach @(
        @{ Filter = 'ForEach-Object { $_.$name }'; Says = '$_.$name' }
        @{ Filter = 'ForEach-Object { Set-Widget @_ }'; Says = '@_' }
        @{ Filter = 'ForEach-Object { $_.Size = 1 }'; Says = '$_.Size' }
        @{ Filter = 'ForEach-Object { $_ 2>&1 }'; Says = '2>&1' }
        @{ Filter = 'ForEach-Object { Remove-Item x }'; Says = 'it calls Remove-Item' }
        @{ Filter = 'ForEach-Object { while ($true) { } }'; Says = 'while ($true)' }
        @{ Filter = 'Where-Object -Nope 1'; Says = 'Nope' }
    ) {
        $PSMxcFusionPreference = 'ProxiesAndPureFilters'; $s.Options.EndpointLanguageMode = 'ConstrainedLanguage'; $name = 'Name'
        try { $d = (Trace-MxcFusion ([scriptblock]::Create("Get-Widget | $Filter | Set-Widget")))[1].Decision } finally { $s.Options.EndpointLanguageMode = 'NoLanguage' }
        $d.Contains($Says) | Should -BeTrue -Because $d
    }
}
