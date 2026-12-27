# The invoker's prepared script blocks are shared by every runspace of the process.
BeforeAll {
    . $PSScriptRoot/Common.ps1
    . $PSScriptRoot/Parallel.ps1
    $sessions = foreach ($i in 1..8) { $x = [TestSession]::new("S$i", $WidgetsPath); $x.Options.EndpointLanguageMode = 'FullLanguage'; $x.Status = 'Real'; $x }
    $proxy = Import-TestProxy $sessions[0]
}
AfterAll { Remove-Module Widgets -Force -ErrorAction Ignore; $sessions | ForEach-Object Dispose }

Describe 'Calls from 8 runspaces at once' {
    It 'write every error and warning, in order, in the runspace it belongs to' {
        Assert-Parallel (Invoke-Parallel $sessions $proxy.Path) 8
        foreach ($s in $sessions) { $s.Sent -join ' ' | Should -Be 'Update-Widget Update-Widget Update-Widget Update-Widget|Set-Widget Write-WidgetStreams|Set-Widget' }
    }
}
