# A contained pwsh that is told of a runtime directory it does not have cannot create a named mutex, and PSReadLine
# then fails at every prompt. Real containment: the variable and the rules go through this module to the executor.
BeforeAll {
    . "$PSScriptRoot/Helpers.ps1"
    . "$PSScriptRoot/ContainerHelpers.ps1"
    Set-TestStore (New-TestRoot store)
    Register-TestLauncher (Join-Path $PSHOME ($IsWindows ? 'pwsh.exe' : 'pwsh'))
    $script:root = New-TestRoot runtime
    $script:work = New-Folder "$root/work"
    $script:run = New-Folder "$root/run"
    $script:savedRuntime = $env:XDG_RUNTIME_DIR
}

AfterAll { $env:XDG_RUNTIME_DIR = $savedRuntime }

Describe 'XDG_RUNTIME_DIR in a real container (Linux: the variable Linux sessions have)' {
    BeforeAll {
        $env:XDG_RUNTIME_DIR = $run
        $probe = @'
"xdg=[$env:XDG_RUNTIME_DIR]"
try { $null = [Threading.Mutex]::new($false, 'mxc-policy-test'); 'MUTEX-OK' } catch { "MUTEX-FAILED $($_.Exception.Message)" }
'@
        function Invoke-Probe([hashtable] $Rules) {
            $policy = New-MxcPolicy -ForPowerShell | Add-MxcFileRule -ReadWrite $work
            if ($Rules) { $policy = $policy | Add-MxcFileRule @Rules }
            Invoke-Contained $policy $probe
        }
    }
    It 'is not passed when the policy does not grant the folder, and pwsh works without it (Linux)' -Skip:(-not $IsLinux) {
        $out = Invoke-Probe
        $out | Should -Match 'xdg=\[\]'
        $out | Should -Match 'MUTEX-OK'
    }
    It 'is passed when the policy grants the folder read-write, and works there (Linux)' -Skip:(-not $IsLinux) {
        $out = Invoke-Probe @{ ReadWrite = $run }
        $out | Should -Match ([regex]::Escape("xdg=[$run]"))
        $out | Should -Match 'MUTEX-OK'
    }
    It 'is not passed when the folder can only be read, where pwsh could not use it (Linux)' -Skip:(-not $IsLinux) {
        $out = Invoke-Probe @{ ReadOnly = $run }
        $out | Should -Match 'xdg=\[\]'
        $out | Should -Match 'MUTEX-OK'
    }
    It 'is not passed when a broad grant has the folder denied as a display socket folder (Linux)' -Skip:(-not $IsLinux) {
        $out = Invoke-Probe @{ ReadWrite = $root }
        $out | Should -Match 'xdg=\[\]'
        $out | Should -Match 'MUTEX-OK'
    }
    It 'is not passed when a link on the way to it is not in the container (Linux)' -Skip:(-not $IsLinux) {
        $null = New-Item -ItemType SymbolicLink "$root/shortcut" -Value $run
        $env:XDG_RUNTIME_DIR = "$root/shortcut"
        try {
            $out = Invoke-Probe @{ ReadWrite = $run }
            $out | Should -Match 'xdg=\[\]'
            $out | Should -Match 'MUTEX-OK'
        }
        finally { $env:XDG_RUNTIME_DIR = $run }
    }
}

Describe 'XDG_RUNTIME_DIR elsewhere (Windows: it means nothing there)' {
    It 'is left as it is (Windows)' -Skip:(-not $IsWindows) {
        $values = [Collections.Generic.Dictionary[string, string]]::new()
        $values['XDG_RUNTIME_DIR'] = $run
        $Service.FilterEnvironment((New-MxcPolicy), $values)['XDG_RUNTIME_DIR'] | Should -Be $run
    }
}
