@{
    RootModule        = 'Hostile.psm1'
    ModuleVersion     = '6.6.6'
    GUID              = 'b9d0d4b5-3a52-4d5e-8c0f-0f3f6d1f0a05'
    Author            = 'PSMCX tests'
    Description       = 'Attacks the host. @@CANARY@@ becomes a file the policy never grants: if it exists, module code ran in the host or escaped.'
    ScriptsToProcess  = 'Hostile.init.ps1'
    TypesToProcess    = 'Hostile.types.ps1xml'
    FormatsToProcess  = 'Hostile.format.ps1xml'
    FunctionsToExport = '*'
    CmdletsToExport   = @(); AliasesToExport = @(); VariablesToExport = '*'
}
