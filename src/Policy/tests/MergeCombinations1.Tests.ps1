BeforeAll {
    . "$PSScriptRoot/MergeHelpers.ps1"
}

Describe 'Intersect and union over many combinations' {
    It 'never grants what either side does not, cases 1 to 75' {
        Test-Combinations 1 75
    }
}
