# Runs the same generated pipelines fused and unfused. The text is printed on failure so a case can be repeated.
BeforeAll {
    . $PSScriptRoot/Common.ps1
    $s = [TestSession]::new('BuildTools', $WidgetsPath); $s.Options.EndpointLanguageMode = 'FullLanguage'
    $null = Import-TestProxy $s
    . $PSScriptRoot/Generated.ps1
}
AfterAll { Remove-Module Widgets -Force -ErrorAction Ignore; $s.Dispose() }

Describe 'Fused and unfused output is the same' {
    It 'for 60 generated pipelines from seed <_>' -ForEach 1, 2, 3 {
        $s.Status = $_ % 2 ? 'Real' : 'Unknown'
        $r = Compare-Generated $_
        $r.Fused | Should -BeGreaterThan 40    # or the comparison proves nothing
        $r.Failed | Should -BeGreaterThan 10
    }
}
