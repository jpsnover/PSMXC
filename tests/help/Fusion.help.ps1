# Source text for the help of the Fusion cmdlets. Build-Help.ps1 turns it into MAML. Help.Tests.ps1 runs every example;
# examples that would start a container, or need a contained module loaded, are marked NoRun and only illustrate.
@{
    Common = @{
        ScriptBlock = 'The script block whose pipeline runs in the container.'
    }
    Commands = [ordered]@{
        'Invoke-MxcPipeline' = @{
            Synopsis = 'Runs a script block''s pipeline inside a container.'
            Description = 'Runs the pipeline of a script block in the container of one or more contained modules, so that only the last command''s output returns to the host. It is the phase 0 way to force a whole segment to run contained, useful when local-looking glue should run inside too.', 'The block''s commands must belong to the given modules, or to a module whose command the block calls.'
            Parameters = @{
                Module      = 'Contained modules whose session runs the pipeline. Optional when the block calls one of their commands.'
                InputObject = 'Input for the first command of the block.'
            }
            Examples = @(
                @{ Title = 'Run a fused segment in the container'; Code = 'Invoke-MxcPipeline -Module Widgets { Get-Widget | Update-Widget -Size 10 | Export-Widget -Path .\w.json }'; Remarks = 'Only Export-Widget''s output returns to the host.'; NoRun = $true }
            )
            Links = 'Trace-MxcFusion', 'Import-MxcModule'
        }
        'Trace-MxcFusion' = @{
            Synopsis = 'Shows how a script block''s pipelines would be fused.'
            Description = 'Returns one row for each stage of each pipeline in a script block, saying whether it would run in a container or the host, which fused run it belongs to, and the arguments and caller variables that would be sent. It runs none of the block.'
            Parameters = @{}
            Examples = @(
                @{ Title = 'See what fusion would decide'; Code = 'Trace-MxcFusion { Get-Widget | Where-Object Size -gt 5 | Set-Widget -Color Red }'; Remarks = 'Each row names the stage, its session and the decision.'; NoRun = $true }
            )
            Links = 'Invoke-MxcPipeline', 'Import-MxcModule'
        }
    }
}
