@{
    RootModule        = 'BinaryWidgets.dll'
    ModuleVersion     = '1.0.0'
    GUID              = 'b9d0d4b5-3a52-4d5e-8c0f-0f3f6d1f0a04'
    Author            = 'PSMCX tests'
    Description       = 'Compiled cmdlets, compiled from BinaryWidgets.cs when a test copies the fixture.'
    CmdletsToExport   = 'Get-BinaryPart', 'Update-BinaryPart', 'Open-BinaryStream', 'Read-BinaryStream', 'Read-BinaryFile'
    FunctionsToExport = @(); AliasesToExport = @(); VariablesToExport = @()
}
