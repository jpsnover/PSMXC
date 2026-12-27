BeforeAll {
    . "$PSScriptRoot/MergeHelpers.ps1"
}

Describe 'Intersect and union over many combinations' {
    It 'never grants what either side does not, cases 226 to 300' {
        Test-Combinations 226 300
    }
}
