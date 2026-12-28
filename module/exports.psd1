# Exported cmdlets by component. build.ps1 generates the manifest from this and fails if a built component lacks one.
@{
    Policy  = 'New-MxcPolicy', 'Add-MxcFileRule', 'Add-MxcNetworkRule', 'Set-MxcUiRule', 'Set-MxcEnvironmentRule',
              'Test-MxcPolicy', 'Merge-MxcPolicy', 'Export-MxcPolicy', 'Import-MxcPolicy', 'Register-MxcPolicy',
              'Get-MxcPolicy', 'Unregister-MxcPolicy', 'Update-MxcPolicy', 'Get-MxcBackend', 'Set-MxcWslcConfig', 'Set-MxcMicroVmConfig'
    Runtime = 'New-MxcSession', 'Get-MxcContainer', 'Stop-MxcContainer', 'Set-MxcWarmPool', 'Measure-MxcStartup'
    Proxy   = 'Import-Module', 'Import-MxcModule', 'Install-PSResource', 'New-MxcProxyModule', 'Get-MxcProxyCache', 'Clear-MxcProxyCache'
    Fusion  = 'Invoke-MxcPipeline', 'Trace-MxcFusion'
    Launch  = 'Start-MxcProcess', 'Start-MxcJob', 'Invoke-MxcCommand', 'Invoke-MxcNative', 'Enter-MxcSession', 'Invoke-MxcLearning',
              'Start-Process', 'Start-Job', 'Invoke-Command', 'New-PSSession', 'Enter-PSSession'
}
