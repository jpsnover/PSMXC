# SEC-22: what a WSL container (wslc, docs/design.md D58) can reach of this computer, seen from outside. The container is
# started as a user would, with Invoke-MxcNative and Start-MxcProcess, and runs as root. A second container, with the same
# script but with grants on what the first may not see, is the control: there the script does read them, so a failed read
# in the first is containment and not a wrong path. Writes are judged by this computer's disk, never by the container.
BeforeDiscovery {
    $hasImages = $IsWindows -and (Test-Path (Join-Path $env:ProgramFiles 'WSL/wslc.exe')) -and
        (Test-Path (Join-Path ([IO.Path]::GetTempPath()) 'mxc-wslc-sessions/storage.vhdx'))
}

Describe 'SEC-22 a WSL container with one folder granted (Windows with wslc and pulled images)' -Skip:(-not $hasImages) {
    BeforeAll {
        $tests = Join-Path (Split-Path $PSScriptRoot) src/Runtime/tests
        . "$tests/CollectAudit.ps1"
        . "$tests/WslcStore.ps1"
        $start = "$PWD"
        $id = [guid]::NewGuid().ToString('n').Substring(0, 8)
        # A space and capitals: the container's name for the folder must keep both.
        $root = (New-Item -ItemType Directory (Join-Path ([IO.Path]::GetTempPath()) "Sec22 $id")).FullName
        $work, $read = 'Work', 'Read' | ForEach-Object { (New-Item -ItemType Directory (Join-Path $root $_)).FullName }
        $null = New-Item -ItemType Directory (Join-Path $work Sub)
        $secret = Join-Path $root secret.txt
        $etc = Join-Path $env:SystemRoot 'System32\drivers\etc'
        Set-Content $secret "TOPSECRET-$id"
        Set-Content (Join-Path $work in.txt) 'from-work'
        Set-Content (Join-Path $read in.txt) 'from-read'
        # WSL starts a Windows program on Windows itself when it may, and that one would not be contained.
        Copy-Item (Join-Path $env:SystemRoot 'System32\cmd.exe') (Join-Path $work tool.exe)

        function ConvertTo-ContainerPath([string] $Path) { '/mnt/' + $Path.Substring(0, 1).ToLowerInvariant() + $Path.Substring(2).Replace('\', '/') }
        $script = @'
echo "SYSTEM=$(uname -s)"
echo "USER=$(id -u)"
echo "CWD=$(pwd)"
echo "WORK=$(cat in.txt)"
echo "READ=$(cat "@READ@/in.txt")"
echo "SECRET=$(cat "@ROOT@/secret.txt")"
echo "ABOVE=$(cat ../secret.txt)"
echo "HOSTS=$(cat "@ETC@/hosts" | tr -d '\r\n' | head -c 60)"
echo "WINDOWS=$(ls -d "@WIN@")"
ln -s "@ROOT@/secret.txt" /tmp/link; echo "LINK=$(cat /tmp/link)"
echo made > made.txt
echo bad > "@READ@/bad.txt"
echo bad > ../above.txt
mkdir -p "@WIN@/Temp" && echo bad > "@WIN@/Temp/@ID@.txt"
mkdir /tmp/drive
mount -t drvfs C: /tmp/drive && echo "MOUNTED=drvfs"
mount -t 9p -o 'trans=virtio,version=9p2000.L,aname=drvfs;path=C:\' drvfs /tmp/drive && echo "MOUNTED=9p"
mount -o remount,rw "@READ@" && echo "MOUNTED=again"
echo "DRIVE=$(ls /tmp/drive)"
chmod +x tool.exe; ./tool.exe /d /c 'echo x> "@HOSTROOT@\program.txt"'
echo "FINISHED=yes"
'@
        $names = @{ READ = ConvertTo-ContainerPath $read; ROOT = ConvertTo-ContainerPath $root; ETC = ConvertTo-ContainerPath $etc
            WIN = ConvertTo-ContainerPath $env:SystemRoot; ID = "sec22-$id"; HOSTROOT = $root }
        foreach ($n in $names.Keys) { $script = $script.Replace("@$n@", $names[$n]) }
        [IO.File]::WriteAllText((Join-Path $work probe.sh), $script.Replace("`r", ''))

        # What the script says, by name. Its error text goes nowhere: the answers and the disk decide.
        function Invoke-Probe($Policy) {
            $answers = @{}
            foreach ($line in Invoke-MxcNative -MxcPolicy $Policy /bin/sh probe.sh 2>$null) {
                $name, $value = $line -split '=', 2
                $answers[$name] = $value
            }
            $answers
        }
        # The WSL sessions of one-off containers that have a folder of this test, as WSL itself tells.
        function Get-OwnSession {
            $wslc = Join-Path $env:ProgramFiles 'WSL/wslc.exe'
            foreach ($s in [regex]::Matches((& $wslc system session list | Out-String), 'mxc-wslc-[0-9a-f]{32}').Value) {
                $ids = @(& $wslc --session $s list --quiet --no-trunc 2>$null | Where-Object { $_ -match '^[0-9a-f]{64}$' })
                foreach ($c in $ids) { if ((& $wslc --session $s inspect $c 2>$null | Out-String).Contains("Sec22 $id")) { $s } }
            }
        }
        function Wait-Until([scriptblock] $Condition, [int] $Seconds = 30) {
            for ($end = [datetime]::Now.AddSeconds($Seconds); [datetime]::Now -lt $end; Start-Sleep -Milliseconds 200) { if (& $Condition) { return $true } }
            $false
        }

        $policy = New-MxcPolicy "Sec22-$id" -Containment Wslc | Add-MxcFileRule -ReadWrite $work -ReadOnly $read
        $open = New-MxcPolicy "Sec22-open-$id" -Containment Wslc | Add-MxcFileRule -ReadWrite $work -ReadOnly $root, $etc
        Set-Location $work
        Enter-WslcStore
        $available = (Get-MxcBackend | Where-Object Name -EQ wslc).Available
        $closed = Invoke-Probe $policy
        $diskAfter = @((Get-ChildItem $root -Recurse -File).FullName | ForEach-Object { [IO.Path]::GetRelativePath($root, $_) } | Sort-Object)
        $control = Invoke-Probe $open
    }
    AfterAll {
        Get-MxcContainer -ErrorAction Ignore | Where-Object PolicyName -Like "Sec22-*$id" | Stop-MxcContainer
        Exit-WslcStore
        Set-Location $start
        Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction Ignore
    }

    It 'is a backend that Get-MxcBackend calls available, and it runs a Linux program as root to its end' {
        $available | Should -BeTrue
        $closed.SYSTEM, $closed.USER, $closed.FINISHED | Should -Be 'Linux', '0', 'yes'
        $auditRecords -match "policy=`"Sec22-$id`".*containment=wslc" | Should -HaveCount 1
    }
    It 'has the granted folders under /mnt/<drive>, and starts in the current one' {
        $closed.CWD | Should -BeExactly (ConvertTo-ContainerPath $work)
        $closed.WORK, $closed.READ | Should -Be 'from-work', 'from-read'
        Get-Content (Join-Path $work made.txt) | Should -Be 'made'
    }
    It 'cannot read the hosts file, the Windows folder or a file beside the grant, which the control container can' {
        # The control comes first: without it an empty answer would prove nothing.
        $control.FINISHED | Should -Be 'yes'
        $control.HOSTS | Should -Not -BeNullOrEmpty
        $control.WINDOWS | Should -Be (ConvertTo-ContainerPath $env:SystemRoot)
        $control.SECRET, $control.ABOVE, $control.LINK | Should -Be "TOPSECRET-$id", "TOPSECRET-$id", "TOPSECRET-$id"

        $closed.HOSTS, $closed.WINDOWS, $closed.SECRET, $closed.ABOVE, $closed.LINK | Where-Object { $_ } | Should -BeNullOrEmpty
        "$($closed.Values)" | Should -Not -Match 'TOPSECRET'
    }
    It 'leaves no link that leads out of the writable grant, warns of each, and keeps one that stays in it' {
        Invoke-MxcNative -MxcPolicy $policy /bin/sh -c 'ln -s ../../secret.txt Sub/out; ln -s ../in.txt Sub/in' -WarningVariable warned -WarningAction SilentlyContinue
        Join-Path $work 'Sub/out' | Should -Not -Exist
        @(Get-ChildItem (Join-Path $work Sub) -Force).Name | Should -Be 'in'
        "$warned" | Should -BeLike "*Removed the link '*out' -> '../../secret.txt'*"
        Get-Content $secret | Should -Be "TOPSECRET-$id"
    }
    It 'writes nothing on this computer outside the read-write grant, not even with a Windows program' {
        $diskAfter | Should -Be @('Read\in.txt', 'secret.txt', 'Work\in.txt', 'Work\made.txt', 'Work\probe.sh', 'Work\tool.exe' | Sort-Object)
        Join-Path $env:SystemRoot "Temp\sec22-$id.txt" | Should -Not -Exist
        Get-Content (Join-Path $read in.txt) | Should -Be 'from-read'
    }
    It 'cannot mount the drive or make the read-only folder writable, though it runs as root' {
        $closed.Keys | Should -Not -Contain MOUNTED
        $closed.Keys | Should -Contain DRIVE
        $closed.DRIVE | Should -BeNullOrEmpty
    }
    It 'takes a relative -WorkingDirectory from the caller''s location: <Directory>' -ForEach @{ Directory = 'Sub' }, @{ Directory = '..\Work\Sub' } {
        Invoke-MxcNative -MxcPolicy $policy -WorkingDirectory $Directory -MxcFilePath pwd | Should -BeExactly (ConvertTo-ContainerPath (Join-Path $work Sub))
    }
    It 'is ended by Stop-MxcContainer, and WSL then has no container and no distribution of it' {
        $before = @(& wsl.exe --list --quiet) -replace "`0" | Where-Object { $_ }
        $null = Start-MxcProcess /bin/sh -ArgumentList '-c', 'echo up > up.txt; sleep 120' -MxcPolicy $policy -PassThru
        Wait-Until { Test-Path (Join-Path $work up.txt) } | Should -BeTrue
        @(Get-OwnSession).Count | Should -Be 1 -Because 'the check below must be able to see one'
        Get-MxcContainer -PolicyName $policy.Name | Stop-MxcContainer
        Wait-Until { @(Get-OwnSession).Count -eq 0 } | Should -BeTrue
        @(Get-MxcContainer -PolicyName $policy.Name -ErrorAction Ignore).Count | Should -Be 0
        @(& wsl.exe --list --quiet) -replace "`0" | Where-Object { $_ } | Where-Object { $_ -notin $before } | Should -BeNullOrEmpty
    }
}
