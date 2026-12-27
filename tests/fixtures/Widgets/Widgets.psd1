@{
    RootModule        = 'Widgets.psm1'
    ModuleVersion     = '3.0.0'
    GUID              = 'b9d0d4b5-3a52-4d5e-8c0f-0f3f6d1f0a01'
    Author            = 'PSMCX tests'
    Description       = 'The module the specification uses in its examples.'
    TypesToProcess    = 'Widgets.types.ps1xml'
    FormatsToProcess  = 'Widgets.format.ps1xml'
    FunctionsToExport = 'Get-Widget', 'Set-Widget', 'Update-Widget', 'Export-Widget', 'Remove-Widget', 'Get-WidgetState',
                        'Write-WidgetStream', 'Read-WidgetHost', 'Invoke-WidgetNative', 'Enter-WidgetShell', 'Invoke-WidgetScript',
                        'Get-WidgetSequence', 'Send-WidgetEvent', 'Get-WidgetOption', 'Test-WidgetLive'
    AliasesToExport   = 'gwid'
    CmdletsToExport   = @()
    VariablesToExport = @()
    PrivateData       = @{ PSData = @{
        Tags = 'fixture'
        # @@PSDATA@@
    } }
}
