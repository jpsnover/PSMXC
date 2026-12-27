# What the statements of the specification need to be seen from inside a container (Statements.Tests.ps1).
$script:calls = 0
function Get-Preferences { [ordered]@{ Error = "$ErrorActionPreference"; Warning = "$WarningPreference"; Verbose = "$VerbosePreference"; Debug = "$DebugPreference"; Information = "$InformationPreference"; Progress = "$ProgressPreference"; WhatIf = "$WhatIfPreference"; Confirm = "$ConfirmPreference" } }
function Get-Encoding { [Console]::OutputEncoding.WebName }
function Get-Variables([string[]] $Name) { foreach ($n in $Name) { "$n=$([Environment]::GetEnvironmentVariable($n))" } }
function Connect-Port([int] $Port) { $c = [Net.Sockets.TcpClient]::new(); try { $c.Connect('127.0.0.1', $Port); 'connected' } catch { 'not connected' } finally { $c.Dispose() } }
function Get-Launch { [Environment]::GetCommandLineArgs() }
function Use-Text { [CmdletBinding()] param([Parameter(ValueFromPipeline)] $InputObject, $Text) process { "$InputObject$Text" } }
# Five objects, one inside another. The type decides how many of them arrive as objects.
function Get-Nested([string] $Type) { $o = 'innermost'; foreach ($n in 5..1) { $o = [pscustomobject]@{ Level = $n; Next = $o } }; $o.PSObject.TypeNames.Insert(0, $Type); $o }
function Add-Call { [CmdletBinding()] param([Parameter(ValueFromPipeline)] $InputObject) process { $script:calls++; $InputObject } }
function Get-Calls { $script:calls }
function Get-Memory { [GC]::Collect(); [GC]::WaitForPendingFinalizers(); [GC]::GetTotalMemory($true) }
Update-TypeData -TypeName Statements.Deep -SerializationDepth 4 -Force
Update-TypeData -TypeName Statements.Flat -SerializationDepth 1 -Force
