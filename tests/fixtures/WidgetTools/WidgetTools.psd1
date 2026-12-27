@{
    RootModule        = 'WidgetTools.psm1'
    ModuleVersion     = '1.0.0'
    GUID              = 'b9d0d4b5-3a52-4d5e-8c0f-0f3f6d1f0a02'
    Author            = 'PSMCX tests'
    Description       = 'Depends on Widgets: for -ForModule, session sharing and fusion across modules.'
    RequiredModules   = 'Widgets'
    FunctionsToExport = 'Measure-Widget', 'Get-WidgetSize'
    CmdletsToExport   = @(); AliasesToExport = @(); VariablesToExport = @()
}
