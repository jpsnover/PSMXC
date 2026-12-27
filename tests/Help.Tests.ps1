# Every cmdlet of a component that has landed needs help. Add the component here when it lands.
BeforeDiscovery {
    $components = @('Policy', 'Runtime', 'Proxy', 'Fusion', 'Launch')
    $names = @(foreach ($c in $components) { (& "$PSScriptRoot/help/$c.help.ps1").Commands.Keys })
}

Describe 'Help' {
    BeforeAll {
        Import-Module "$PSScriptRoot/helpers/MxcTest.psm1" -Force
        $names = @(foreach ($f in Get-ChildItem "$PSScriptRoot/help" -Filter *.help.ps1) { (& $f.FullName).Commands.Keys })
        # Examples that launch a container, go interactive, or are platform-specific are marked NoRun in the source:
        # they are still shown in the help and still checked for presence, but not executed here. Match on the code text.
        $noRun = @(foreach ($f in Get-ChildItem "$PSScriptRoot/help" -Filter *.help.ps1) {
            foreach ($cmd in (& $f.FullName).Commands.Values) { foreach ($e in $cmd.Examples) { if ($e.NoRun) { "$($e.Code)".Replace("`r", '') } } }
        })
        # A copy of the module with this repository's help beside it, used in a child process so no file stays locked.
        $copy = Join-Path $TestDrive Microsoft.PowerShell.Mxc
        Copy-Item -LiteralPath (Split-Path $env:MXC_TEST_MODULE) -Destination $copy -Recurse
        $null = New-Item -ItemType Directory "$copy/en-US" -Force
        Copy-Item "$PSScriptRoot/help/en-US/*" "$copy/en-US"
        $facts = Invoke-MxcTestPwsh -TimeoutSeconds 120 -ArgumentList "$copy/Microsoft.PowerShell.Mxc.psd1", $names, (Join-Path $TestDrive examples), $noRun {
            param($psd1, $names, $root, $noRun)
            $PSStyle.OutputRendering = 'PlainText'
            Import-Module $psd1
            $flags = [Reflection.BindingFlags]'NonPublic,Static'
            $store = [Microsoft.PowerShell.Mxc.MergeMxcPolicyCommand].Assembly.GetType('Microsoft.PowerShell.Mxc.PolicyStore', $true)
            $null = New-Item -ItemType Directory $root -Force
            foreach ($name in $names) {
                $help = Get-Help "Microsoft.PowerShell.Mxc\$name" -Full; $i = 0
                $common = [Management.Automation.PSCmdlet]::CommonParameters + [Management.Automation.PSCmdlet]::OptionalCommonParameters
                $results = foreach ($e in $help.examples.example) {
                    # NoRun examples launch, go interactive, or are platform-specific: shown and checked for presence, not run here.
                    if ("$($e.code)".Replace("`r", '') -in $noRun) { [pscustomobject]@{ Code = $e.code; Problem = $null }; continue }
                    # Each example starts from the same fresh folder and store.
                    $dir = Join-Path $root "$name$((++$i))"
                    foreach ($d in 'src/.secrets', 'out', 'secrets', 'policies') { $null = New-Item -ItemType Directory (Join-Path $dir $d) -Force }
                    foreach ($s in 'User', 'Machine') { $store.GetProperty("${s}RootOverride", $flags).SetValue($null, (Join-Path $dir "store$s")) }
                    Set-Location $dir
                    $policy = New-MxcPolicy Demo | Add-MxcFileRule -ReadOnly ./src
                    New-MxcPolicy Build | Add-MxcFileRule -ReadWrite ./out | Export-MxcPolicy ./policies
                    New-MxcPolicy BuildTools | Add-MxcFileRule -ReadOnly ./src | Register-MxcPolicy
                    $denials = @([Microsoft.PowerShell.Mxc.MxcDenial]::new((Join-Path $dir out), 'file', 'write', 1, $null)
                        [Microsoft.PowerShell.Mxc.MxcDenial]::new('tcp://203.0.113.10:443', 'network', 'unknown', 1, $null))
                    $problem = $null; $Error.Clear()
                    try { $null = . ([scriptblock]::Create($e.code)) *>&1; if ($Error) { $problem = "$($Error[0])" } } catch { $problem = "$_" }
                    [pscustomobject]@{ Code = $e.code; Problem = $problem }
                }
                Set-Location $root
                [pscustomobject]@{
                    Name = $name; Synopsis = "$($help.Synopsis)".Trim(); Description = "$($help.description.Text)"; Examples = @($results)
                    # Read from the one result: Get-Help -Parameter takes over half a second a call on Linux.
                    Undescribed = @((Get-Command "Microsoft.PowerShell.Mxc\$name").Parameters.Values | Where-Object { $_.Name -notin $common -and -not $_.Attributes.Where({ $_ -is [Parameter] -and $_.DontShow }) } | ForEach-Object Name |
                        Where-Object { $key = $_; -not "$(($help.parameters.parameter | Where-Object name -EQ $key).description.Text)" })
                }
            }
        }
        # NoRun examples are never executed, so nothing else catches a wrong parameter in them (every Launch example is NoRun).
        # Statically: each must parse, and wherever it calls one of our cmdlets the named parameters must exist unambiguously
        # and fit one parameter set. A deliberately broken snippet (SelfTest) proves the check actually rejects a bad parameter.
        $noRunChecks = Invoke-MxcTestPwsh -TimeoutSeconds 120 -ArgumentList "$copy/Microsoft.PowerShell.Mxc.psd1", $names, $noRun {
            param($psd1, $names, $noRun)
            Import-Module $psd1
            $ours = [Collections.Generic.HashSet[string]]::new([string[]]$names, [StringComparer]::OrdinalIgnoreCase)
            $common = [Management.Automation.PSCmdlet]::CommonParameters + [Management.Automation.PSCmdlet]::OptionalCommonParameters
            function Test-Example {
                param($code)
                $errs = $null; $ast = [System.Management.Automation.Language.Parser]::ParseInput($code, [ref]$null, [ref]$errs)
                if ($errs) { return "parse error: $($errs[0].Message)" }
                foreach ($c in $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] }, $true)) {
                    $cname = $c.GetCommandName()
                    if (-not $cname -or -not $ours.Contains($cname)) { continue }
                    $info = Get-Command "Microsoft.PowerShell.Mxc\$cname" -ErrorAction Ignore
                    if (-not $info) { return "$cname is not a command" }
                    # What a built-in command takes only beside -MxcPolicy is not in its metadata; its class lists it.
                    $list = $info.ImplementingType.GetProperty('Added', [Reflection.BindingFlags]'Instance,NonPublic')
                    $given = $c.CommandElements.Where({ $_ -is [System.Management.Automation.Language.CommandParameterAst] -and $_.ParameterName -eq 'MxcPolicy' })
                    $added = $list -and $given ? @($list.GetValue($info.ImplementingType::new()).Item1) : @()
                    $allSets = @($info.ParameterSets.Name)
                    $sig = [Collections.Generic.List[object]]::new()   # a list, or one parameter's sets would be unrolled
                    foreach ($el in $c.CommandElements) {
                        if ($el -isnot [System.Management.Automation.Language.CommandParameterAst]) { continue }
                        $pn = $el.ParameterName
                        if ($pn -in $added) { continue }
                        try { $meta = $info.ResolveParameter($pn) } catch { return "$cname -$pn : $($_.Exception.InnerException.Message ?? $_.Exception.Message)" }
                        if ($meta.Name -in $common) { continue }
                        $keys = @($meta.ParameterSets.Keys)
                        $sig.Add(($keys -contains '__AllParameterSets' ? $allSets : $keys))
                    }
                    if ($sig.Count) {
                        $inter = [Collections.Generic.HashSet[string]]::new([string[]]$sig[0], [StringComparer]::OrdinalIgnoreCase)
                        foreach ($s in $sig) { $inter.IntersectWith([string[]]$s) }
                        if ($inter.Count -eq 0) { return "${cname}: its parameters fit no single parameter set" }
                    }
                }
                $null
            }
            [pscustomobject]@{
                Results  = @(foreach ($code in $noRun) { [pscustomobject]@{ Code = $code; Problem = Test-Example $code } })
                SelfTest = Test-Example 'Get-MxcContainer -PolcyName BuildTools'
            }
        }
    }
    It 'rejects a wrong parameter in an example (the NoRun check works)' {
        $noRunChecks.SelfTest | Should -Not -BeNullOrEmpty
    }
    It 'every NoRun example parses and uses only valid parameters of our cmdlets' {
        $noRunChecks.Results | Where-Object Problem | ForEach-Object { "$($_.Code)`n=> $($_.Problem)" } | Should -BeNullOrEmpty
    }
    It 'covers every cmdlet that <_> exports' -ForEach $components {
        $prefix = "Microsoft.PowerShell.Mxc.$_"; $file = "$prefix.dll"
        $exported = Invoke-MxcTestPwsh { param($m, $f) (Import-Module $m -PassThru).ExportedCmdlets.Values | Where-Object { "$($_.DLL)".EndsWith($f) } | ForEach-Object Name } -ArgumentList $env:MXC_TEST_MODULE, $file
        $exported | Should -Not -BeNullOrEmpty
        $exported | Where-Object { $_ -notin $names } | Should -BeNullOrEmpty
    }
    It '<_> has a synopsis, a description, and every parameter described' -ForEach $names {
        $f = $facts | Where-Object Name -EQ $_
        $f.Synopsis | Should -Not -BeNullOrEmpty
        # Without help, Get-Help shows the syntax as the synopsis.
        $f.Synopsis | Should -Not -BeLike "$_*"
        $f.Description | Should -Not -BeNullOrEmpty
        $f.Undescribed | Should -BeNullOrEmpty
    }
    It '<_> has examples that run without an error' -ForEach $names {
        $f = $facts | Where-Object Name -EQ $_
        $f.Examples.Count | Should -BeGreaterThan 0
        $f.Examples | Where-Object Problem | ForEach-Object { "$($_.Code)`n=> $($_.Problem)" } | Should -BeNullOrEmpty
    }
    It 'is generated from the current text and parameters of <_>' -ForEach $components {
        $new = Invoke-MxcTestPwsh { param($s, $m, $c, $d) & $s -ModulePath $m -Component $c -Destination $d } -ArgumentList "$PSScriptRoot/help/Build-Help.ps1", $env:MXC_TEST_MODULE, $_, (Join-Path $TestDrive generated)
        [IO.File]::ReadAllText($new) | Should -BeExactly ([IO.File]::ReadAllText("$PSScriptRoot/help/en-US/Microsoft.PowerShell.Mxc.$_.dll-Help.xml").Replace("`r", ''))
    }
    It 'ships in the module for <_>' -ForEach $components {
        $file = "en-US/Microsoft.PowerShell.Mxc.$_.dll-Help.xml"
        Join-Path (Split-Path $env:MXC_TEST_MODULE) $file | Should -Exist
    }
}
