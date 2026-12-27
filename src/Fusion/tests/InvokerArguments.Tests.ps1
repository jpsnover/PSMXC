BeforeAll {
    . $PSScriptRoot/Common.ps1
    $PSMxcFusionPreference = 'None'
    $s = [TestSession]::new('BuildTools', $WidgetsPath)
    $proxy = Import-TestProxy $s
}
AfterAll { Remove-Module Widgets -Force -ErrorAction Ignore; $s.Dispose() }

Describe 'Path arguments' {
    BeforeAll { $dir = (New-Item -ItemType Directory (Join-Path $TestDrive paths) -Force).FullName; $dir = (Resolve-Path -LiteralPath $dir).ProviderPath }
    BeforeEach { Push-Location -LiteralPath $dir }
    AfterEach { Pop-Location }

    It 'resolves <Name> against the caller''s location' -ForEach @(
        @{ Name = 'Path'; Splat = @{ Path = './a.json' } }, @{ Name = 'LiteralPath'; Splat = @{ LiteralPath = './a.json' } }
        @{ Name = 'FilePath'; Splat = @{ FilePath = 'a.json' } }, @{ Name = 'a parameter marked [MxcPath()]'; Splat = @{ Marked = 'a.json' } }
    ) { Resolve-Widget @Splat | Should -Be (Join-Path $dir a.json) }

    It 'resolves every element of a list, and keeps wildcards' {
        Resolve-Widget -Path a, '*.json' | Should -Be (Join-Path $dir a), (Join-Path $dir *.json)
    }
    It 'resolves PowerShell drives and provider paths, which the container does not have' {
        $null = New-PSDrive -Name Widg -PSProvider FileSystem -Root $dir -Scope Global
        try { Resolve-Widget -Path Widg:/x | Should -Be (Join-Path $dir x) } finally { Remove-PSDrive Widg }
        Resolve-Widget -Path "Microsoft.PowerShell.Core\FileSystem::$dir" | Should -Be $dir
    }
    It 'sends a FileInfo as its full path' { Resolve-Widget -File (Join-Path $dir f.txt) | Should -Be (Join-Path $dir f.txt) }
    It 'leaves alone what is not a file-system path' {
        Resolve-Widget -Path 'https://example.org/x' | Should -Be 'https://example.org/x'
        Resolve-Widget -Path Env:PATH | Should -Be Env:PATH
        Resolve-Widget -Plain ./a.json | Should -Be ./a.json
    }
    It 'resolves a path piped by value or by property, without changing the caller''s object' {
        './a.json' | Resolve-Widget | Should -Be (Join-Path $dir a.json)
        $o = [pscustomobject]@{ FullName = './b.json' }
        $o | Resolve-Widget | Should -Be (Join-Path $dir b.json)
        $o.FullName | Should -Be ./b.json
    }
}

Describe 'Commands without CmdletBinding' {
    BeforeAll {
        # What Proxy generates for them.
        $m = New-Module -Name Simple {
            function Get-Loose {
                [CmdletBinding(PositionalBinding = $false)] [Microsoft.PowerShell.Mxc.MxcProxy(Module = 'Widgets', Command = 'Get-Loose', IsSimple = $true)]
                param([string] $Name, [Parameter(ValueFromPipeline)] [object] $MxcInputObject, [Parameter(ValueFromRemainingArguments)] [object[]] $MxcArguments)
                begin { $mxc = [Microsoft.PowerShell.Mxc.MxcProxyInvoker]::Begin($PSCmdlet, $PSBoundParameters) } process { $mxc.Process($_) } end { $mxc.End() } clean { if ($mxc) { $mxc.Dispose() } }
            }
        }
        [Microsoft.PowerShell.Mxc.MxcProxyModules]::Bind($m, [Microsoft.PowerShell.Mxc.MxcProxyBinding]::new($s, 'Widgets', $WidgetsPath))
    }
    AfterAll { Remove-Module Simple }
    BeforeEach { $s.Reset() }

    It 'get loose arguments by position and no common parameters' {
        Get-Loose -Name a 1 two -Verbose -ErrorAction SilentlyContinue | Should -Be 'a:1,two'
        $p = $s.Stages[0][0].Parameters
        $p.Name | Should -Be Name, $null, $null
    }
    It 'get piped input once' { 7 | Get-Loose -Name b | Should -Be 'b::7'; $s.Stages[0][0].Parameters.Name | Should -Be Name }
}

Describe 'Script-block arguments' {
    BeforeAll {
        $open = [TestSession]::new('Open', $WidgetsPath); $open.Options.EndpointLanguageMode = 'ConstrainedLanguage'
        $m = Import-TestProxy $open -Module OpenWidgets -Prefix Open
    }
    AfterAll { Remove-Module OpenWidgets -Force; $open.Dispose() }
    BeforeEach { $open.Reset(); $s.Reset() }

    It 'refuses one when the endpoint is NoLanguage, before anything runs' {
        { Get-Widget | Find-Widget -Filter { $true } } | Should -Throw -ErrorId 'MxcScriptBlockNotAllowed,Find-Widget'
        { Find-Widget -Options @{ Filter = @(1, { $true }) } } | Should -Throw -ErrorId 'MxcScriptBlockNotAllowed,Find-Widget'
        $s.Sent.Count | Should -Be 0
    }
    It 'sends text and only the variables the block reads, by value' {
        $min = 1; $secret = 'hunter2'
        (Get-OpenWidget | Find-OpenWidget -Filter { param($w) $w.Size -gt $min }).Name | Should -Be w2, w3
        $b = $open.Stages[1][0].Parameters[0].Value
        $b | Should -BeOfType Microsoft.PowerShell.Mxc.MxcScriptBlock
        $b.Variables.Keys | Should -Be min
    }
    It 'rewrites $using: and converts blocks inside hashtables' {
        $min = 1
        Get-OpenWidget -Count 1 | Find-OpenWidget -Options @{ Filter = { param($w) "$($w.Name)$using:min" } } | Should -Be options:w11
        $open.Stages[1][0].Parameters[0].Value.Filter.Text | Should -Not -BeLike '*using*'
    }
    It 'refuses a block that captures itself' {
        $loop = $null; $loop = { & $loop }
        { Find-OpenWidget -Filter $loop } | Should -Throw -ErrorId 'MxcScriptBlockRecursive,*'
    }
}

Describe 'Refusals' {
    It 'throws when the proxy is not bound to a session, and never picks one by name' {
        $m = Import-TestProxy $s -Module Loose -Prefix Loose -Unbound
        try { { Get-LooseWidget } | Should -Throw -ErrorId 'MxcProxyNotBound,*' } finally { Remove-Module Loose }
    }
    It 'reports a refused launch with the policy as target' {
        $p = [Microsoft.PowerShell.Mxc.MxcPolicy]@{ Name = 'Bad' }
        $bad = [TestSession]::new('Bad', $WidgetsPath)
        $bad.StartFailure = [Microsoft.PowerShell.Mxc.MxcException]::new('MxcLaunchRefused', 'filesystem.readonlyPaths is wrong', 'filesystem.readonlyPaths', $p, $null)
        $m = Import-TestProxy $bad -Module BadWidgets -Prefix Bad
        try {
            $e = { Get-BadWidget } | Should -Throw -ErrorId 'MxcLaunchRefused,*' -PassThru
            $e.TargetObject | Should -Be $p; $e.Exception.Field | Should -Be filesystem.readonlyPaths
        } finally { Remove-Module BadWidgets }
    }
}
