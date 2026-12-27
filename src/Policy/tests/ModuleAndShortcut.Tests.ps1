BeforeAll {
    . "$PSScriptRoot/Helpers.ps1"
    Set-TestStore (New-TestRoot store)
    $script:modules = New-TestRoot modules
    $script:marker = Join-Path $TestDrive ran.txt

    function New-TestModule([string] $Name, [string] $Manifest, [string] $Version) {
        $dir = New-Folder ($Version ? "$modules/$Name/$Version" : "$modules/$Name")
        # Running any of this would leave the marker behind.
        Set-Content "$dir/$Name.psm1" "Set-Content '$marker' ran"
        Set-Content "$dir/init.ps1" "Set-Content '$marker' ran"
        Set-Content "$dir/$Name.psd1" $Manifest
        $dir
    }
    $script:dep = New-TestModule MxcDep "@{ ModuleVersion = '2.1'; RootModule = 'MxcDep.psm1'; RequiredModules = 'MxcLeaf' }" 2.1
    $script:old = New-TestModule MxcDep "@{ ModuleVersion = '1.0'; RootModule = 'MxcDep.psm1' }" 1.0
    $script:leaf = New-TestModule MxcLeaf "@{ ModuleVersion = '1.0'; RequiredModules = @('MxcMain', 'Microsoft.PowerShell.Utility') }"
    $script:main = New-TestModule MxcMain @"
@{
    ModuleVersion = '1.0'
    RootModule = 'MxcMain.psm1'
    ScriptsToProcess = 'init.ps1'
    RequiredModules = @(@{ ModuleName = 'MxcDep'; ModuleVersion = '2.0' })
    PrivateData = @{ PSData = @{ Tags = 'x' } }
}
"@
    # The grant for Runtime's container-side folder has its own tests below.
    $script:serverFolder = Join-Path (Split-Path $env:MXC_TEST_MODULE) container
    function Get-Grants($Policy) { @($Policy.ReadOnlyPaths | Where-Object { $_ -ne $serverFolder }) }
    $script:savedPath = $env:PSModulePath
    $env:PSModulePath = $modules + [IO.Path]::PathSeparator + $env:PSModulePath
}
AfterAll { $env:PSModulePath = $savedPath }

Describe 'New-MxcPolicy -ForModule' {
    It 'grants the module and everything it requires, without running any of it' {
        $p = New-MxcPolicy -ForModule MxcMain
        @(Get-Grants $p | Sort-Object) | Should -Be @($main, $dep, $leaf | Sort-Object)
        $p.ReadWritePaths.Count | Should -Be 0
        $p.UiDisable | Should -BeFalse
        $p.Clipboard | Should -Be None
        $p.UiInjection | Should -BeFalse
        $marker | Should -Not -Exist
        Get-Module MxcMain, MxcDep, MxcLeaf | Should -BeNullOrEmpty
    }
    It 'takes a folder, a manifest path, or several names' {
        (New-MxcPolicy -ForModule $main).ReadOnlyPaths | Should -Contain $main
        (New-MxcPolicy -ForModule "$leaf/MxcLeaf.psd1").ReadOnlyPaths | Should -Contain $leaf
        (New-MxcPolicy -ForModule $old, MxcLeaf).ReadOnlyPaths | Should -Contain $old
    }
    It 'takes folder names with wildcard characters literally' {
        $dir = New-Folder "$modules/odd [1]/MxcOdd"
        Set-Content -LiteralPath "$dir/MxcOdd.psd1" "@{ ModuleVersion = '1.0' }"
        Get-Grants (New-MxcPolicy -ForModule $dir) | Should -Be @($dir)
        $env:PSModulePath = "$modules/odd [1]" + [IO.Path]::PathSeparator + $env:PSModulePath
        Get-Grants (New-MxcPolicy -ForModule MxcOdd) | Should -Be @($dir)
    }
    It 'grants only the file for a loose script module' {
        $loose = Join-Path (New-Folder "$modules/scripts") tool.psm1
        Set-Content $loose ''
        Get-Grants (New-MxcPolicy -ForModule $loose) | Should -Be @($loose)
    }
    It 'fails when a module or a required version is missing' {
        Assert-Refused { New-MxcPolicy -ForModule NoSuchMxcModule } MxcModuleNotFound
        $null = New-TestModule MxcNeedsNew "@{ ModuleVersion = '1.0'; RequiredModules = @(@{ ModuleName = 'MxcDep'; RequiredVersion = '9.0' }) }"
        Assert-Refused { New-MxcPolicy -ForModule MxcNeedsNew } MxcModuleNotFound
    }
    It 'refuses a manifest it could only read by running it' {
        $null = New-TestModule MxcDynamic "@{ ModuleVersion = '1.0'; RequiredModules = @(Set-Content '$marker' ran) }"
        Assert-Refused { New-MxcPolicy -ForModule MxcDynamic } MxcManifestInvalid
        $marker | Should -Not -Exist
    }
}

Describe 'New-MxcPolicy -ForPowerShell' {
    It 'grants the folder of the pwsh a container can run, read-only, and allows UI' {
        $fake = New-Folder "$modules/pwsh"
        Set-Content "$fake/pwsh" ''
        Register-TestLauncher "$fake/pwsh"
        $p = New-MxcPolicy -ForPowerShell -Name Shell
        Get-Grants $p | Should -Be @($fake)
        $p.UiDisable | Should -BeFalse
        $p.Clipboard | Should -Be None
        $p.UiInjection | Should -BeFalse
        $p.ReadWritePaths.Count | Should -Be 0
    }
    It 'combines with -ForModule' {
        $fake = New-Folder "$modules/pwsh"
        Register-TestLauncher "$fake/pwsh"
        $p = New-MxcPolicy -ForPowerShell -ForModule MxcLeaf
        $p.ReadOnlyPaths | Should -Contain $fake
        $p.ReadOnlyPaths | Should -Contain $leaf
    }
    It 'refuses a pwsh whose folder is a volume root' {
        Register-TestLauncher (Join-Path ([IO.Path]::GetPathRoot($modules)) pwsh)
        Assert-Refused { New-MxcPolicy -ForPowerShell -WarningAction SilentlyContinue } MxcInvalidPolicy 'filesystem.readonlyPaths'
    }
}

Describe 'The grant for the container-side assembly' {
    BeforeAll {
        # A private copy of the module, so adding its folder cannot disturb other test files.
        $script:copy = New-Folder "$modules/copy"
        Get-ChildItem (Split-Path $env:MXC_TEST_MODULE) | Where-Object Name -ne container | Copy-Item -Destination $copy -Recurse
        function Get-CopyGrants([string] $Arguments) {
            & (Join-Path $PSHOME ($IsWindows ? 'pwsh.exe' : 'pwsh')) -NoProfile -Command "
                Import-Module '$copy/Microsoft.PowerShell.Mxc.psd1'
                (New-MxcPolicy $Arguments).ReadOnlyPaths"
        }
    }
    It 'is not added while the folder is missing' {
        Get-CopyGrants -Arguments "-ForModule '$leaf'" | Should -Not -Contain (Join-Path $copy container)
    }
    It 'is added by -ForModule and -ForPowerShell, and by nothing else, once it exists' {
        $null = New-Folder "$copy/container"
        Get-CopyGrants -Arguments "-ForModule '$leaf'" | Should -Contain (Join-Path $copy container)
        Get-CopyGrants -Arguments '-ForPowerShell' | Should -Contain (Join-Path $copy container)
        Get-CopyGrants -Arguments '' | Should -BeNullOrEmpty
    }
}