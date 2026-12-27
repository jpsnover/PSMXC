# ALL-04, temp files: nothing of ours stays behind in the temp folder. The folder is this test's own, so files of other
# processes cannot hide a leak or look like one. Real containers.
BeforeAll {
    Import-Module "$PSScriptRoot/helpers/MxcTest.psm1" -Force
    $script:root = (New-Item -ItemType Directory (Join-Path ([IO.Path]::GetTempPath()) "all04-$([guid]::NewGuid().ToString('n').Substring(0,8))")).FullName
    $script:names = 'TEMP', 'TMP', 'TMPDIR', 'LOCALAPPDATA', 'XDG_CACHE_HOME'
    $script:old = @{}; foreach ($n in $names) { $old[$n] = [Environment]::GetEnvironmentVariable($n) }
    $script:cooltools = Split-Path (Install-MxcTestFixture CoolTools -Destination (Join-Path $root modules))
    $script:work = (New-Item -ItemType Directory (Join-Path $root work)).FullName
    $script:temp = (New-Item -ItemType Directory (Join-Path $root temp)).FullName
    if ($IsWindows) { $env:TEMP = $env:TMP = $temp; $env:LOCALAPPDATA = Join-Path $root cache } else { $env:TMPDIR = $temp; $env:XDG_CACHE_HOME = Join-Path $root cache }
    . (Join-Path (Split-Path $PSScriptRoot) src/Runtime/tests/CollectAudit.ps1)
    $script:service = [Microsoft.PowerShell.Mxc.MxcServices]::Get[Microsoft.PowerShell.Mxc.IMxcSessionService]()
    $script:policy = New-MxcPolicy -Name Temp -ForPowerShell -ForModule $cooltools |
        Add-MxcFileRule -ReadOnly (Join-Path (Split-Path $env:MXC_TEST_MODULE) container) -ReadWrite $work
    Push-Location $work
    function Get-TempFile { @(Get-ChildItem -LiteralPath $temp -Recurse -Force | ForEach-Object FullName | Sort-Object) }
    # What is gone a moment after the container ended is not a leak.
    function Get-Leak([string[]] $Before) {
        for ($i = 0; $i -lt 50; $i++) { $left = @(Get-TempFile | Where-Object { $_ -notin $Before }); if (-not $left) { return }; Start-Sleep -Milliseconds 100 }
        $left
    }
}
AfterAll {
    Get-Module CoolTools | Remove-Module
    foreach ($s in @($service.Sessions)) { $s.Dispose() }
    Pop-Location
    foreach ($n in $names) { [Environment]::SetEnvironmentVariable($n, $old[$n]) }
    Remove-Item $root -Recurse -Force -ErrorAction Ignore
}

Describe 'ALL-04 the temp folder' {
    It 'is really the one we use: a policy check writes its request there, and removes it' {
        [IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetTempPath()) | Should -Be $temp
        $before = Get-TempFile
        $watcher = [IO.FileSystemWatcher]::new($temp)
        try {
            $null = Register-ObjectEvent $watcher Created -SourceIdentifier all04
            $watcher.EnableRaisingEvents = $true
            $null = Test-MxcPolicy $policy
            (Wait-Event all04 -Timeout 10).SourceEventArgs.Name | Should -BeLike 'mxc-check-*'
        }
        finally { Unregister-Event all04; Get-Event all04 -ErrorAction Ignore | Remove-Event; $watcher.Dispose() }
        Get-Leak $before | Should -BeNullOrEmpty
    }
    It 'holds nothing more after a session, a job and a contained import' {
        $before = Get-TempFile

        $s = New-MxcSession -MxcPolicy $policy
        $in = Join-Path $work in.txt; Set-Content $in hello
        $m = Import-MxcModule $cooltools -MxcSession $s -PassThru -WarningAction SilentlyContinue
        (Convert-Thing -Path $in).Text | Should -Be HELLO
        $s.State | Should -Be Open
        $m | Remove-Module; $s.ProcessId | Should -BeGreaterThan 0; Stop-MxcContainer -Id $s.ProcessId
        Get-Leak $before | Should -BeNullOrEmpty -Because 'the session has ended'

        $job = Start-MxcJob -MxcPolicy $policy -WorkingDirectory $work { 'in job' }
        try { $job | Receive-Job -Wait | Should -Be 'in job' } finally { $job | Remove-Job -Force }
        Get-Leak $before | Should -BeNullOrEmpty -Because 'the job has ended'

        $m = Import-MxcModule $cooltools -MxcPolicy $policy -PassThru -WarningAction SilentlyContinue
        $null = Convert-Thing -Path $in
        $m.MxcSession.State | Should -Be Open          # the call did use a container
        $m | Remove-Module
        foreach ($x in @($service.Sessions)) { $x.Dispose() }
        Get-Leak $before | Should -BeNullOrEmpty -Because 'the module is removed'
    }
}
