BeforeAll {
    . "$PSScriptRoot/MergeHelpers.ps1"
}

Describe 'Intersect and union over many combinations' {
    It 'never grants what either side does not, cases 76 to 150' {
        Test-Combinations 76 150
    }
}
