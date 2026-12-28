# An image store of WSL containers admits one create-and-run container at a time on this computer. The second fails with
# HRESULT 0x80070020. Test files run in parallel, so those that start one take turns: dot-source this in BeforeAll, call
# Enter-WslcStore before the first container and Exit-WslcStore in AfterAll. A test process that is ended lets go too.
function Enter-WslcStore([int] $Seconds = 180) {
    if (-not $IsWindows) { return }
    # In one place for all test files, because the store is too.
    $file = Join-Path ([IO.Path]::GetTempPath()) 'mxc-tests-wslc-store.lock'
    for ($end = [datetime]::Now.AddSeconds($Seconds); ; Start-Sleep -Milliseconds 100) {
        try { $script:wslcStore = [IO.File]::Open($file, 'OpenOrCreate', 'ReadWrite', 'None'); return }
        catch [IO.IOException] { if ([datetime]::Now -gt $end) { throw "Another test file kept the WSL image store for $Seconds seconds." } }
    }
}
function Exit-WslcStore { if ($script:wslcStore) { $script:wslcStore.Dispose(); $script:wslcStore = $null } }
