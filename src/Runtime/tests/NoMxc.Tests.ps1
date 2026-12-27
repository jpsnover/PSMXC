# A damaged copy of the module: MXC itself cannot be loaded (LCH-16). A process of its own for each, as a library stays loaded.
BeforeAll { . "$PSScriptRoot/Helpers.ps1" }
Describe 'A module whose native MXC library is <Name>' -ForEach @{ Name = 'missing' }, @{ Name = 'not a library' } {
    It 'starts nothing, and says that MXC is not available' {
        $source = Split-Path $env:MXC_TEST_MODULE; $copy = Join-Path (New-Work damaged) (Split-Path $source -Leaf); Copy-Item $source $copy -Recurse
        $libraries = @(Get-ChildItem (Join-Path $copy runtimes) -Recurse -File); $libraries.Count | Should -BeGreaterThan 0
        foreach ($f in $libraries) { if ($Name -eq 'missing') { Remove-Item $f.FullName } else { Set-Content $f.FullName 'not a library' } }
        $work = New-Work; $mark = Join-Path $work ran.txt; $out = Join-Path (New-Work out) out.json; $script = Join-Path $TestDrive "damaged-$([guid]::NewGuid().ToString('n')).ps1"
        # Each way to start something writes the mark, or would leave a process behind.
        Set-Content $script @"
`$env:MXC_TEST_MODULE = '$(Join-Path $copy (Split-Path $env:MXC_TEST_MODULE -Leaf))'; . '$PSScriptRoot/Helpers.ps1'; `$TestDrive = '$work'
function Get-Id([scriptblock] `$Do) { try { `$null = & `$Do; 'started' } catch { for (`$e = `$_.Exception; `$e; `$e = `$e.InnerException) { if (`$e.ErrorId) { return `$e.ErrorId } }; "other: `$_" } }
`$p = New-MxcPolicy -Name Damaged -ForPowerShell | Add-MxcFileRule -ReadWrite '$work'; Set-Location '$work'
`$write = "Set-Content '$mark' x"; `$ids = [ordered]@{
    Launcher = Get-Id { `$launcher.Start((New-ScriptRequest `$p '$work' `$write)) }
    Session = Get-Id { `$s = New-MxcSession `$p; `$s.EnsureStarted() }
    Process = Get-Id { Start-MxcProcess pwsh '-NoProfile', '-Command', `$write -MxcPolicy `$p -Wait -ErrorAction Stop }
    Command = Get-Id { Invoke-MxcCommand -MxcPolicy `$p ([scriptblock]::Create(`$write)) -ErrorAction Stop }
    Native = Get-Id { Invoke-MxcNative -MxcPolicy `$p -ErrorAction Stop -- pwsh -NoProfile -Command `$write }
}
@{ Ids = `$ids; Records = `$auditRecords.Count; Containers = @(Get-MxcContainer).Count; Children = @(Get-Process | Where-Object { `$_.Parent.Id -eq `$PID }).Count } | ConvertTo-Json | Set-Content '$out'
"@
        $shown = & $pwsh -NoProfile -NonInteractive -File $script 2>&1; $out | Should -Exist -Because "$shown"; $r = Get-Content $out -Raw | ConvertFrom-Json
        foreach ($way in 'Launcher', 'Session', 'Process', 'Command', 'Native') { $r.Ids.$way | Should -Be MxcNotAvailable -Because $way }
        $r.Records | Should -Be 0; $r.Containers | Should -Be 0; $r.Children | Should -Be 0; Start-Sleep 1; $mark | Should -Not -Exist
    }
}
