# What an error says (docs/error-messages.md): what was being done, what is wrong with which value, and what to do; and
# that of several items one that fails does not lose the others.
BeforeAll {
    . "$PSScriptRoot/Helpers.ps1"
    Set-TestStore (New-TestRoot store)
    $script:root = New-TestRoot errors

    function Get-Failure([scriptblock] $Script) {
        try { & $Script | Out-Null } catch { return $_ }
        throw 'nothing was refused'
    }
    # A folder holding two good policy files and one that is not JSON.
    function New-Mixed([string] $Name) {
        $folder = New-Folder (Join-Path $root $Name)
        foreach ($n in 'a', 'c') { New-MxcPolicy | Export-MxcPolicy (Join-Path $folder "$n.mxc.json") }
        Set-Content (Join-Path $folder b.mxc.json) '{'
        $folder
    }
}

Describe 'What a refusal says' {
    It 'names the command, the field, the value and what to give instead' {
        $message = (Get-Failure { New-MxcPolicy | Add-MxcNetworkRule -Egress -Allow -Cidr 10.0.0.1/8 }).Exception.Message
        $message | Should -BeLike "Add-MxcNetworkRule failed: network.egress.allow.to.cidr: '10.0.0.1/8' has host bits*Give -Cidr as*"
    }
    It 'says what cannot be used, the field and value, and the next step, for a policy that is not valid' {
        $p = New-MxcPolicy -Name mine
        $p.ReadOnlyPaths.Add('relative')
        $message = (Get-Failure { $p | Add-MxcFileRule -ReadOnly $root | Export-MxcPolicy (Join-Path $root x) }).Exception.Message
        $message | Should -BeLike "MXC policy 'mine' cannot be used: filesystem.readonlyPaths?0?: 'relative' is not fully qualified. Correct or remove*"
    }
    It 'names the file and the kind of value found, and keeps the cause' {
        $file = Join-Path $root kind.mxc.json
        Set-Content $file '{"version":"1.0.0","containment":"process","filesystem":{"readonlyPaths":"one"}}'
        $failure = Get-Failure { Import-MxcPolicy $file }
        $failure.Exception.Message | Should -BeLike "Reading the MXC policy file '*kind.mxc.json' failed: *filesystem.readonlyPaths: must be an array, not string.*"
        $failure.Exception.InnerException | Should -BeOfType ([Microsoft.PowerShell.Mxc.MxcException])
    }
    It 'keeps the parser''s own error under a file that is not JSON' {
        $file = Join-Path $root broken.mxc.json
        Set-Content $file '{'
        $cause = (Get-Failure { Import-MxcPolicy $file }).Exception
        while ($cause.InnerException) { $cause = $cause.InnerException }
        $cause.GetType().Name | Should -BeLike 'Json*Exception'
    }
    It 'says for a merge that nothing was merged, and what to change' {
        $a = New-MxcPolicy -Containment Bubblewrap
        $b = New-MxcPolicy -Containment Seatbelt
        $message = (Get-Failure { $a, $b | Merge-MxcPolicy }).Exception.Message
        $message | Should -BeLike 'The MXC policies were not merged: containment: *Merge policies with*'
    }
    It 'refuses a <Section> section that is not an object, naming it' -ForEach @(
        @{ Section = 'wslc'; Containment = 'Wslc'; Change = { param($p) $p | Set-MxcWslcConfig -Image alpine } }
        @{ Section = 'microvm'; Containment = 'MicroVm'; Change = { param($p) $p | Set-MxcMicroVmConfig -MemoryMB 512 } }
    ) {
        foreach ($text in '[1]', '{') {
            $p = New-MxcPolicy -Containment $Containment
            $p.ExtensionJson[$Section] = $text
            Assert-Refused { & $Change $p } MxcInvalidPolicy $Section
        }
    }
    It 'names the file that could not be written, says what to check, and keeps the cause' {
        # Its folder is not there, so the write fails however privileged the user is.
        $file = Join-Path $root nowhere out.mxc.json
        $failure = Get-Failure { New-MxcPolicy -Name t | Export-MxcPolicy $file }
        $failure.FullyQualifiedErrorId | Should -BeLike 'MxcPolicyIO,*'
        $failure.Exception.Message | Should -BeLike 'Export-MxcPolicy failed: *nowhere*Check that the folder*'
        $failure.Exception.InnerException | Should -BeOfType ([IO.IOException])
    }
}

Describe 'Several items' {
    It 'imports the rest when one of several files cannot be read, and sums up' {
        $folder = New-Mixed several
        $got = @(Import-MxcPolicy "$folder/*.mxc.json" -ErrorVariable failed -ErrorAction SilentlyContinue -WarningVariable warned -WarningAction SilentlyContinue)
        $got.Name | Should -Be 'a', 'c'
        @($failed).Count | Should -Be 1
        "$failed" | Should -BeLike '*b.mxc.json*'
        "$warned" | Should -BeLike 'Import-MxcPolicy failed for 1 of 3: *b.mxc.json*'
    }
    It 'does the same for files from the pipeline, a missing one among them' {
        $folder = New-Mixed piped
        $paths = (Join-Path $folder none.mxc.json), (Join-Path $folder b.mxc.json), (Join-Path $folder c.mxc.json)
        $got = @($paths | Import-MxcPolicy -ErrorVariable failed -ErrorAction SilentlyContinue -WarningVariable warned -WarningAction SilentlyContinue)
        $got.Name | Should -Be 'c'
        @($failed).Count | Should -Be 2
        "$warned" | Should -BeLike '*failed for 2 of 3*'
    }
    It 'stops at the one file that was asked for' {
        $folder = New-Mixed single
        Assert-Refused { Import-MxcPolicy (Join-Path $folder b.mxc.json) } MxcInvalidPolicy
    }
    It 'unregisters the names it can, and sums up' {
        New-MxcPolicy | Register-MxcPolicy -Name stays-not
        Unregister-MxcPolicy nothing-of-this, stays-not -ErrorVariable failed -ErrorAction SilentlyContinue -WarningVariable warned -WarningAction SilentlyContinue
        Get-MxcPolicy stays-not -ErrorAction Ignore | Should -BeNullOrEmpty
        $failed[0].FullyQualifiedErrorId | Should -BeLike 'MxcPolicyNotFound,*'
        "$warned" | Should -BeLike "Unregister-MxcPolicy failed for 1 of 2: 'nothing-of-this'*"
    }
    It 'gives no summary for a single item: the error is all there is to say' {
        Unregister-MxcPolicy nothing-of-this -ErrorAction SilentlyContinue -WarningVariable warned -WarningAction SilentlyContinue
        $warned | Should -BeNullOrEmpty
    }
}

Describe 'An executor that cannot be probed' {
    BeforeAll {
        $script:saved = $env:MXC_EXEC_PATH
    }
    AfterAll { $env:MXC_EXEC_PATH = $saved }

    # A stand-in for the executor's probe only. It cannot launch anything.
    It 'leaves backends not probed, not unavailable, and warns why: <Name>' -Skip:$IsMacOS -ForEach @(
        @{ Name = 'it fails'; Windows = '@echo broken& exit /b 3'; Unix = "echo broken; exit 3"; Why = '*failed: *broken*' }
        @{ Name = 'it answers with something else'; Windows = '@echo not json'; Unix = 'echo not json'; Why = '*did not answer with JSON*' }
    ) {
        $id = [guid]::NewGuid().ToString('n')
        if ($IsWindows) {
            $fake = Join-Path $root "$id.cmd"
            Set-Content $fake $Windows
        }
        else {
            $fake = Join-Path $root $id
            Set-Content $fake "#!/bin/sh`n$Unix"
            & /bin/chmod +x $fake
        }
        $env:MXC_EXEC_PATH = $fake
        $all = @(Get-MxcBackend -All -WarningVariable warned -WarningAction SilentlyContinue)
        "$warned" | Should -BeLike $Why
        $default = $all | Where-Object IsDefault
        $default.Available | Should -BeNullOrEmpty
        @(Get-MxcBackend -WarningAction SilentlyContinue).Name | Should -Contain $default.Name
    }
}
