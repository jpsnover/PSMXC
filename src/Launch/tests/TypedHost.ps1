# Types lines into a new console pwsh and returns what it printed. A pwsh that does not end, for example because a
# session could not be left, is killed with everything it started and fails the test.
function Invoke-TypedHost([string] $Pwsh, [string[]] $Line, [int] $TimeoutSeconds = 60) {
    $start = [Diagnostics.ProcessStartInfo]::new($Pwsh)
    $start.ArgumentList.Add('-NoProfile')
    $start.ArgumentList.Add('-NoLogo')
    $start.RedirectStandardInput = $start.RedirectStandardOutput = $start.RedirectStandardError = $true
    $process = [Diagnostics.Process]::Start($start)
    $out = $process.StandardOutput.ReadToEndAsync()
    $err = $process.StandardError.ReadToEndAsync()
    $process.StandardInput.Write(($Line -join "`n") + "`n")
    $process.StandardInput.Close()
    $ended = $process.WaitForExit($TimeoutSeconds * 1000)
    if (-not $ended) { $process.Kill($true); $process.WaitForExit() }
    $text = $out.Result + $err.Result
    if (-not $ended) { throw "The typed-into pwsh did not end within $TimeoutSeconds s. It printed:`n$text" }
    $text
}
