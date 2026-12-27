BeforeAll {
    . "$PSScriptRoot/MergeHelpers.ps1"
}

Describe 'Intersect and union over many combinations' {
    It 'never grants what either side does not, cases 151 to 225' {
        Test-Combinations 151 225
    }
}
