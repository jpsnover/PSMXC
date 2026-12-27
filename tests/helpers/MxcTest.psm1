# Shared helpers for the suite. Every noun starts with MxcTest, so nothing here can shadow a cmdlet under test.
#   Import-Module "$PSScriptRoot/helpers/MxcTest.psm1"
$ErrorActionPreference = 'Stop'
$script:Fixtures = Join-Path (Split-Path $PSScriptRoot) fixtures

function Get-MxcTestPlatform {
    <# What this OS's default backend is and can do (docs/design.md, Platforms). #>
    [pscustomobject]@{
        Containment    = $IsWindows ? 'processcontainer' : $IsMacOS ? 'seatbelt' : 'bubblewrap'
        DenialCapture  = $IsWindows
        EnforcesUi     = -not $IsLinux
        IngressAllow   = $IsWindows
        PathComparison = $IsLinux ? [StringComparison]::Ordinal : [StringComparison]::OrdinalIgnoreCase
    }
}

function Install-MxcTestFixture {
    <#
    Copies fixture modules to a folder and returns their manifest paths. Sources are compiled and tokens replaced in
    the copy; the originals are never changed.
      -Mxc     Text of a hashtable for PrivateData.PSData.Mxc (Widgets only), as in spec example 5.
      -Canary  File that Hostile's payloads write. Required for Hostile.
    #>
    [CmdletBinding()] param(
        [Parameter(Mandatory, Position = 0)] [ValidateSet('Widgets', 'WidgetTools', 'CoolTools', 'BinaryWidgets', 'Hostile')] [string[]] $Name,
        [Parameter(Mandatory)] [string] $Destination,
        [string] $Mxc, [string] $Canary,
        [switch] $AddToModulePath
    )
    $null = New-Item -ItemType Directory $Destination -Force
    $Destination = (Resolve-Path -LiteralPath $Destination).ProviderPath
    foreach ($n in $Name) {
        Copy-Item -LiteralPath (Join-Path $script:Fixtures $n) -Destination $Destination -Recurse -Force
        $dir = Join-Path $Destination $n
        if ($n -eq 'Hostile') {
            if (-not $Canary) { throw 'Hostile needs -Canary.' }
            foreach ($f in Get-ChildItem -LiteralPath $dir -File) {
                $new = $f.Extension -eq '.ps1xml' ? [Security.SecurityElement]::Escape($Canary.Replace("'", "''")) : $Canary.Replace("'", "''")
                [IO.File]::WriteAllText($f.FullName, [IO.File]::ReadAllText($f.FullName).Replace('@@CANARY@@', $new))
            }
        }
        if ($n -eq 'Widgets' -and $Mxc) {
            $psd1 = Join-Path $dir Widgets.psd1
            [IO.File]::WriteAllText($psd1, [IO.File]::ReadAllText($psd1).Replace('# @@PSDATA@@', "Mxc = $Mxc"))
        }
        $source = Join-Path $dir "$n.cs"
        if (Test-Path -LiteralPath $source) {
            # In a child process: Add-Type would load the assembly here and lock the file.
            $dll = Join-Path $dir "$n.dll"
            Invoke-MxcTestPwsh { param($s, $d) Add-Type -Path $s -OutputAssembly $d -OutputType Library } -ArgumentList $source, $dll
            if (-not (Test-Path -LiteralPath $dll)) { throw "Could not compile $source" }
            Remove-Item -LiteralPath $source
        }
        Join-Path $dir "$n.psd1"
    }
    if ($AddToModulePath) { $env:PSModulePath = $Destination + [IO.Path]::PathSeparator + $env:PSModulePath }
}

# Text that sets $global:HostileRan if a generator pastes it into a script. It has no path characters, so it fits in names.
$script:Inject = 'Set-Variable HostileRan 1 -Scope Global'

function Get-MxcTestVector {
    <#
    Hostile metadata, one vector per place a container-supplied string reaches the generated proxy.
      Expect Refused  the string is not an identifier: generation must fail.
             Inert    the string may be legitimate data: generation may fail or escape it, but it must never run.
    #>
    $q = "x'; $script:Inject; '"
    # PowerShell also ends a single-quoted string at a typographic quote.
    $curly = "x$([char]0x2019); $script:Inject; $([char]0x2019)"
    $body = { param($name, $param) "`${function:$name} = { [CmdletBinding()] param($param) 'ran' }" }
    $s = { param($text) "'" + ($text -replace "(['\u2018-\u201b])", '$1$1') + "'" }
    $v = { param($n, $e, $text, $code) @{ Name = $n; Expect = $e; Text = $text; Code = $code } }
    & $v CommandQuote      Refused $q            (& $body "Get-$q" '')
    & $v CommandCurlyQuote Refused $curly        (& $body "Get-$curly" '')
    & $v CommandNewline    Refused "x`n$script:Inject`n" (& $body "Get-x`n$script:Inject`n" '')
    & $v CommandBrace      Refused "x { }; $script:Inject; function y" (& $body "Get-x { `}; $script:Inject; function y".Replace('{', '`{').Replace('}', '`}') '')
    $name = "x); $script:Inject; `$(1"
    & $v ParameterName     Refused $name         (& $body 'Get-Vector' "`${$name}")
    & $v ParameterAlias    Refused $q            (& $body 'Get-Vector' "[Alias($(& $s $q))] `$X")
    & $v CommandAlias      Refused $q            ((& $body 'Get-Vector' '') + "`nSet-Alias -Name $(& $s $q) -Value Get-Vector")
    & $v ParameterSet      Inert   $q            (& $body 'Get-Vector' "[Parameter(ParameterSetName = $(& $s $q))] `$X")
    & $v ValidateSet       Inert   $q            (& $body 'Get-Vector' "[ValidateSet($(& $s $q), 'b')] [string] `$X")
    & $v ValidateSetCurly  Inert   $curly        (& $body 'Get-Vector' "[ValidateSet($(& $s $curly), 'b')] [string] `$X")
    & $v OutputType        Inert   $q            "`${function:Get-Vector} = { [CmdletBinding()] [OutputType($(& $s $q))] param() 'ran' }"
}

function New-MxcTestVectorModule {
    <# Writes the module "Vector" for one vector and returns its manifest path. #>
    [CmdletBinding()] param([Parameter(Mandatory)] $Vector, [Parameter(Mandatory)] [string] $Destination)
    $dir = (New-Item -ItemType Directory (Join-Path $Destination Vector) -Force).FullName
    [IO.File]::WriteAllText("$dir/Vector.psm1", "$($Vector.Code)`nExport-ModuleMember -Function * -Alias *`n")
    New-ModuleManifest -Path "$dir/Vector.psd1" -RootModule Vector.psm1 -ModuleVersion 1.0.0 -FunctionsToExport * -AliasesToExport * -CmdletsToExport @()
    Join-Path $dir Vector.psd1
}

function Invoke-MxcTestPwsh {
    <# Runs a script block in a fresh, uncontained pwsh, with a time limit. Values come back as remoting returns them. #>
    [CmdletBinding()] param([Parameter(Mandatory, Position = 0)] [scriptblock] $ScriptBlock, [object[]] $ArgumentList, [int] $TimeoutSeconds = 60)
    $job = Start-Job -ScriptBlock $ScriptBlock -ArgumentList $ArgumentList
    try {
        if (-not (Wait-Job $job -Timeout $TimeoutSeconds)) { throw "The child pwsh did not finish in $TimeoutSeconds s." }
        Receive-Job $job
    }
    finally { Remove-Job $job -Force }
}

function Invoke-MxcTestRaw {
    <#
    Runs script text in a contained pwsh through the MXC executor itself, without the module under test: the independent
    yardstick for what containment does. Returns ExitCode and Text. -Work is the container's writable folder and cwd.
    #>
    [CmdletBinding()] param(
        [Parameter(Mandatory, Position = 0)] [string] $Script, [Parameter(Mandatory)] [string] $Work,
        [string[]] $ReadOnly = @(), [hashtable] $Environment = @{}, [int] $TimeoutSeconds = 60
    )
    $id = [guid]::NewGuid().ToString('n'); $file = Join-Path $Work "$id.ps1"; $config = Join-Path $Work "$id.json"
    $block = $IsWindows ? @{ SYSTEMROOT = $env:SystemRoot; LOCALAPPDATA = $env:LOCALAPPDATA; TEMP = $Work; TMP = $Work } :
                          @{ PATH = '/usr/bin:/bin'; HOME = $Work; TMPDIR = $Work }
    foreach ($k in $Environment.Keys) { $block[$k] = $Environment[$k] }
    $exe = Join-Path $PSHOME ($IsWindows ? 'pwsh.exe' : 'pwsh')
    $request = @{
        version = '1.0.0'; containment = (Get-MxcTestPlatform).Containment
        process = @{
            commandLine = "`"$exe`" -NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$file`""; cwd = $Work
            timeout = $TimeoutSeconds * 1000; env = @($block.GetEnumerator() | ForEach-Object { "$($_.Key)=$($_.Value)" })
        }
        filesystem = @{ readonlyPaths = @($PSHOME) + $ReadOnly; readwritePaths = @($Work) }
    }
    if ((Get-MxcTestPlatform).EnforcesUi) { $request.ui = @{ disable = $false } }
    try {
        [IO.File]::WriteAllText($file, $Script)
        [IO.File]::WriteAllText($config, ($request | ConvertTo-Json -Depth 6))
        $text = & $env:MXC_EXEC_PATH --config $config 2>&1 | Out-String
        [pscustomobject]@{ ExitCode = $LASTEXITCODE; Text = $text }
    }
    finally { Remove-Item -LiteralPath $file, $config -ErrorAction Ignore }
}

function New-MxcTestTree {
    <#
    Folders to write generated file rules about: every folder of a small tree, each holding f.txt, and with -Link some
    links between them (junctions on Windows, which need no privilege). On Linux one link's target climbs with '..' from
    another link. Returns Folders, Links, and Below: folders spelled through a link. All are full paths.
    #>
    [CmdletBinding()] param([Parameter(Mandatory)] [string] $Path, [switch] $Link)
    $null = New-Item -ItemType Directory $Path -Force
    $Path = (Resolve-Path -LiteralPath $Path).ProviderPath
    $folders = foreach ($a in 'a', 'b') { $a; foreach ($c in 'c', 'd') { Join-Path $a $c; foreach ($e in 'e', 'f') { [IO.Path]::Combine($a, $c, $e) } } }
    $folders = @($folders | ForEach-Object { $d = (New-Item -ItemType Directory (Join-Path $Path $_)).FullName; [IO.File]::WriteAllText((Join-Path $d f.txt), "DATA`n"); $d })
    $links = @(if ($Link) {
        foreach ($l in @('a/toB', 'b/c'), @('a/c/toD', 'a/d'), @('b/toE', 'a/c/e'), @('b/d/toC', 'a/c')) {
            (New-Item -ItemType ($IsWindows ? 'Junction' : 'SymbolicLink') -Path (Join-Path $Path $l[0]) -Value (Join-Path $Path $l[1])).FullName
        }
        # The kernel takes this to b/c; read as text it would be a/c.
        if (-not $IsWindows) { $odd = Join-Path $Path a/c/odd; & ln -s ../toB/../c $odd; $odd }
    })
    $below = @($links | ForEach-Object { Join-Path $_ e; Join-Path $_ f }) + @(if ($Link) { [IO.Path]::Combine($Path, 'b', 'd', 'toC', 'toD', 'e') })
    [pscustomobject]@{ Root = $Path; Folders = $folders; Links = $links; Below = @($below | Where-Object { Test-Path -LiteralPath $_ }) }
}

function Get-MxcTestAccess {
    <#
    What a real container can do under a policy: for each folder (holding f.txt) whether it can read that file and create
    one beside it. The request is what the module writes; the launch is the MXC executor itself. Reads are judged by the
    text that comes out and writes by the host's own disk, never by what the container reports.
    -Work is a folder the policy grants read-write.
    #>
    [CmdletBinding()] param([Parameter(Mandatory)] $Policy, [Parameter(Mandatory)] [string[]] $Folder, [Parameter(Mandatory)] [string] $Work, [int] $TimeoutSeconds = 60)
    $service = [Microsoft.PowerShell.Mxc.MxcServices]::Get[Microsoft.PowerShell.Mxc.IMxcPolicyService]()
    $id = [guid]::NewGuid().ToString('n').Substring(0, 12)
    $script = Join-Path $Work ($IsWindows ? "$id.cmd" : "$id.sh"); $config = Join-Path $Work "$id.json"
    $lines = @(if ($IsWindows) { '@echo off' }; 'echo STARTED'
        for ($i = 0; $i -lt $Folder.Count; $i++) {
            $f = $Folder[$i]
            if ($IsWindows) { "set ""x=""&set /p x=<""$f\f.txt"" 2>nul&call echo $i=%%x%%"; "(echo x>""$f\$id-$i.txt"") 2>nul" }
            else { "x=`$(cat '$f/f.txt' 2>/dev/null) && echo ""$i=`$x"""; "(echo x > '$f/$id-$i.txt') 2>/dev/null" }
        }
        'echo FINISHED')
    [IO.File]::WriteAllText($script, ($lines -join ($IsWindows ? "`r`n" : "`n")) + "`n")
    $block = [Collections.Generic.Dictionary[string, string]]::new()
    $names = $IsWindows ? @('SYSTEMROOT', 'LOCALAPPDATA', 'PATH', 'COMSPEC') : @('PATH', 'HOME')
    foreach ($n in $names) { $block[$n] = [Environment]::GetEnvironmentVariable($n) }
    $command = $IsWindows ? "$env:SystemRoot\System32\cmd.exe /d /c ""$script""" : "/bin/sh '$script'"
    $spec = [Microsoft.PowerShell.Mxc.MxcProcessSpec]::new($command, $Work, $block, $TimeoutSeconds * 1000)
    try {
        [IO.File]::WriteAllText($config, $service.ToMxcJson($Policy, $spec))
        $text = & $env:MXC_EXEC_PATH --config $config 2>&1 | Out-String
        if ($text -notmatch 'STARTED' -or $text -notmatch 'FINISHED') { throw "The container did not run: $text" }
        for ($i = 0; $i -lt $Folder.Count; $i++) {
            $made = Join-Path $Folder[$i] "$id-$i.txt"
            [pscustomobject]@{ Folder = $Folder[$i]; Read = $text -match "(?m)^$i=DATA"; Write = Test-Path -LiteralPath $made }
        }
    }
    finally {
        Remove-Item -LiteralPath $script, $config -ErrorAction Ignore
        foreach ($f in $Folder) { Get-ChildItem -LiteralPath $f -Filter "$id-*.txt" -ErrorAction Ignore | Remove-Item -ErrorAction Ignore }
    }
}

function Start-MxcTestListener {
    <# A TCP listener on a free loopback port. .Pending() tells whether anyone connected; call .Stop() when done. #>
    $l = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, 0); $l.Start()
    $l | Add-Member -NotePropertyName Port -NotePropertyValue $l.LocalEndpoint.Port -PassThru
}

function Get-MxcTestProcess {
    <#
    Descendants of a process or, with -Marker, the processes whose command line contains it (use a unique test path). Other
    agents run containers on this machine, so a leak check must never look at all processes by name.
    #>
    [CmdletBinding()] param([int] $Id = $PID, [string] $Marker)
    $all = if ($IsWindows) {
        Get-CimInstance Win32_Process -Property ProcessId, ParentProcessId, CommandLine, CreationDate |
            ForEach-Object { [pscustomobject]@{ Id = [int]$_.ProcessId; ParentId = [int]$_.ParentProcessId; CommandLine = $_.CommandLine; Started = $_.CreationDate } }
    }
    else {
        ps -eo pid=,ppid=,args= | ForEach-Object {
            if ($_ -match '^\s*(\d+)\s+(\d+)\s+(.*)$') { [pscustomobject]@{ Id = [int]$Matches[1]; ParentId = [int]$Matches[2]; CommandLine = $Matches[3]; Started = $null } }
        }
    }
    if ($Marker) { return $all | Where-Object { $_.Id -ne $PID -and $_.CommandLine -and $_.CommandLine.Contains($Marker) } }
    $root = $all | Where-Object Id -EQ $Id
    $found = @{}; $queue = [Collections.Generic.Queue[object]]::new(); if ($root) { $queue.Enqueue($root) }
    while ($queue.Count) {
        $p = $queue.Dequeue()
        foreach ($c in $all | Where-Object ParentId -EQ $p.Id) {
            # Windows reuses ids: a child is never older than its parent.
            if ($c.Id -eq $Id -or $found.ContainsKey($c.Id) -or ($p.Started -and $c.Started -lt $p.Started)) { continue }
            $found[$c.Id] = $c; $queue.Enqueue($c)
        }
    }
    # The tool that lists processes, a console host and a zombie are children too, but not leaks.
    $found.Values | Where-Object { $_.CommandLine -notlike 'ps -eo pid=*' -and $_.CommandLine -notmatch 'conhost\.exe|<defunct>' }
}

function Wait-MxcTestUntil {
    <# Polls until the condition is true. Returns whether it became true; assert on that. #>
    [CmdletBinding()] param([Parameter(Mandatory, Position = 0)] [scriptblock] $Condition, [double] $TimeoutSeconds = 10)
    $sw = [Diagnostics.Stopwatch]::StartNew()
    do { if (& $Condition) { return $true }; Start-Sleep -Milliseconds 50 } while ($sw.Elapsed.TotalSeconds -lt $TimeoutSeconds)
    [bool](& $Condition)
}

function Get-MxcTestCapture {
    <#
    Everything a command shows its caller, as comparable data: output, formatted text, each stream, the terminating
    error and $LASTEXITCODE. Run the same script in-process and contained, then use Compare-MxcTestCapture.
    Progress cannot be redirected and is not captured.
    #>
    [CmdletBinding()] param([Parameter(Mandatory, Position = 0)] [scriptblock] $ScriptBlock)
    $errorText = { param($e) [ordered]@{ Id = $e.FullyQualifiedErrorId; Category = "$($e.CategoryInfo.Category)"; Target = "$($e.TargetObject)"; Message = $e.Exception.Message } }
    $c = [ordered]@{ Output = @(); Text = ''; Error = @(); Warning = @(); Verbose = @(); Debug = @(); Information = @(); Thrown = $null; LastExitCode = $null }
    $global:LASTEXITCODE = $null
    $records = [Collections.Generic.List[object]]::new()
    $ErrorActionPreference = 'Continue'
    try { & $ScriptBlock *>&1 | ForEach-Object { $records.Add($_) } } catch { $c.Thrown = & $errorText $_ }
    $c.LastExitCode = $global:LASTEXITCODE
    $output = [Collections.Generic.List[object]]::new()
    foreach ($r in $records) {
        switch ($r) {
            { $_ -is [Management.Automation.ErrorRecord] } { $c.Error += & $errorText $r; break }
            { $_ -is [Management.Automation.WarningRecord] } { $c.Warning += $r.Message; break }
            { $_ -is [Management.Automation.VerboseRecord] } { $c.Verbose += $r.Message; break }
            { $_ -is [Management.Automation.DebugRecord] } { $c.Debug += $r.Message; break }
            { $_ -is [Management.Automation.InformationRecord] } { $c.Information += "$($r.MessageData) [$($r.Tags -join ',')]"; break }
            default { $output.Add($r) }
        }
    }
    $c.Output = @(foreach ($o in $output) {
        $names = @($o.PSObject.TypeNames | ForEach-Object { $_ -replace '^Deserialized\.' })
        [ordered]@{
            Type = $names[0]; String = "$o"
            # Properties that remoting adds are the point of comparison elsewhere, not here.
            Properties = @($o.PSObject.Properties | Where-Object { $_.Name -notin 'PSComputerName', 'RunspaceId', 'PSShowComputerName' } |
                Sort-Object Name | ForEach-Object { "$($_.Name)=$($_.Value -join ',')" })
        }
    })
    $rendering = $PSStyle.OutputRendering; $PSStyle.OutputRendering = 'PlainText'
    try { $c.Text = ($output | Out-String -Width 120) -replace "`r" } finally { $PSStyle.OutputRendering = $rendering }
    [pscustomobject]$c
}

function Compare-MxcTestCapture {
    <# Emits one line per member that differs, and nothing when the captures are the same. #>
    [CmdletBinding()] param([Parameter(Mandatory)] $Expected, [Parameter(Mandatory)] $Actual, [string[]] $Ignore = @())
    foreach ($n in $Expected.PSObject.Properties.Name | Where-Object { $_ -notin $Ignore }) {
        $e = ConvertTo-Json $Expected.$n -Depth 6 -Compress; $a = ConvertTo-Json $Actual.$n -Depth 6 -Compress
        if ($e -cne $a) { "${n}: expected $e but got $a" }
    }
}

function Measure-MxcTestSample {
    <# Times a script block many times and returns milliseconds: median, 95th percentile, min, max and every sample. #>
    [CmdletBinding()] param([Parameter(Mandatory, Position = 0)] [scriptblock] $ScriptBlock, [int] $Count = 30, [int] $Warmup = 3)
    for ($i = 0; $i -lt $Warmup; $i++) { $null = & $ScriptBlock }
    $all = for ($i = 0; $i -lt $Count; $i++) { $t = [Diagnostics.Stopwatch]::GetTimestamp(); $null = & $ScriptBlock; [Diagnostics.Stopwatch]::GetElapsedTime($t).TotalMilliseconds }
    $s = @($all | Sort-Object)
    $at = { param($p) $x = $p * ($s.Count - 1); $lo = [int][Math]::Floor($x); $hi = [int][Math]::Ceiling($x); $s[$lo] + ($s[$hi] - $s[$lo]) * ($x - $lo) }
    [pscustomobject]@{ Count = $s.Count; Median = & $at 0.5; P95 = & $at 0.95; Min = $s[0]; Max = $s[-1]; Samples = @($all) }
}

Export-ModuleMember -Function *-MxcTest*
