# Ways for a container to change what the host does next (t/47, D34), found by attacking it. Each test states the safe
# behaviour and fails until its defect is fixed. Launches go through the module's own launcher and real containers.
BeforeDiscovery { $isWsl = $IsLinux -and [bool]$env:WSL_DISTRO_NAME -and (Test-Path /mnt/c/Windows) }
BeforeAll {
    Import-Module $env:MXC_TEST_MODULE
    $service = [Microsoft.PowerShell.Mxc.MxcServices]::Get[Microsoft.PowerShell.Mxc.IMxcPolicyService]()
    $launcher = [Microsoft.PowerShell.Mxc.MxcServices]::Get[Microsoft.PowerShell.Mxc.IMxcLauncher]()
    $linkType = $IsWindows ? 'Junction' : 'SymbolicLink'
    $storeType = [Microsoft.PowerShell.Mxc.MergeMxcPolicyCommand].Assembly.GetType('Microsoft.PowerShell.Mxc.PolicyStore', $true)
    function New-Dir([string] $Path) { (New-Item -ItemType Directory -Force $Path).FullName }
    # The named stores are redirected: no test touches the real ones.
    function Set-Store([string] $Path) {
        $flags = [Reflection.BindingFlags]'NonPublic,Static'
        $storeType.GetProperty('UserRootOverride', $flags).SetValue($null, $Path)
        $storeType.GetProperty('MachineRootOverride', $flags).SetValue($null, (Join-Path $TestDrive machine))
    }
    function New-Rules([hashtable] $Rules) { New-MxcPolicy | Set-MxcUiRule -AllowUi | Add-MxcFileRule @Rules }
    # The container's output, or REFUSED and the reason. $Work must be granted read-write.
    function Invoke-Launch($Policy, [string] $Work, [string] $Line) {
        $script = Join-Path $Work ($IsWindows ? 'run.cmd' : 'run.sh'); [IO.File]::WriteAllText($script, $Line + "`n")
        $block = [Collections.Generic.Dictionary[string, string]]::new()
        foreach ($n in ($IsWindows ? @('SYSTEMROOT', 'LOCALAPPDATA', 'PATH') : @('PATH', 'HOME'))) { $block[$n] = [Environment]::GetEnvironmentVariable($n) }
        $command = $IsWindows ? "$env:SystemRoot\System32\cmd.exe /d /c ""$script""" : "/bin/sh '$script'"
        $request = [Microsoft.PowerShell.Mxc.MxcLaunchRequest]::new($Policy, [Microsoft.PowerShell.Mxc.MxcProcessSpec]::new($command, $Work, $block, 30000))
        try { $process = $launcher.Start($request) } catch { return "REFUSED $($_.Exception.Message)" }
        try { [IO.StreamReader]::new($process.StandardOutput).ReadToEnd(); $null = $process.WaitForExitAsync().Wait(30000) } finally { $process.Dispose() }
    }
    Set-Store (New-Dir (Join-Path $TestDrive store))
}

Describe 'A second launch of the same policy' {
    # A container on Windows cannot make a junction, so it has no link to leave.
    It 'does not open a folder of the first container''s choice, through a link it left at a <Kind> path (Linux)' -Skip:(-not $IsLinux) -ForEach @(
        @{ Kind = 'ReadOnly' }, @{ Kind = 'ReadWrite' }
    ) {
        $root = New-Dir (Join-Path $TestDrive "again$Kind"); $work = New-Dir "$root/work"; $null = New-Dir "$work/a/b"
        $private = New-Dir "$root/private"; Set-Content "$private/key.txt" SECRET
        $policy = New-Rules @{ ReadWrite = $work }
        $rule = @{ $Kind = "$work/a/b" }; $policy = $policy | Add-MxcFileRule @rule
        $read = "cat '$private/key.txt' '$work/a/b/key.txt' 2>/dev/null; echo DONE"
        $first = Invoke-Launch $policy $work $read
        $first | Should -Match DONE; $first | Should -Not -Match SECRET
        Invoke-Launch $policy $work "cd '$work'; mv a old; mkdir a; ln -s '$private' a/b; echo DONE" | Should -Match DONE
        $second = Invoke-Launch $policy $work $read
        $second | Should -Match 'DONE|REFUSED'
        $second | Should -Not -Match SECRET
    }
}

# D34: the host does not read through links inside the store, so what they lead to need not be a trusted folder (t/62).
Describe 'A link inside the policy store' {
    BeforeEach {
        $root = New-Dir (Join-Path $TestDrive ([guid]::NewGuid().ToString('n'))); $store = New-Dir "$root/store"; $other = New-Dir "$root/other"
        New-Rules @{ ReadOnly = $other } | Export-MxcPolicy "$other/Dot.mxc.json"
        Set-Store $store
    }
    It 'is not followed to a policy in a linked folder' {
        $null = New-Item -ItemType Directory "$store/plain"; Copy-Item "$other/Dot.*" "$store/plain"
        $service.Resolve("$store/plain/Dot.mxc.json", $null).Name | Should -Be Dot
        $null = New-Item -ItemType $linkType "$store/sub" -Value $other
        { $service.Resolve("$store/sub/Dot.mxc.json", $null) } | Should -Throw '*link*'
    }
    It 'is not followed when the <Part> is the link (Linux: links to files need a privilege on Windows)' -Skip:(-not $IsLinux) -ForEach @(
        @{ Part = 'policy'; File = 'Dot.mxc.json' }, @{ Part = 'sidecar'; File = 'Dot.mxc.ps.json' }
    ) {
        Copy-Item "$other/Dot.*" $store
        $service.Resolve('Dot', $null).Name | Should -Be Dot
        Remove-Item "$store/$File"; $null = New-Item -ItemType SymbolicLink "$store/$File" -Value "$other/$File"
        { $service.Resolve('Dot', $null) } | Should -Throw '*link*'
    }
    It 'is refused, not ignored, when it is a sidecar whose target is gone (Linux: links to files need a privilege on Windows)' -Skip:(-not $IsLinux) {
        # Ignoring it would drop the command rules, and a container that may write the target's folder can delete the target.
        Copy-Item "$other/Dot.mxc.json" $store
        $null = New-Item -ItemType SymbolicLink "$store/Dot.mxc.ps.json" -Value "$other/gone.json"
        { $service.Resolve('Dot', $null) } | Should -Throw '*Dot.mxc.json*'
    }
    It 'is not followed when the path to the store is written as <Prefix> (Windows: device paths)' -Skip:(-not $IsWindows) -ForEach @(@{ Prefix = '\\?\' }, @{ Prefix = '\\.\' }) {
        $null = New-Item -ItemType $linkType "$store/sub" -Value $other
        { $service.Resolve("$Prefix$store\sub\Dot.mxc.json", $null) } | Should -Throw
    }
    It 'is allowed when it is the whole store, which is then found through it' {
        $null = New-Item -ItemType $linkType "$root/whole" -Value $other
        Set-Store "$root/whole"
        $service.Resolve('Dot', $null).Name | Should -Be Dot
        $service.FindWritableHostFolder((New-Rules @{ ReadWrite = $other })).Name | Should -Be 'the per-user policy store'
    }
}
Describe 'A disk that ignores case (Linux: Windows drives in WSL)' {
    BeforeAll {
        if (-not ($IsLinux -and $env:WSL_DISTRO_NAME)) { return }
        $temp = (& /mnt/c/Windows/System32/cmd.exe /d /c 'echo %TEMP%' 2>$null | Select-Object -Last 1).Trim()
        $disk = New-Dir (Join-Path (& wslpath -u $temp) "mxc-$([guid]::NewGuid().ToString('n'))")
        $folder = New-Dir "$disk/cfg/store"; Set-Content "$folder/s.txt" SECRET
        $work = New-Dir (Join-Path $TestDrive casework)
    }
    AfterAll { if ($disk) { Remove-Item -LiteralPath $disk -Recurse -Force } }
    It 'has one folder under both spellings, so the tests below mean something (WSL)' -Skip:(-not $isWsl) {
        "$disk/CFG/STORE/s.txt" | Should -Exist
    }
    It 'does not hide a trusted folder behind another case (WSL)' -Skip:(-not $isWsl) {
        Set-Store $folder
        $service.FindWritableHostFolder((New-Rules @{ ReadWrite = "$disk/CFG" })).Name | Should -Be 'the per-user policy store'
    }
    It 'keeps a denied folder closed by its other spelling (WSL)' -Skip:(-not $isWsl) {
        $policy = New-Rules @{ ReadWrite = $work; ReadOnly = "$disk/cfg"; Deny = $folder }
        $out = Invoke-Launch $policy $work "cat '$disk/cfg/STORE/s.txt' 2>/dev/null; echo DONE"
        $out | Should -Match 'DONE|REFUSED'
        $out | Should -Not -Match SECRET
    }
}

Describe 'A policy file inside a folder it grants' {
    It 'is refused at launch or warned about, because the container can rewrite it for the next launch' {
        Set-Store (Join-Path $TestDrive store)
        $work = New-Dir (Join-Path $TestDrive own); $file = Join-Path $work build.mxc.json
        New-Rules @{ ReadWrite = $work } | Export-MxcPolicy $file
        $warnings = "$((Test-MxcPolicy $file -WarningAction Ignore).Warnings)"
        $launch = Invoke-Launch ($service.Resolve($file, $null)) $work 'echo DONE'
        $launch | Should -Match 'DONE|REFUSED'
        "$warnings $($launch -match 'REFUSED' ? $launch : '')" | Should -Match 'build\.mxc\.json'
    }
    It 'is refused for a machine policy, also through a link (D43)' {
        $root = New-Dir (Join-Path $TestDrive machinefile); $work = New-Dir "$root/work"
        New-Rules @{ ReadWrite = $work } | Export-MxcPolicy "$work/m.mxc.json"
        $null = New-Item -ItemType $linkType "$root/via" -Value $work
        foreach ($folder in 'work', 'via') { { $service.ResolveMachine([IO.Path]::Combine($root, $folder, 'm.mxc.json')) } | Should -Throw '*m.mxc.json*' }
    }
    It 'is warned about when the path is written as <Prefix> (Windows: device paths)' -Skip:(-not $IsWindows) -ForEach @(@{ Prefix = '\\?\' }, @{ Prefix = '\\.\' }) {
        $work = New-Dir (Join-Path $TestDrive device); New-Rules @{ ReadWrite = $work } | Export-MxcPolicy "$work/d.mxc.json" -Force
        $said = try { "$((Test-MxcPolicy "$Prefix$work\d.mxc.json" -WarningAction Ignore).Warnings)" } catch { "$_" }
        $said | Should -Match 'd\.mxc\.json'
    }
}
