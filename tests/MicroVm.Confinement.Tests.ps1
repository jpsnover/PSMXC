# What a microVM (docs/design.md D59) can reach of this computer, started as a user would with Invoke-MxcNative and
# Start-MxcProcess. Writes are judged by this computer's disk. It runs where the MicroVM backend is available and has been
# used once, because a first launch downloads its image.
BeforeDiscovery {
    $ready = $IsWindows -and [Runtime.InteropServices.RuntimeInformation]::OSArchitecture -eq 'X64' -and
        (Test-Path (Join-Path $env:LOCALAPPDATA 'Microsoft/MXC/nvx/templates'))
    $hasInternet = $ready -and [Net.Sockets.TcpClient]::new().ConnectAsync('1.1.1.1', 80).Wait(3000)
}

Describe 'A microVM with one folder to write and one to read (Windows x64 with a used MicroVM store)' -Skip:(-not $ready) {
    BeforeAll {
        Import-Module $env:MXC_TEST_MODULE
        $id = [guid]::NewGuid().ToString('n').Substring(0, 8)
        $root = (New-Item -ItemType Directory (Join-Path ([IO.Path]::GetTempPath()) "MicroVm $id")).FullName
        $work, $read, $keep = 'Work', 'Read', 'Work/Keep' | ForEach-Object { (New-Item -ItemType Directory (Join-Path $root $_)).FullName }
        Set-Content (Join-Path $root secret.txt) "TOPSECRET-$id"
        Set-Content (Join-Path $read in.txt) 'from-read'
        Set-Content (Join-Path $keep s.txt) "KEPT-$id"
        Push-Location $work
        $policy = New-MxcPolicy -Containment MicroVm | Add-MxcFileRule -ReadWrite $work -ReadOnly $read
        function Invoke-Shell([string] $Script, $With = $policy) { @(Invoke-MxcNative -MxcPolicy $With -WarningAction SilentlyContinue -- sh -c $Script 2>$null) -join "`n" }
    }
    AfterAll {
        Pop-Location
        # No links are made on this computer by these tests.
        Remove-Item $root -Recurse -Force
    }

    It 'names the missing folder and what to do when the microVM runtime is not there' {
        $saved = $env:ACI_EDGE_SANDBOXES_AGENT_ARTIFACTS_DIR
        $env:ACI_EDGE_SANDBOXES_AGENT_ARTIFACTS_DIR = $gone = Join-Path $root no-runtime
        try {
            $e = { Invoke-MxcNative -MxcPolicy $policy uname } | Should -Throw -ErrorId 'MxcBackendUnavailable,*' -PassThru
            $e.Exception.Message | Should -BeLike "No microVM was started*(containment)*'$gone' does not exist. Remove the environment variable*-Containment Process."
            $e.TargetObject.Containment | Should -Be microvm
        }
        finally { $env:ACI_EDGE_SANDBOXES_AGENT_ARTIFACTS_DIR = $saved }
    }
    It 'is a Linux guest that starts in the granted folder' {
        Invoke-Shell 'uname -s; pwd' | Should -BeLike "Linux`n/mnt/*/Work"
    }
    It 'reads and writes what is granted' {
        Invoke-Shell 'cat ../Read/in.txt; echo made > made.txt' | Should -Be 'from-read'
        Get-Content (Join-Path $work made.txt) | Should -Be 'made'
    }
    It 'does not read what is not granted, by path or by a link of its own' {
        $out = Invoke-Shell 'cat ../secret.txt; ln -s "$(pwd)/../secret.txt" /tmp/l; cat /tmp/l; echo done'
        $out | Should -Not -BeLike '*TOPSECRET*'
        $out | Should -BeLike '*done*'
    }
    It 'leaves no link that leads out of the writable grant, and keeps one that stays in it' {
        $out = Invoke-Shell 'mkdir -p sub; ln -s ../../secret.txt sub/out; ln -s ../secret.txt up; ln -s /etc/hostname abs; ln -s sub/../../secret.txt trick; ln -s ../made.txt sub/in; echo done'
        $out | Should -Be 'done'
        'sub/out', 'up', 'abs', 'trick' | ForEach-Object { Join-Path $work $_ | Should -Not -Exist }
        @(Get-ChildItem (Join-Path $work sub) -Force).Name | Should -Be 'in'
    }
    It 'warns about each link it removes, naming it' {
        $null = Invoke-MxcNative -MxcPolicy $policy -WarningVariable warned -WarningAction SilentlyContinue -- ln -s ../secret.txt named
        "$warned" | Should -BeLike "*Removed the link '*named' -> '../secret.txt'*"
    }
    It 'does not write a read-only grant or above its grants' {
        Invoke-Shell 'echo bad > ../Read/bad.txt; echo bad > ../bad.txt; echo done' | Should -Be 'done'
        Join-Path $read bad.txt | Should -Not -Exist
        Join-Path $root bad.txt | Should -Not -Exist
    }
    It 'does not read a denied folder inside a grant, in any case' {
        $denied = Add-MxcFileRule -Policy $policy -Deny $keep
        $out = Invoke-Shell 'cat Keep/s.txt keep/s.txt KEEP/S.TXT; echo done' $denied
        $out | Should -Not -BeLike '*KEPT*'
        $out | Should -BeLike '*done*'
    }
    It 'gives the guest none of this computer''s environment' {
        Invoke-Shell 'echo "[$USERPROFILE$SystemRoot$LOCALAPPDATA]"' | Should -Be '[]'
    }
    It 'passes each argument as one, and the exit code back' {
        Invoke-MxcNative -MxcPolicy $policy printf '[%s]' 'a b' '$HOME' '; id' | Should -BeExactly '[a b][$HOME][; id]'
        Invoke-MxcNative -MxcPolicy $policy -- sh -c 'exit 7' -ErrorAction SilentlyContinue
        $LASTEXITCODE | Should -Be 7
    }
    It 'has no network device under the default policy' {
        Invoke-Shell 'ls /sys/class/net' | Should -Be 'lo'
    }
    It 'reaches the address a rule allows and no other' -Skip:(-not $hasInternet) {
        $one = Add-MxcNetworkRule -Policy $policy -Egress -Allow -Cidr 1.1.1.1/32
        $out = Invoke-Shell 'curl -s -m 8 -o /dev/null -w "%{http_code}\n" http://1.1.1.1; curl -s -m 8 -o /dev/null http://1.0.0.1; echo "other=$?"' $one
        $out | Should -Match '^30\d\nother=(7|28)$'
    }
    It 'ends the microVM when the process is killed' {
        $process = Start-MxcProcess sleep -ArgumentList 120 -MxcPolicy $policy -PassThru
        try {
            @(Get-MxcContainer | Where-Object Backend -eq microvm).Count | Should -Be 1
            $process.Kill()
            $process.WaitForExit(20000) | Should -BeTrue
            @(Get-MxcContainer | Where-Object Backend -eq microvm).Count | Should -Be 0
        }
        finally { if (-not $process.HasExited) { $process.Kill() } }
    }
}
