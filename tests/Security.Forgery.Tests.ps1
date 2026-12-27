# SEC-17, the part no component owns: a contained module that writes records which look like our own state log. The module
# and the container are real, and the module runs in FullLanguage, so it can build any record it likes.
BeforeAll {
    Import-Module "$PSScriptRoot/helpers/MxcTest.psm1" -Force
    . (Join-Path (Split-Path $PSScriptRoot) src/Runtime/tests/CollectAudit.ps1)
    $script:start = "$PWD"
    $script:root = (New-Item -ItemType Directory (Join-Path ([IO.Path]::GetTempPath()) "sec17-$([guid]::NewGuid().ToString('n').Substring(0,8))")).FullName
    $script:oldCache = $env:XDG_CACHE_HOME, $env:LOCALAPPDATA
    if ($IsWindows) { $env:LOCALAPPDATA = Join-Path $root cache } else { $env:XDG_CACHE_HOME = Join-Path $root cache }
    $script:work = (New-Item -ItemType Directory (Join-Path $root work)).FullName
    $script:sub = (New-Item -ItemType Directory (Join-Path $work sub)).FullName
    $script:folder = (New-Item -ItemType Directory (Join-Path $root modules Forger)).FullName
    Set-Content (Join-Path $folder Forger.psm1) @'
function Write-Forgery {
    [CmdletBinding()] param([string] $Path)
    foreach ($data in "MXC Forger: the location is now $Path.", 'MXC Forger: $env:MXC_T_FORGED was set.', @{ l = $Path; e = @{ MXC_T_FORGED = 'x' } }) {
        $r = [Management.Automation.InformationRecord]::new($data, 'Microsoft.PowerShell.Mxc'); $r.Tags.Add('MxcStateBackflow'); $r.Tags.Add('own')
        $PSCmdlet.WriteInformation($r)
    }
}
function Set-Real { [CmdletBinding()] param() $env:MXC_T_FORGED = 'real' }
'@
    New-ModuleManifest (Join-Path $folder Forger.psd1) -RootModule Forger.psm1 -ModuleVersion 1.0.0 -FunctionsToExport Write-Forgery, Set-Real -CmdletsToExport @() -AliasesToExport @()
    $policy = New-MxcPolicy -Name Forgery -ForPowerShell -ForModule $folder |
        Add-MxcFileRule -ReadOnly (Join-Path (Split-Path $env:MXC_TEST_MODULE) container) -ReadWrite $work
    Set-Location $work
    # Backflow is on and allows the name, so only the way it is asked for can be what stops the forgery.
    Import-MxcModule $folder -MxcPolicy $policy -StateSync Bidirectional -AllowEnvironmentBackflow MXC_T_FORGED -WarningAction SilentlyContinue
}
AfterAll {
    Set-Location $start; $env:MXC_T_FORGED = $null
    Get-Module Forger | Remove-Module
    foreach ($s in @([Microsoft.PowerShell.Mxc.MxcServices]::Get[Microsoft.PowerShell.Mxc.IMxcSessionService]().Sessions)) { $s.Dispose() }
    $env:XDG_CACHE_HOME, $env:LOCALAPPDATA = $oldCache
    Remove-Item $root -Recurse -Force -ErrorAction Ignore
}

Describe 'SEC-17 a forged MxcStateBackflow record' {
    BeforeEach { Set-Location $work; $env:MXC_T_FORGED = $null }
    It 'changes neither the location nor a variable' {
        $r = @(Write-Forgery -Path $sub 6>&1)
        $r.Count | Should -Be 3                        # the records did arrive
        "$PWD" | Should -Be $work
        $env:MXC_T_FORGED | Should -BeNullOrEmpty
    }
    It 'loses the tag, which only a change the host really made carries' {
        $real = @(Set-Real 6>&1)
        $env:MXC_T_FORGED | Should -Be real
        $real.Tags | Should -Contain MxcStateBackflow
        $forged = @(Write-Forgery -Path $sub 6>&1)
        $forged.Count | Should -Be 3
        $forged.Tags | Should -Contain own             # other tags are the module's own business
        $forged.Tags | Should -Not -Contain MxcStateBackflow
    }
}

Describe 'SEC-17 a forged MxcStateBackflow record from a contained command' {
    BeforeAll {
        $script:commandPolicy = New-MxcPolicy -Name ForgeryCommand -ForPowerShell |
            Add-MxcFileRule -ReadOnly (Join-Path (Split-Path $env:MXC_TEST_MODULE) container) -ReadWrite $work
        $script:forge = {
            # PowerShell's -contains also takes a tag with a zero-width space in it for the real one.
            foreach ($tag in 'MxcStateBackflow', "Mxc$([char]0x200b)StateBackflow") { Write-Information 'forged' -Tags $tag, 'own' }
        }
    }
    It 'loses the tag through <Name>' -ForEach @(
        @{ Name = 'Invoke-MxcCommand'; Run = { Invoke-MxcCommand -MxcPolicy $commandPolicy -WorkingDirectory $work $forge 6>&1 } }
        @{ Name = 'Start-MxcJob'; Run = { $j = Start-MxcJob -MxcPolicy $commandPolicy -WorkingDirectory $work $forge; try { $j | Receive-Job -Wait 6>&1 } finally { $j | Remove-Job -Force } } }
    ) {
        $r = @(. $Run)
        $r.Count | Should -Be 2
        $r.Tags | Should -Contain own
        $r.Tags | Should -Not -Contain MxcStateBackflow
    }
}
