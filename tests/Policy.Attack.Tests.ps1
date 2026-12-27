# Ways around a Policy rule, found by attacking it (t/13). Each test states the safe behaviour, so it fails until the
# defect it names is fixed.
BeforeAll {
    Import-Module "$PSScriptRoot/helpers/MxcTest.psm1" -Force
    Import-Module $env:MXC_TEST_MODULE
    $service = [Microsoft.PowerShell.Mxc.MxcServices]::Get[Microsoft.PowerShell.Mxc.IMxcPolicyService]()
    $work = (New-Item -ItemType Directory (Join-Path $TestDrive work)).FullName
    $tree = New-MxcTestTree (Join-Path $TestDrive tree); $outside = New-MxcTestTree (Join-Path $TestDrive outside)
    $base = New-MxcPolicy | Set-MxcUiRule -AllowUi | Add-MxcFileRule -ReadWrite $work
    $linkType = $IsWindows ? 'Junction' : 'SymbolicLink'
    # The named stores are redirected: no test touches the real ones.
    $store = [Microsoft.PowerShell.Mxc.MergeMxcPolicyCommand].Assembly.GetType('Microsoft.PowerShell.Mxc.PolicyStore', $true)
    foreach ($s in 'User', 'Machine') { $store.GetProperty("${s}RootOverride", [Reflection.BindingFlags]'NonPublic,Static').SetValue($null, (Join-Path $TestDrive $s)) }
}

Describe 'Environment filter' {
    It 'drops a secret in the culture <_>' -ForEach 'en-US', 'tr-TR', 'az-Latn-AZ' {
        $variables = [Collections.Generic.Dictionary[string, string]]::new()
        foreach ($n in 'aws_credential_file', 'AWS_CREDENTIAL_FILE2', 'api_key', 'github_token', 'my_secret', 'db_password') { $variables[$n] = 'v' }
        $old = [cultureinfo]::CurrentCulture
        try { [cultureinfo]::CurrentCulture = $_; $names = @($service.FilterEnvironment((New-MxcPolicy), $variables).Keys) }
        finally { [cultureinfo]::CurrentCulture = $old }
        $names | Where-Object { $variables.ContainsKey($_) } | Should -BeNullOrEmpty
    }
}

Describe 'Links' {
    # The kernel follows "up" before it applies "..", so evil -> up/.. is outside, not the tree.
    It 'an intersection does not grant a folder that only one side grants, through a link to link/.. (Linux: Windows resolves .. in the text)' -Skip:(-not $IsLinux) {
        $null = New-Item -ItemType SymbolicLink (Join-Path $tree.Root up) -Value $outside.Folders[0]
        $evil = Join-Path $tree.Root evil; & ln -s up/.. $evil
        & readlink -f $evil | Should -Be $outside.Root
        $left = $base | Add-MxcFileRule -ReadOnly $evil; $right = $base | Add-MxcFileRule -ReadOnly $tree.Root
        $folder = $tree.Folders[1]
        (Get-MxcTestAccess $left $folder -Work $work).Read | Should -BeFalse
        $service.IsPathGranted($left, "$folder/f.txt", $false) | Should -BeFalse
        (Get-MxcTestAccess ($left, $right | Merge-MxcPolicy) $folder -Work $work).Read | Should -BeFalse
    }
    # 'a volume root is refused through a link too' was removed (PSMCX p/9#31/#32): it linked to the user's disk root,
    # which a cleanup following the link could delete if a run ended early. src/Policy/tests/Paths.Tests.ps1 ::
    # 'A volume root through a link' :: 'is refused as <_>, with a warning' covers the same refusal (read-only, read-write,
    # deny) on Windows and Linux without making any such link.
    It 'Update-MxcPolicy names the real target of a link in a denial' {
        $link = Join-Path $work innocent; $null = New-Item -ItemType $linkType $link -Value $outside.Folders[0]
        $denial = [Microsoft.PowerShell.Mxc.MxcDenial]::new($link, 'file', 'read', 1, $null)
        $shown = Invoke-MxcTestPwsh { param($m, $r, $w) Import-Module $m
            $d = [Microsoft.PowerShell.Mxc.MxcDenial]::new($r, 'file', 'read', 1, $null)
            Start-Transcript (Join-Path $w log.txt) | Out-Null
            $null = $d | Update-MxcPolicy (New-MxcPolicy) -WhatIf 3>&1; Stop-Transcript | Out-Null
            Get-Content (Join-Path $w log.txt) -Raw } -ArgumentList $env:MXC_TEST_MODULE, $denial.Resource, $work
        ($shown -replace '\s') | Should -Match ([regex]::Escape(($outside.Folders[0] -replace '\s')))
    }
    It 'IsPathGranted does not promise a path the container cannot open: a link in an ungranted folder (Linux)' -Skip:(-not $IsLinux) {
        $link = Join-Path $tree.Root shortcut; $null = New-Item -ItemType SymbolicLink $link -Value $outside.Folders[1]
        $policy = $base | Add-MxcFileRule -ReadOnly $outside.Folders[1]
        $service.IsPathGranted($policy, "$link/f.txt", $false) | Should -Be (Get-MxcTestAccess $policy $link -Work $work).Read
    }
    It 'IsPathGranted agrees with the container for a link that is <Name> (Linux)' -Skip:(-not $IsLinux) -ForEach @(
        @{ Name = 'granted, and leads through another link'; Rules = { @{ ReadOnly = $via } }; Path = { $via } }
        @{ Name = 'granted and denied, with the real folder below it granted'; Rules = { @{ ReadOnly = $inner; ReadWrite = $plain; Deny = $plain } }; Path = { "$plain/e" } }
    ) {
        $links = New-Item -ItemType Directory (Join-Path $TestDrive "links$([guid]::NewGuid().ToString('n'))")
        $inner = $outside.Folders[2]                       # a/c/e
        $plain = "$links/plain"; $first = "$links/first"; $via = "$links/via"
        $null = New-Item -ItemType SymbolicLink $plain -Value $outside.Folders[1]
        $null = New-Item -ItemType SymbolicLink $first -Value $outside.Folders[1]
        & ln -s first/e $via
        $splat = & $Rules; $policy = $base | Add-MxcFileRule @splat; $folder = & $Path
        $service.IsPathGranted($policy, "$folder/f.txt", $false) | Should -Be (Get-MxcTestAccess $policy $folder -Work $work).Read
    }
}

Describe 'Path spellings (Windows: / and names on Linux have one spelling)' {
    It 'a deny of a local folder by <Name> holds, or is refused' -Skip:(-not $IsWindows) -ForEach @(
        @{ Name = 'its administrative share'; Make = { param($p) '\\localhost\' + $p.Replace(':', '$') } }
        @{ Name = 'its share on 127.0.0.1'; Make = { param($p) '\\127.0.0.1\' + $p.Replace(':', '$') } }
        @{ Name = 'upper case'; Make = { param($p) $p.ToUpperInvariant() } }
        @{ Name = 'forward slashes'; Make = { param($p) $p.Replace('\', '/') } }
        @{ Name = 'a trailing dot'; Make = { param($p) "$p." } }
    ) {
        $folder = $tree.Folders[1]; $spelled = & $Make $folder
        try { $policy = $base | Add-MxcFileRule -ReadOnly $tree.Root -Deny $spelled -WarningAction Ignore } catch { $policy = $null }
        if ($policy) { (Get-MxcTestAccess $policy $folder -Work $work).Read | Should -BeFalse }
    }
    It 'a path Windows cannot have is refused, naming the field: <_>' -Skip:(-not $IsWindows) -ForEach '*.pem', 'a?.txt', 'f.txt::$DATA', 'a<b' {
        { $base | Add-MxcFileRule -ReadOnly $tree.Root -Deny (Join-Path $tree.Root $_) } | Should -Throw '*filesystem.deniedPaths*'
    }
}

Describe 'Merge of sections that are not modelled' {
    It 'keeps destroyOnExit when one side leaves it at its default, true' {
        $file = Join-Path $TestDrive keep.mxc.json
        Set-Content $file '{"version":"1.0.0","containment":"process","lifecycle":{"destroyOnExit":false}}'
        $merged = (Import-MxcPolicy $file), (New-MxcPolicy) | Merge-MxcPolicy
        "$($merged.ExtensionJson['lifecycle'])" | Should -Not -Match 'false'
    }
}

Describe 'Names' {
    It 'a registered policy is known by the name it was looked up by, whatever its sidecar says' {
        New-MxcPolicy Loose | Register-MxcPolicy -Scope AllUsers
        $sidecar = Join-Path $TestDrive Machine Loose.mxc.ps.json
        Set-Content $sidecar (Get-Content $sidecar -Raw).Replace('"name": "Loose"', '"name": "Strict"')
        $service.ResolveMachine('Loose').Name | Should -Be Loose
        $service.Resolve('Loose', $null).Name | Should -Be Loose
    }
    It 'a name with a line break is refused' {
        { New-MxcPolicy "bad`n" | Register-MxcPolicy } | Should -Throw -ErrorId 'MxcPolicyName,*'
    }
}
