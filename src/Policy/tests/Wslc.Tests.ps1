# The WSL container backend: a Linux container that has the granted folders under /mnt/<drive>, spelled as the policy
# spells them. What MXC accepts is asked of the real executor's validation (--dry-run), which starts nothing; what
# keeps the container in is run in a real container, where this machine has wslc and a pulled image.
BeforeDiscovery {
    $hasImages = $IsWindows -and (Test-Path (Join-Path $env:ProgramFiles 'WSL/wslc.exe')) -and
        (Test-Path (Join-Path ([IO.Path]::GetTempPath()) 'mxc-wslc-sessions/storage.vhdx'))
    # The network rules are tried against two public addresses that answer on port 80.
    $hasInternet = $hasImages -and [Net.Sockets.TcpClient]::new().ConnectAsync('1.1.1.1', 80).Wait(3000)
}

BeforeAll {
    . "$PSScriptRoot/Helpers.ps1"
    Set-TestStore (New-TestRoot store)
    $script:root = New-TestRoot wslc

    function New-Spec([string] $Command = '/bin/true', $Folder) {
        $environment = [Collections.Generic.Dictionary[string, string]]::new()
        if (-not $Folder) { $Folder = [NullString]::Value }
        [Microsoft.PowerShell.Mxc.MxcProcessSpec]::new($Command, $Folder, $environment, 60000)
    }
    function New-Wslc { (New-MxcPolicy -Containment Wslc).psobject.BaseObject }
    # Until module/exports.psd1 lists it, the cmdlet comes from the component's own nested module.
    if (-not (Get-Command Set-MxcWslcConfig -ErrorAction Ignore)) {
        Get-Module Microsoft.PowerShell.Mxc.Policy -All | Import-Module -Global
    }
    function Get-Request($Policy, $Spec = (New-Spec)) { ConvertTo-Hashtable $Service.ToMxcJson($Policy, $Spec) }
    # The same path with the case of every letter below the drive turned round.
    function Get-OtherCase([string] $Path) {
        $Path.Substring(0, 3) + -join ($Path.Substring(3).ToCharArray() |
            ForEach-Object { if ([char]::IsUpper($_)) { [char]::ToLower($_) } else { [char]::ToUpper($_) } })
    }
    function Get-Availability([string] $Wsl, [string] $Store) {
        $type = [Microsoft.PowerShell.Mxc.MergeMxcPolicyCommand].Assembly.GetType('Microsoft.PowerShell.Mxc.WslcRules', $true)
        $type.GetMethod('Available', [type[]]@([string], [string])).Invoke($null, @($Wsl, $Store))
    }
}

Describe 'Availability, which MXC cannot be asked for' {
    It 'is <Expected> with wslc <Wslc> and pulled images <Images>' -ForEach @(
        @{ Wslc = $false; Images = $false; Expected = $false }
        @{ Wslc = $false; Images = $true; Expected = $false }
        @{ Wslc = $true; Images = $false; Expected = $null }
        @{ Wslc = $true; Images = $true; Expected = $true }
    ) {
        $wsl = New-Folder (Join-Path $root "wsl-$Wslc-$Images")
        $store = New-Folder (Join-Path $root "images-$Wslc-$Images")
        if ($Wslc) { Set-Content (Join-Path $wsl wslc.exe) '' }
        if ($Images) { Set-Content (Join-Path $store storage.vhdx) '' }
        Get-Availability $wsl $store | Should -Be $Expected
    }
    It 'lists it as unavailable on another system than Windows' -Skip:$IsWindows {
        (Get-MxcBackend -All | Where-Object Name -eq wslc).Available | Should -BeFalse
    }
    It 'lists what this machine has (Windows)' -Skip:(-not $IsWindows) {
        $expected = Get-Availability (Join-Path $env:ProgramFiles WSL) (Join-Path ([IO.Path]::GetTempPath()) mxc-wslc-sessions)
        (Get-MxcBackend -All -WarningAction SilentlyContinue | Where-Object Name -eq wslc).Available | Should -Be $expected
    }
    It 'says what it enforces' {
        $backend = Get-MxcBackend -All -WarningAction SilentlyContinue | Where-Object Name -eq wslc
        $backend.FileRules, $backend.NetworkRules | Should -Be $true, $true
        $backend.DenyPaths, $backend.Ingress, $backend.Ui, $backend.DenialCapture | Should -Be $false, $false, $false, $false
    }
}

Describe 'Network rules' {
    It 'reports a refusal for <Name> at <Field>' -ForEach @(
        @{ Name = 'an allow rule with no protocol'; Field = 'network.egress.allow'; Rule = @{ Allow = $true; Cidr = '10.0.0.0/8' } }
        @{ Name = 'a UDP allow rule'; Field = 'network.egress.allow'; Rule = @{ Allow = $true; Cidr = '10.0.0.0/8'; Protocol = 'Udp' } }
        @{ Name = 'an IPv6 allow rule'; Field = 'network.egress.allow'; Rule = @{ Allow = $true; Cidr = 'fd00::/8'; Protocol = 'Tcp' } }
        @{ Name = 'an IPv6 deny rule'; Field = 'network.egress.deny'; Rule = @{ Deny = $true; Cidr = 'fd00::/8' } }
    ) {
        $p = New-Wslc | Add-MxcNetworkRule -Egress @Rule
        @($Service.GetEnforcementGaps($p).Field) | Should -Contain $Field
    }
    It 'reports no gap for IPv4 TCP rules and host loopback, which are enforced' {
        $p = New-Wslc | Add-MxcNetworkRule -Egress -Allow -Cidr 10.0.0.0/8 -Protocol Tcp -Port 443 |
            Add-MxcNetworkRule -Egress -Deny -Cidr 10.1.0.0/16 | Add-MxcNetworkRule -Ingress -Allow -HostLoopback
        @($Service.GetEnforcementGaps($p).Field | Where-Object { $_ -like 'network.*' }) | Should -BeNullOrEmpty
    }
    It 'reports that ingress cannot be opened' {
        $p = New-Wslc | Add-MxcNetworkRule -Ingress -Allow
        @($Service.GetEnforcementGaps($p).Field) | Should -Contain 'network.ingress.default'
    }
}

Describe 'The environment of a container' {
    BeforeAll {
        $platform = [Microsoft.PowerShell.Mxc.MergeMxcPolicyCommand].Assembly.GetType('Microsoft.PowerShell.Mxc.MxcPlatform', $true)
        $filter = $Service.GetType().GetMethods([Reflection.BindingFlags]'NonPublic,Static') |
            Where-Object { $_.Name -eq 'FilterEnvironment' }
        $machine = @{ Path = 'C:\Windows'; TEMP = 'C:\Temp'; SystemRoot = 'C:\Windows'; LOCALAPPDATA = 'C:\Local' }
        function Get-Filtered($Environment) {
            $given = [Collections.Generic.Dictionary[string, string]]::new([StringComparer]::OrdinalIgnoreCase)
            foreach ($k in $Environment.Keys) { $given[$k] = $Environment[$k] }
            $lookup = [Func[string, string]] { param($name) $machine[$name] }
            $filter.Invoke($null, @((New-Wslc), $given, [Enum]::Parse($platform, 'Windows'), $lookup))
        }
    }
    It 'gets none of the variables that say where things are on Windows, and nothing added' {
        $result = Get-Filtered ($machine + @{ GREETING = 'hello' })
        @($result.Keys) | Should -Be @('GREETING')
    }
    It 'gets such a variable when its value is not the host''s own' {
        $result = Get-Filtered @{ Path = '/opt/tool/bin:/usr/bin'; TEMP = 'C:\Temp' }
        @($result.Keys) | Should -Be @('Path')
    }
}

Describe 'A new WSL container policy' {
    It 'asks for no UI restriction, which MXC has no way to apply, and so has no gap' {
        $p = New-Wslc
        $p.UiDisable, $p.Clipboard, $p.UiInjection | Should -Be $false, 'All', $true
        @($Service.GetEnforcementGaps($p).Field | Where-Object { $_ -like 'ui.*' }) | Should -BeNullOrEmpty
    }
    It 'reports the restriction <Field> as a gap when it is asked for' -ForEach @(
        @{ Field = 'ui.disable'; Change = { param($p) $p.UiDisable = $true } }
        @{ Field = 'ui.clipboard'; Change = { param($p) $p.Clipboard = 'None' } }
        @{ Field = 'ui.injection'; Change = { param($p) $p.UiInjection = $false } }
    ) {
        $p = New-Wslc
        & $Change $p
        @($Service.GetEnforcementGaps($p).Field) | Should -Contain $Field
    }
    It 'is not launched with a UI restriction unless that is allowed (Windows)' -Skip:(-not $IsWindows) {
        . "$PSScriptRoot/../../Runtime/tests/CollectAudit.ps1"
        $p = New-Wslc
        $p.UiDisable = $true
        $launcher = [Microsoft.PowerShell.Mxc.MxcServices]::Get[Microsoft.PowerShell.Mxc.IMxcLauncher]()
        Assert-Refused { $launcher.Start([Microsoft.PowerShell.Mxc.MxcLaunchRequest]::new($p, (New-Spec))) } MxcPolicyNotEnforced ui.disable
        $auditRecords.Count | Should -Be 0
    }
    It 'takes a PowerShell image and no grant on this machine''s pwsh with -ForPowerShell' {
        $p = New-MxcPolicy -Containment Wslc -ForPowerShell
        $arm = [Runtime.InteropServices.RuntimeInformation]::OSArchitecture -eq 'Arm64'
        ($p.ExtensionJson['wslc'] | ConvertFrom-Json).image |
            Should -BeExactly ('mcr.microsoft.com/powershell:7.5-azurelinux-3.0' + ($arm ? '-arm64' : ''))
        @($p.ReadOnlyPaths | Where-Object { (Split-Path $_ -Leaf) -ne 'container' }) | Should -BeNullOrEmpty
    }
    It 'picks the image made for a <Machine> machine' -ForEach @(
        @{ Machine = 'X64'; Image = 'mcr.microsoft.com/powershell:7.5-azurelinux-3.0' }
        @{ Machine = 'Arm64'; Image = 'mcr.microsoft.com/powershell:7.5-azurelinux-3.0-arm64' }
    ) {
        $type = [Microsoft.PowerShell.Mxc.NewMxcPolicyCommand]
        $pick = $type.GetMethod('PowerShellImage', [Reflection.BindingFlags]'NonPublic,Static')
        $pick.Invoke($null, @([Runtime.InteropServices.Architecture]$Machine)) | Should -BeExactly $Image
    }
}

Describe 'Set-MxcWslcConfig' {
    BeforeAll {
        function Get-Section($Policy) { $Policy.ExtensionJson['wslc'] | ConvertFrom-Json -AsHashtable }
        $script:tar = Join-Path $root image.tar
        $script:images = Join-Path $root images
    }

    It 'sets every setting, through the MXC file and back' {
        $p = New-Wslc | Set-MxcWslcConfig -Image alpine:3.20 -CpuCount 2 -MemoryMB 512 -Gpu -ImageTarPath $tar -StoragePath $images -PortMapping @{ 8080 = 80 }
        $file = Join-Path $root config.mxc.json
        $p | Export-MxcPolicy $file -Force
        $section = Get-Section (Import-MxcPolicy $file)
        $section.image, $section.cpuCount, $section.memoryMb, $section.gpu | Should -Be 'alpine:3.20', 2, 512, $true
        $section.imageTarPath, $section.storagePath | Should -Be $tar, $images
        $section.portMappings[0].windowsPort, $section.portMappings[0].containerPort | Should -Be 8080, 80
    }
    It 'changes only what is given, in a new policy' {
        $first = New-Wslc | Set-MxcWslcConfig -Image alpine:3.20 -CpuCount 2 -PortMapping @{ 8080 = 80 }
        $second = $first | Set-MxcWslcConfig -MemoryMB 256
        $section = Get-Section $second
        $section.image, $section.cpuCount, $section.memoryMb, @($section.portMappings).Count | Should -Be 'alpine:3.20', 2, 256, 1
        (Get-Section $first).ContainsKey('memoryMb') | Should -BeFalse
        (Get-Section ($second | Set-MxcWslcConfig -PortMapping @{})).ContainsKey('portMappings') | Should -BeFalse
    }
    It 'takes a path relative to the current location' {
        Push-Location $root
        try { (Get-Section (New-Wslc | Set-MxcWslcConfig -StoragePath images)).storagePath | Should -Be $images }
        finally { Pop-Location }
    }
    It 'passes MXC''s validation (Windows)' -Skip:(-not $IsWindows) {
        $p = New-Wslc | Set-MxcWslcConfig -Image alpine:latest -CpuCount 1 -MemoryMB 512 -PortMapping @{ 47831 = 80 }
        $result = Test-MxcPolicy $p -Backend Wslc -WarningAction SilentlyContinue
        $result.IsValid | Should -BeTrue -Because $result.Error
    }
    It 'refuses <Name>' -ForEach @(
        @{ Name = 'no setting'; Id = 'MxcNoRule'; Call = { New-Wslc | Set-MxcWslcConfig } }
        @{ Name = 'another backend''s policy'; Id = 'MxcInvalidPolicy'; Call = { New-MxcPolicy | Set-MxcWslcConfig -Image alpine } }
        @{ Name = 'port 0'; Id = 'MxcInvalidPolicy'; Call = { New-Wslc | Set-MxcWslcConfig -PortMapping @{ 0 = 80 } } }
        @{ Name = 'a port that is no number'; Id = 'MxcInvalidPolicy'; Call = { New-Wslc | Set-MxcWslcConfig -PortMapping @{ 80 = 'web' } } }
        # A literal takes 80 and '80' for the same key; a table built by hand holds both.
        @{ Name = 'one port given twice'; Id = 'MxcInvalidPolicy'; Call = { $two = [hashtable]::new(); $two.Add(80, 80); $two.Add('80', 81); New-Wslc | Set-MxcWslcConfig -PortMapping $two } }
    ) {
        Assert-Refused $Call $Id
    }
}

Describe 'The image store as a folder this shell trusts' {
    It 'is <Protected> with wslc installed: <Wslc>, and the store made: <Made>' -ForEach @(
        @{ Wslc = $false; Made = $false; Protected = 'not protected' }
        @{ Wslc = $false; Made = $true; Protected = 'protected' }
        @{ Wslc = $true; Made = $false; Protected = 'protected' }
        @{ Wslc = $true; Made = $true; Protected = 'protected' }
    ) {
        $wsl = New-Folder (Join-Path $root "trust-wsl-$Wslc-$Made")
        $store = Join-Path $root "trust-store-$Wslc-$Made"
        if ($Wslc) { Set-Content (Join-Path $wsl wslc.exe) '' }
        if ($Made) { $null = New-Folder $store }
        $type = [Microsoft.PowerShell.Mxc.MergeMxcPolicyCommand].Assembly.GetType('Microsoft.PowerShell.Mxc.WslcRules', $true)
        $found = $type.GetMethod('ProtectedStore', [type[]]@([string], [string])).Invoke($null, @([string]$wsl, [string]$store))
        $found | Should -Be ($Protected -eq 'protected' ? $store : $null)
    }
    It 'refuses another backend''s grant over it, before it exists where wslc is installed (Windows)' -Skip:(-not $IsWindows) {
        $temp = New-Folder (Join-Path $root temp)
        $store = Join-Path $temp mxc-wslc-sessions
        $installed = Test-Path (Join-Path $env:ProgramFiles 'WSL/wslc.exe')
        $before = $env:TMP
        $env:TMP = $temp
        try {
            $p = New-MxcPolicy | Add-MxcFileRule -ReadWrite $temp
            if (-not $installed) {
                $Service.FindWritableHostFolder($p).Name | Should -Not -Be 'the WSL container image store'
                $null = New-Folder $store
            }
            $found = $Service.FindWritableHostFolder($p)
            $found.Name, $found.Path | Should -Be 'the WSL container image store', $store
            Test-Path $store | Should -Be (-not $installed)
        }
        finally { $env:TMP = $before }
    }
}

# MXC's daemon keeps the images of its lifecycle containers there, so whoever writes there chooses what sessions run.
Describe 'The image store of sessions as a folder this shell trusts (Windows)' {
    BeforeAll {
        if (-not $IsWindows) { return }
        $script:local = New-Folder (Join-Path $root appdata)
        $script:before = $env:LOCALAPPDATA, $env:TMP
    }
    BeforeEach { if ($IsWindows) { $env:LOCALAPPDATA = $local } }
    AfterEach { if ($IsWindows) { $env:LOCALAPPDATA, $env:TMP = $before } }

    It 'refuses a grant <Where> it, before it exists (Windows)' -Skip:(-not $IsWindows) -ForEach @(
        @{ Where = 'just above'; Grant = 'mxc' }
        @{ Where = 'on'; Grant = 'mxc/wslc-store-slots' }
        @{ Where = 'inside'; Grant = 'mxc/wslc-store-slots/slot-0' }
    ) {
        $store = Join-Path $local mxc wslc-store-slots
        Test-Path $store | Should -BeFalse
        foreach ($p in (New-MxcPolicy), (New-Wslc)) {
            $p = $p | Add-MxcFileRule -ReadWrite (Join-Path $local $Grant)
            $found = $Service.FindWritableHostFolder($p)
            $found.Name, $found.Path | Should -Be 'the WSL session image store', $store
        }
        @((Test-MxcPolicy $p -WarningAction SilentlyContinue).Warnings) -join "`n" | Should -Match 'the WSL session image store'
    }
    It 'leaves alone a read-only grant of it and a grant beside it (Windows)' -Skip:(-not $IsWindows) {
        $p = New-MxcPolicy | Add-MxcFileRule -ReadOnly (Join-Path $local mxc) -ReadWrite (Join-Path $local mxc other)
        $Service.FindWritableHostFolder($p) | Should -BeNullOrEmpty
    }
    It 'is in the temporary folder when LOCALAPPDATA is not set, as MXC has it (Windows)' -Skip:(-not $IsWindows) {
        $temp = New-Folder (Join-Path $root temp-for-sessions)
        $env:TMP = $temp
        $env:LOCALAPPDATA = $null
        $p = New-MxcPolicy | Add-MxcFileRule -ReadWrite (Join-Path $temp mxc)
        $found = $Service.FindWritableHostFolder($p)
        $found.Name, $found.Path | Should -Be 'the WSL session image store', (Join-Path $temp mxc wslc-store-slots)
    }
    It 'is not listed on another system than Windows' -Skip:$IsWindows {
        [Microsoft.PowerShell.Mxc.MxcHostFolders]::All.Name | Should -Not -Contain 'the WSL session image store'
    }
}

Describe 'A request for a WSL container (Windows: the backend exists only there)' {
    BeforeAll {
        if (-not $IsWindows) { return }
        $script:rw = New-Folder (Join-Path $root Work)
        $script:keep = New-Folder (Join-Path $rw Keep)
        Set-Content (Join-Path $keep original.txt) 'original'
        $script:ro = New-Folder (Join-Path $root Read)
        $script:other = New-Folder (Join-Path $root Other)
        # Two more names for Work\Keep and Work, neither under the other.
        $script:aliasKeep = (New-Item -ItemType Junction -Path (Join-Path $root alias-keep) -Target $keep).FullName
        $script:aliasWork = (New-Item -ItemType Junction -Path (Join-Path $root alias-work) -Target $rw).FullName
        function Test-WithMxc([string] $Json) {
            $file = Join-Path $root 'check.json'
            Set-Content $file $Json
            $out = & $env:MXC_EXEC_PATH --config $file --dry-run 2>&1 | Out-String
            [pscustomobject]@{ Code = $LASTEXITCODE; Text = $out }
        }
    }

    It 'has no ui section, adds to the image''s variables, needs none of Windows'', and passes MXC''s validation (Windows)' -Skip:(-not $IsWindows) {
        $p = New-Wslc | Add-MxcFileRule -ReadOnly $ro -ReadWrite $rw
        $json = $Service.ToMxcJson($p, (New-Spec '/bin/true' $rw))
        $request = ConvertTo-Hashtable $json
        $request.Keys | Should -Not -Contain ui
        $request.process.inheritDefaultEnv | Should -BeTrue
        @($request.process.env) | Should -BeNullOrEmpty
        $check = Test-WithMxc $json
        $check.Code | Should -Be 0 -Because $check.Text
    }
    It 'is what MXC refuses with a ui section in it (Windows)' -Skip:(-not $IsWindows) {
        $request = Get-Request (New-Wslc | Add-MxcFileRule -ReadOnly $ro)
        $request.ui = @{ disable = $true; clipboard = 'none'; injection = $false }
        (Test-WithMxc ($request | ConvertTo-Json -Depth 10)).Text | Should -Match 'ui section is not supported'
    }
    It 'warns that a grant on a missing path makes a folder (Windows)' -Skip:(-not $IsWindows) {
        $p = New-Wslc | Add-MxcFileRule -ReadWrite (Join-Path $root nothing)
        $result = Test-MxcPolicy $p -Backend Wslc -WarningAction SilentlyContinue
        @($result.Warnings) -join "`n" | Should -Match 'does not exist: a WSL container makes a folder'
        @($result.Gaps) | Should -BeNullOrEmpty
    }
    It 'refuses a read-only folder spelled unlike a missing read-write grant above it (Windows)' -Skip:(-not $IsWindows) {
        $later = Join-Path $rw Later
        $p = New-Wslc | Add-MxcFileRule -ReadWrite $later -ReadOnly (Join-Path $rw later kept)
        Assert-Refused { $Service.ToMxcJson($p, (New-Spec)) } MxcInvalidPolicy filesystem.readonlyPaths
    }
    It 'sends paths and the working folder with the names on disk, however the policy writes them (Windows)' -Skip:(-not $IsWindows) {
        $p = New-Wslc | Add-MxcFileRule -ReadWrite (Get-OtherCase $rw) -ReadOnly (Get-OtherCase $keep)
        $request = Get-Request $p (New-Spec '/bin/true' ((Get-OtherCase $keep) -replace '\\', '/'))
        $request.filesystem.readwritePaths | Should -BeExactly $rw
        $request.filesystem.readonlyPaths | Should -BeExactly $keep
        $request.process.cwd | Should -BeExactly $keep
    }
    It 'refuses the working folder <Name> (Windows)' -Skip:(-not $IsWindows) -ForEach @(
        @{ Name = 'of a Linux path'; Folder = { '/work' }; Says = 'not a folder on a drive' }
        @{ Name = 'on a share'; Folder = { '\\server\share' }; Says = 'not a folder on a drive' }
        @{ Name = 'written relative'; Folder = { 'Work' }; Says = 'not a folder on a drive' }
        @{ Name = 'that is not there'; Folder = { Join-Path $rw typo }; Says = 'not a folder that exists' }
        @{ Name = 'that no grant covers'; Folder = { $other }; Says = 'not inside a folder the policy grants' }
        @{ Name = 'reached by another name than the grant''s'; Folder = { $aliasWork }; Says = 'not inside a folder the policy grants' }
    ) {
        $p = New-Wslc | Add-MxcFileRule -ReadWrite $rw
        Assert-Refused { $Service.ToMxcJson($p, (New-Spec '/bin/true' (& $Folder))) } MxcInvalidPolicy process.cwd
        { $Service.ToMxcJson($p, (New-Spec '/bin/true' (& $Folder))) } | Should -Throw "*$Says*"
    }
    It 'refuses any working folder when the policy grants nothing (Windows)' -Skip:(-not $IsWindows) {
        Assert-Refused { $Service.ToMxcJson((New-Wslc), (New-Spec '/bin/true' $rw)) } MxcInvalidPolicy process.cwd
    }
    It 'refuses <Name>, as a gap too (Windows)' -Skip:(-not $IsWindows) -ForEach @(
        @{ Name = 'a deny inside a grant'; Field = 'filesystem.deniedPaths'; Rules = { @{ ReadWrite = $rw; Deny = $keep } } }
        @{ Name = 'a deny inside a grant in another case'; Field = 'filesystem.deniedPaths'; Rules = { @{ ReadOnly = $rw; Deny = Get-OtherCase $keep } } }
        @{ Name = 'a deny inside a grant by a junction'; Field = 'filesystem.deniedPaths'; Rules = { @{ ReadWrite = $rw; Deny = $aliasKeep } } }
        @{ Name = 'a read-only folder of a read-write grant named by a junction'; Field = 'filesystem.readonlyPaths'; Rules = { @{ ReadWrite = $rw; ReadOnly = $aliasKeep } } }
        @{ Name = 'a read-only folder of a read-write grant that a junction names'; Field = 'filesystem.readonlyPaths'; Rules = { @{ ReadWrite = $aliasWork; ReadOnly = $keep } } }
        @{ Name = 'a grant on a share'; Field = 'filesystem.readonlyPaths'; Rules = { @{ ReadOnly = '\\server.invalid\share\folder' } } }
        @{ Name = 'a grant through a link to a share'; Field = 'filesystem.readonlyPaths'; Rules = { @{ ReadOnly = Join-Path $root to-share } }; Link = '\\server.invalid\share\folder' }
        @{ Name = 'a grant that lets the image store be written'; Field = 'filesystem.readwritePaths'; Rules = { @{ ReadWrite = [IO.Path]::GetTempPath().TrimEnd('\') } } }
    ) {
        $p = New-Wslc
        $given = & $Rules
        if ($given.ReadWrite) { $p.ReadWritePaths.Add($given.ReadWrite) }
        if ($given.ReadOnly) { $p.ReadOnlyPaths.Add($given.ReadOnly) }
        if ($given.Deny) { $p.DeniedPaths.Add($given.Deny) }
        $check = {
            Assert-Refused { $Service.ToMxcJson($p, (New-Spec)) } MxcInvalidPolicy $Field
            @($Service.GetEnforcementGaps($p).Field) | Should -Contain $Field
        }
        if ($Link) { Invoke-WithPretendLink $given.ReadOnly $Link $check } else { & $check }
    }
    It 'accepts a junction to a folder of a read-write grant when a read-only rule covers that folder by its path (Windows)' -Skip:(-not $IsWindows) {
        $p = New-Wslc | Add-MxcFileRule -ReadWrite $rw -ReadOnly $keep, $aliasKeep
        { $Service.ToMxcJson($p, (New-Spec)) } | Should -Not -Throw
    }
    It 'accepts a deny outside every grant, and a grant inside a denied folder (Windows)' -Skip:(-not $IsWindows) {
        { $Service.ToMxcJson((New-Wslc | Add-MxcFileRule -ReadWrite $rw -Deny $other), (New-Spec)) } | Should -Not -Throw
        { $Service.ToMxcJson((New-Wslc | Add-MxcFileRule -Deny $rw -ReadWrite $keep), (New-Spec)) } | Should -Not -Throw
    }
    It 'refuses a grant that lets <Setting> be written (Windows)' -Skip:(-not $IsWindows) -ForEach @(
        @{ Setting = 'storagePath' }
        @{ Setting = 'imageTarPath' }
    ) {
        $p = New-Wslc | Add-MxcFileRule -ReadWrite $rw
        $p.ExtensionJson['wslc'] = @{ $Setting = Join-Path $rw images } | ConvertTo-Json
        Assert-Refused { $Service.ToMxcJson($p, (New-Spec)) } MxcInvalidPolicy filesystem.readwritePaths
    }
    It 'refuses a relative wslc.storagePath (Windows)' -Skip:(-not $IsWindows) {
        $p = New-Wslc
        $p.ExtensionJson['wslc'] = '{"storagePath":"images"}'
        Assert-Refused { $Service.ToMxcJson($p, (New-Spec)) } MxcInvalidPolicy wslc.storagePath
    }
    It 'is refused on another system than Windows' -Skip:$IsWindows {
        Assert-Refused { $Service.ToMxcJson((New-Wslc), (New-Spec)) } MxcInvalidPolicy containment
    }
}

Describe 'A read-only folder inside a read-write grant, in a real container (Windows with wslc and pulled images)' {
    BeforeAll {
        if (-not ($IsWindows -and (Test-Path (Join-Path $env:ProgramFiles 'WSL/wslc.exe')))) { return }
        . "$PSScriptRoot/../../Runtime/tests/CollectAudit.ps1"
        . "$PSScriptRoot/../../Runtime/tests/WslcStore.ps1"
        Enter-WslcStore
        $script:work = New-Folder (Join-Path $root Held)
        $script:kept = New-Folder (Join-Path $work Keep)
        $script:written = Join-Path $kept original.txt
        function Invoke-Wslc([string] $Json) {
            Set-Content $written 'original'
            $file = Join-Path $root 'run.json'
            Set-Content $file $Json
            & $env:MXC_EXEC_PATH --config $file 2>&1 | Out-String
        }
        # The grant is written in another case than its read-only part, which without respelling mounts them apart.
        $script:policy = New-Wslc | Add-MxcFileRule -ReadWrite $work -ReadOnly (Get-OtherCase $kept)
        $script:command = '/bin/sh -c "ls; echo NET=$(ls /sys/class/net); echo changed > Keep/original.txt; echo new > beside.txt; echo RAN-TO-END"'
    }
    AfterAll { if (Get-Command Exit-WslcStore -ErrorAction Ignore) { Exit-WslcStore } }

    It 'holds, commands are found with the image''s own PATH, and there is no network (Windows with wslc and pulled images)' -Skip:(-not $hasImages) {
        $out = Invoke-Wslc $Service.ToMxcJson($policy, (New-Spec $command $work))
        $out | Should -Match 'RAN-TO-END'
        $out | Should -Match 'Keep'
        $out | Should -Match 'Read-only file system'
        $out | Should -Match 'NET=lo\s'
        Get-Content $written | Should -Be 'original'
        Get-Content (Join-Path $work beside.txt) | Should -Be 'new'
    }
    It 'would not hold if the paths were sent as written (Windows with wslc and pulled images)' -Skip:(-not $hasImages) {
        $request = ConvertTo-Hashtable $Service.ToMxcJson($policy, (New-Spec $command $work))
        $request.filesystem.readonlyPaths = @($policy.ReadOnlyPaths)
        Invoke-Wslc ($request | ConvertTo-Json -Depth 10) | Should -Match 'RAN-TO-END'
        Get-Content $written | Should -Be 'changed' -Because 'if MXC now holds it, the respelling is no longer needed'
    }
}

# No gap is reported for these rules, so they are tried in real containers.
Describe 'Network rules in a real container (Windows with wslc, pulled images and internet)' {
    BeforeAll {
        if (-not ($IsWindows -and (Test-Path (Join-Path $env:ProgramFiles 'WSL/wslc.exe')))) { return }
        . "$PSScriptRoot/../../Runtime/tests/CollectAudit.ps1"
        . "$PSScriptRoot/../../Runtime/tests/WslcStore.ps1"
        Enter-WslcStore
        $script:folder = New-Folder (Join-Path $root Net)
        # Asks both public addresses and this machine's loopback, and says whether a container got through to it.
        function Invoke-Network($Policy) {
            $listener = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, 0)
            $listener.Start()
            try {
                $port = $listener.LocalEndpoint.Port
                $command = "/bin/sh -c 'ask() { echo `"`$1 `$(wget -S -T 8 -qO /dev/null http://`$2 2>&1 | head -n 1)`"; }; " +
                    "ask first 1.1.1.1; ask second 1.0.0.1; wget -T 3 -qO /dev/null http://host.wslc.internal:$port; " +
                    "http_proxy= wget -T 5 -qO /dev/null http://1.1.1.1 || echo NO-WAY-ROUND-THE-PROXY; echo RAN-TO-END'"
                $file = Join-Path $root 'network.json'
                Set-Content $file $Service.ToMxcJson($Policy, (New-Spec $command $folder))
                $out = & $env:MXC_EXEC_PATH --config $file 2>&1 | Out-String
                [pscustomobject]@{ Output = $out; ReachedHost = $listener.Pending() }
            }
            finally { $listener.Stop() }
        }
    }
    AfterAll { if (Get-Command Exit-WslcStore -ErrorAction Ignore) { Exit-WslcStore } }

    It 'allow only the address a TCP rule names, and keep off this machine''s loopback (Windows with wslc, pulled images and internet)' -Skip:(-not $hasInternet) {
        $p = New-Wslc | Add-MxcFileRule -ReadOnly $folder | Add-MxcNetworkRule -Egress -Allow -Cidr 1.1.1.1/32 -Protocol Tcp
        @($Service.GetEnforcementGaps($p)) | Should -BeNullOrEmpty
        $result = Invoke-Network $p
        $result.Output | Should -Match 'RAN-TO-END'
        $result.Output | Should -Match 'first\s+HTTP/1\.1 (200|301)'
        $result.Output | Should -Match 'second\s+HTTP/1\.1 403'
        $result.Output | Should -Match 'NO-WAY-ROUND-THE-PROXY'
        $result.ReachedHost | Should -BeFalse
    }
    It 'block the address a deny rule names, and reach this machine''s loopback when allowed (Windows with wslc, pulled images and internet)' -Skip:(-not $hasInternet) {
        $p = New-Wslc | Add-MxcFileRule -ReadOnly $folder | Add-MxcNetworkRule -Egress -Deny -Cidr 1.1.1.1/32 |
            Add-MxcNetworkRule -Ingress -Allow -HostLoopback
        $p.EgressDefaultAllow = $true
        @($Service.GetEnforcementGaps($p)) | Should -BeNullOrEmpty
        $result = Invoke-Network $p
        $result.Output | Should -Match 'RAN-TO-END'
        $result.Output | Should -Match 'first\s+HTTP/1\.1 403'
        $result.Output | Should -Match 'second\s+HTTP/1\.1 (200|301)'
        $result.Output | Should -Match 'NO-WAY-ROUND-THE-PROXY'
        $result.ReachedHost | Should -BeTrue
    }
}
