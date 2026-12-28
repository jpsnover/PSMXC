# SEC-23: when a policy asks for a WSL container (wslc, docs/design.md D58) that cannot be had as asked, nothing starts:
# not in another container and not uncontained. Nothing in this file starts a container, so it needs no turn at the image
# store. The launcher is the real one; that nothing ran is read from this computer's disk and from the audit records.
BeforeDiscovery {
    $hasWslc = $IsWindows -and (Test-Path (Join-Path $env:ProgramFiles 'WSL/wslc.exe'))
    $launches = @(
        @{ Name = 'Start-MxcProcess'; Script = { Start-MxcProcess $touch $marker -MxcPolicy $policy -Wait @extra } }
        @{ Name = 'Invoke-MxcNative'; Script = { Invoke-MxcNative $touch $marker -MxcPolicy $policy @extra } }
        @{ Name = 'Invoke-MxcCommand'; Script = { Invoke-MxcCommand -MxcPolicy $policy @extra { Set-Content $using:marker ran } } }
        @{ Name = 'Start-MxcJob'; Script = { Start-MxcJob -MxcPolicy $policy @extra { Set-Content $using:marker ran } | Receive-Job -Wait } }
        @{ Name = 'Enter-MxcSession'; Script = { Enter-MxcSession $policy @extra } }
        @{ Name = 'Start-Process -MxcPolicy'; Script = { Start-Process $touch $marker -MxcPolicy $policy -Wait @extra } }
        @{ Name = 'Invoke-Command -MxcPolicy'; Script = { Invoke-Command -MxcPolicy $policy @extra { Set-Content $using:marker ran } } }
        @{ Name = 'New-PSSession -MxcPolicy'; Script = { New-PSSession -MxcPolicy $policy @extra } }
        @{ Name = 'Import-MxcModule'; Script = { Import-MxcModule $module -MxcPolicy $policy @extra } }
    )
    $cases = foreach ($l in $launches) { foreach ($a in $false, $true) { @{ Name = $l.Name; Script = $l.Script; Allow = $a; With = $a ? 'with -AllowUnenforced' : 'as it is' } } }
}

BeforeAll {
    . (Join-Path (Split-Path $PSScriptRoot) src/Runtime/tests/CollectAudit.ps1)
    $start = "$PWD"
    $root = (New-Item -ItemType Directory (Join-Path ([IO.Path]::GetTempPath()) "sec23-$([guid]::NewGuid().ToString('n').Substring(0, 8))")).FullName
    $work = (New-Item -ItemType Directory (Join-Path $root work)).FullName
    $marker = Join-Path $work ran.txt
    $policy = New-MxcPolicy Sec23 -Containment Wslc -ForPowerShell | Add-MxcFileRule -ReadWrite $work
    Set-Location $work
    function Get-Failure([scriptblock] $Attempt) {
        try { $null = & $Attempt } catch { return $_ }
        throw 'Nothing was refused.'
    }
}
AfterAll {
    Set-Location $start
    Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction Ignore
}

Describe 'SEC-23 a WSL container policy where there are none (not Windows: wslc exists only there)' -Skip:$IsWindows {
    BeforeAll {
        $touch = '/usr/bin/touch'
        $module = Join-Path $root Marks Marks.psm1
        $null = New-Item -ItemType Directory (Split-Path $module)
        # Granted, so that the backend is the only reason left to refuse the import.
        $policy = $policy | Add-MxcFileRule -ReadOnly (Split-Path $module), $PSHOME
        Set-Content $module "Set-Content '$marker' ran; function Get-Mark { 1 }"
    }
    AfterEach { Remove-Item $marker -ErrorAction Ignore }

    It 'is for a backend that Get-MxcBackend lists as unavailable, and only with -All' {
        @(Get-MxcBackend).Name | Should -Not -Contain wslc
        $backend = Get-MxcBackend -All | Where-Object Name -EQ wslc
        $backend.Available, $backend.IsDefault | Should -Be $false, $false
    }
    It 'is tried below with a command that does leave its mark when it runs' {
        & $touch $marker
        $marker | Should -Exist
    }
    It 'is refused by <Name> <With>, and nothing starts' -ForEach $cases {
        $extra = $Allow ? @{ AllowUnenforced = $true } : @{}
        $before = $auditRecords.Count
        $e = Get-Failure $Script
        $e.FullyQualifiedErrorId | Should -BeLike 'Mxc*'
        "$e" | Should -Match 'containment|wslc'
        $e.TargetObject.Name | Should -Be 'Sec23'
        $marker | Should -Not -Exist
        $auditRecords.Count | Should -Be $before
        @(Get-MxcContainer -ErrorAction Ignore).Count | Should -Be 0
    }
    It 'is refused for a native command under $PSNativeCommandMxcPolicy, which then does not run' {
        $e = Get-Failure { $PSNativeCommandMxcPolicy = $policy; touch $marker }
        "$e" | Should -Match 'containment|wslc'
        $marker | Should -Not -Exist
    }
}

Describe 'SEC-23 the working directory of a WSL container (Windows: wslc exists only there)' -Skip:(-not $IsWindows) {
    BeforeAll { $null = New-Item -ItemType Directory (Join-Path $root beside) }
    It 'is refused when it is <Name>, and nothing starts' -ForEach @(
        @{ Name = 'a folder of the container'; Directory = '/tmp'; Id = 'MxcWorkingDirectoryNotOnDrive' }
        @{ Name = 'the container''s name for a folder here'; Directory = '/mnt/c/Windows'; Id = 'MxcWorkingDirectoryNotOnDrive' }
        @{ Name = 'on a share'; Directory = '\\localhost\c$\Windows'; Id = 'MxcWorkingDirectoryNotOnDrive' }
        @{ Name = 'a device path'; Directory = '\\?\C:\Windows'; Id = 'MxcWorkingDirectoryNotOnDrive' }
        @{ Name = 'not granted'; Directory = 'C:\Windows'; Id = 'MxcWorkingDirectoryNotGranted' }
        @{ Name = 'relative and leads out of the grant'; Directory = '..\beside'; Id = 'MxcWorkingDirectoryNotGranted' }
        @{ Name = 'not there'; Directory = 'none'; Id = 'MxcWorkingDirectoryNotFound' }
    ) {
        $before = $auditRecords.Count
        foreach ($attempt in {
                Invoke-MxcNative -MxcPolicy $policy -WorkingDirectory $Directory -MxcFilePath /bin/sh -MxcArgumentList '-c', 'echo x' }, {
                Start-MxcProcess /bin/sh -ArgumentList '-c', 'echo x' -MxcPolicy $policy -WorkingDirectory $Directory -Wait }, {
                Invoke-MxcCommand -MxcPolicy $policy -WorkingDirectory $Directory { 1 } }) {
            $e = Get-Failure $attempt
            $e.FullyQualifiedErrorId | Should -BeLike "$Id,*"
            $e.TargetObject.Name | Should -Be 'Sec23'
            "$e" | Should -Match "process\.cwd|filesystem\."
        }
        $auditRecords.Count | Should -Be $before
        @(Get-MxcContainer -PolicyName Sec23 -ErrorAction Ignore).Count | Should -Be 0
    }
}

Describe 'The availability of WSL containers (Windows: wslc exists only there)' -Skip:(-not $IsWindows) {
    BeforeAll { $temp = $env:TMP }
    AfterEach { $env:TMP = $temp }
    It 'is what this computer''s disk says: wslc installed, and an image store' {
        $expected = -not (Test-Path (Join-Path $env:ProgramFiles 'WSL/wslc.exe')) ? $false :
            (Test-Path (Join-Path ([IO.Path]::GetTempPath()) 'mxc-wslc-sessions/storage.vhdx')) ? $true : $null
        (Get-MxcBackend -All | Where-Object Name -EQ wslc).Available | Should -Be $expected
    }
    It 'is unknown, and so not listed without -All, while no image was pulled (Windows with wslc)' -Skip:(-not $hasWslc) {
        $env:TMP = (New-Item -ItemType Directory (Join-Path $root empty)).FullName
        $backend = Get-MxcBackend -All | Where-Object Name -EQ wslc
        $backend | Should -Not -BeNullOrEmpty
        $backend.Available | Should -BeNullOrEmpty
        $backend.Available -is [bool] | Should -BeFalse
        @(Get-MxcBackend).Name | Should -Not -Contain wslc
    }
}
