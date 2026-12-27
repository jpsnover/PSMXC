BeforeAll {
    Add-Type -Path (Join-Path (Split-Path $env:MXC_TEST_MODULE) 'Microsoft.PowerShell.Mxc.Contracts.dll')
    $script:pwsh = Join-Path $PSHOME ($IsWindows ? 'pwsh.exe' : 'pwsh')
    $script:hostile = @(
        '', ' ', 'plain', 'two words', "it's", "'", "''", '"', 'a"b', '\', 'a\', 'a b\', 'a\\"b', '\"', "tab`tx", "line`nbreak",
        '$HOME', '$(touch pwned)', '`touch pwned`', '; touch pwned', '&& touch pwned', '| touch pwned', '> pwned',
        "'; touch pwned; '", '*', '~', '%PATH%', '^&', '!x!', '-n', '--', 'é漢😀'
    )
}
Describe 'MxcCommandLine' {
    It 'delivers hostile arguments unchanged through this OS''s own parser' {
        $script = Join-Path $TestDrive 'echo args.ps1'
        # Base64 keeps the comparison independent of console encoding.
        Set-Content $script '$args | % { [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes([string]$_)) + "." }'
        $line = [Microsoft.PowerShell.Mxc.MxcCommandLine]::Join($pwsh, [string[]](@('-NoProfile', '-File', $script) + $hostile))
        $psi = [Diagnostics.ProcessStartInfo]::new()
        if ($IsWindows) { $psi.FileName = $pwsh; $psi.Arguments = $line.Substring($pwsh.Length + 2) }
        else { $psi.FileName = '/bin/sh'; $psi.ArgumentList.Add('-c'); $psi.ArgumentList.Add($line) }
        $psi.RedirectStandardOutput = $true; $psi.WorkingDirectory = "$TestDrive"
        $p = [Diagnostics.Process]::Start($psi); $out = $p.StandardOutput.ReadToEnd(); $p.WaitForExit()
        $got = @($out -split '\r?\n' | Where-Object { $_ } | ForEach-Object { [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($_.TrimEnd('.'))) })
        $got.Count | Should -Be $hostile.Count
        for ($i = 0; $i -lt $hostile.Count; $i++) { $got[$i] | Should -BeExactly $hostile[$i] }
        Join-Path $TestDrive pwned | Should -Not -Exist
    }
    It 'refuses <Name>' -ForEach @(
        @{ Name = 'an empty program'; Program = ' '; Arg = 'a' }
        @{ Name = 'a null character in an argument'; Program = 'x'; Arg = "a`0b" }
        @{ Name = 'a null character in the program'; Program = "x`0"; Arg = 'a' }
        @{ Name = 'a double quote in a Windows program name'; Program = 'x" y'; Arg = 'a' }
    ) {
        { [Microsoft.PowerShell.Mxc.MxcCommandLine]::Join($Program, [string[]]$Arg, $true) } | Should -Throw '*command line*'
    }
}
