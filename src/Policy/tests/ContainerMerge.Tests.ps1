# docs/design.md D5 in a real container: the backend lets the most specific rule win, so a merge has to drop a grant
# that sits under the other side's deny.
BeforeAll {
    . "$PSScriptRoot/Helpers.ps1"
    . "$PSScriptRoot/ContainerHelpers.ps1"
    Set-TestStore (New-TestRoot store)
    Register-TestLauncher (Join-Path $PSHOME ($IsWindows ? 'pwsh.exe' : 'pwsh'))
    $script:root = New-TestRoot box
    $script:work = New-Folder "$root/work"
    $script:data = New-Folder "$root/data"
    $script:secrets = New-Folder "$data/secrets"
    $script:inner = New-Folder "$secrets/inner"
    Set-Content "$data/readable.txt" DATA-OK
    Set-Content "$inner/note.txt" INNER-SECRET

    $script:denies = New-MxcPolicy -ForPowerShell | Add-MxcFileRule -ReadWrite $work -ReadOnly $data -Deny $secrets
    $script:grants = New-MxcPolicy -ForPowerShell | Add-MxcFileRule -ReadWrite $work -ReadOnly $data, $inner
    $script:read = "Get-Content '$data/readable.txt'; Get-Content '$inner/note.txt'"
}

Describe 'A grant under the other side deny' {
    It 'is reachable through the granting policy alone, so the probe works' {
        Invoke-Contained $grants $read | Should -Match 'INNER-SECRET'
    }
    It 'is not reachable after <Mode>, in either order' -ForEach @(@{ Mode = 'Intersect' }, @{ Mode = 'Union' }) {
        foreach ($pair in @($denies, $grants), @($grants, $denies)) {
            $merged = $pair | Merge-MxcPolicy -Mode $Mode
            $out = Invoke-Contained $merged $read
            $out | Should -Match 'DATA-OK'
            $out | Should -Not -Match 'INNER-SECRET'
        }
    }
}
