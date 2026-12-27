# The decision about containment covers every file a name could mean, so the file the engine loads must always be among them.
BeforeAll {
    . $PSScriptRoot/ProxyTest.ps1
    function Add-File($Path, $Text = '') { $f = Join-Path $TestRoot $Path; $null = New-Item -ItemType Directory -Force (Split-Path $f); Set-Content $f $Text }
    function Add-Mod($Folder, $Name, $Version) { Add-File "$Folder/$Name.psm1"; if ($Version) { Add-File "$Folder/$Name.psd1" "@{ RootModule = '$Name.psm1'; ModuleVersion = '$Version' }" } }
    Add-Mod a/Plain Plain; Add-Mod b/Plain Plain; Add-Mod cwd/Plain Plain; Add-Mod a/Both Both '1.0'; Add-Mod a/Sub/Deep Deep; Add-Mod a/Sub Sub; Add-File a/S1/S1.ps1; Add-File a/Loose.psm1
    Add-Mod a/Ver Ver; Add-Mod a/Ver/1.0 Ver '1.0'; Add-Mod a/Ver/2.0 Ver '2.0'; Add-Mod a/Ver/10.0 Ver '10.0'
    Add-Mod a/Odd/3.0 Odd '2.0'; Add-Mod a/Odd/1.0 Odd '1.0'; Add-Mod a/NoMan/2.0 NoMan; Add-Mod a/NoMan NoMan
    Add-File a/OnlyB/readme.txt; Add-Mod b/OnlyB OnlyB; Add-Mod 'a/With Space' 'With Space'; Add-Mod a/Old Old '1.0'; Add-Mod b/Old Old '5.0'; Add-Mod cwd/Rel Rel; Add-Mod cwd One '1.0'
    $script:oldPath = $env:PSModulePath
    $env:PSModulePath = (Join-Path $TestRoot a), (Join-Path $TestRoot b), $env:PSModulePath -join [IO.Path]::PathSeparator
    Push-Location (Join-Path $TestRoot cwd)
    function Get-Loaded([hashtable] $With) {
        Get-Module | Where-Object { "$($_.Path)".StartsWith($TestRoot) } | Remove-Module -Force
        try { Microsoft.PowerShell.Core\Import-Module @With -PassThru -ErrorAction Stop } catch { }
    }
}
AfterAll { Pop-Location; $env:PSModulePath = $oldPath; Remove-TestRoot }

Describe 'The files a module name could mean' {
    It 'include the one the engine loads for <_>' -ForEach 'Plain', 'plain', 'Both', 'Both.psm1', 'Both.psd1', 'Both/Both', 'Sub/Deep', 'Sub\Deep', 'Sub/Deep/Deep.psm1', 'S1', 'Ver', 'Odd', 'NoMan', 'OnlyB', 'Loose', 'Loose.psm1', 'With Space', 'Old',
        './Plain', '.\Plain', './One', './One.psm1', 'One', 'Rel', './Rel/', '../cwd/Rel', '{0}/a/Ver', '{0}/a/Both/Both', '{0}/a/Both/Both.psm1', '{0}/a/S1/S1.ps1', '{0}/a/Ver/2.0', 'Pl*', './P*', 'V*r', 'Plain/', 'Plain/Plain.psm1' {
        $name = $_ -f $TestRoot
        $files = Invoke-Internal ProxyGeneration.ModuleLookup Find @($name, $ExecutionContext.SessionState, $env:PSModulePath)
        $loaded = Get-Loaded @{ Name = $name }
        foreach ($m in $loaded) {
            # A loaded module's path is its script file; the manifest beside it stands for it.
            $files | ForEach-Object { [IO.Path]::ChangeExtension($_, '.psm1') } | Should -Contain ([IO.Path]::ChangeExtension($m.Path, '.psm1')) -Because "'$name' loads $($m.Path)"
        }
    }
    It 'start with the one the engine loads, for the ways names are usually written' {
        foreach ($name in 'Plain', 'Both', 'Ver', 'OnlyB', 'Old', './Plain', './One.psm1', "$TestRoot/a/Ver") {
            $first = (Invoke-Internal ProxyGeneration.ModuleLookup Find @($name, $ExecutionContext.SessionState, $env:PSModulePath))[0]
            [IO.Path]::ChangeExtension($first, '.psm1') | Should -Be ([IO.Path]::ChangeExtension((Get-Loaded @{ Name = $name }).Path, '.psm1')) -Because $name
        }
    }
    It 'follow the version asked for' {
        foreach ($with in @{ Name = 'Ver'; MaximumVersion = '5.0' }, @{ Name = 'Ver'; RequiredVersion = '1.0' }, @{ Name = 'Ver'; MinimumVersion = '3.0' }, @{ Name = 'Old'; MinimumVersion = '2.0' }) {
            $v = { param($n) $with.ContainsKey($n) ? [version]$with[$n] : $null }
            $file = Invoke-Internal ProxyGeneration.ImportDecision Choose @($with.Name, $ExecutionContext.SessionState, (& $v MinimumVersion), (& $v MaximumVersion), (& $v RequiredVersion), $null)
            [IO.Path]::ChangeExtension($file, '.psm1') | Should -Be (Get-Loaded $with).Path
        }
    }
}

Describe 'Import-MxcModule with the path of a folder' {
    It 'takes the version folder, as the built-in does, when a module file lies beside it' {
        Add-Mod a/Mix Mix '0.5'; Add-Mod a/Mix/2.0 Mix '2.0'
        $Sessions.Metadata['Mix'] = New-Metadata -Name Mix -Version 2.0 -Commands @(@{ name = 'Get-Mix'; kind = 'Function'; parameters = @() })
        $folder = Join-Path $TestRoot a Mix
        $engine = (Get-Loaded @{ Name = $folder }).Path
        $engine | Should -BeLike (Join-Path '*' 2.0 Mix.psm1)
        Get-Module Mix | Remove-Module
        $m = Import-MxcModule $folder -MxcPolicy (New-TestPolicy) -PassThru
        [IO.Path]::ChangeExtension($m.MxcSession.Modules[0], '.psm1') | Should -Be $engine
    }
}
