#requires -Version 7.4
<# Runs tests for a staged module on Linux, in WSL, as the unprivileged user 'tester'. Files are copied to the
   distro's own disk: /mnt/c is slow and its permissions are not Linux's. #>
param([Parameter(Mandatory)] [string] $Stage, [Parameter(Mandatory)] [string] $Path, [switch] $Perf, [string] $Distro = 'psmcx-test')
$ErrorActionPreference = 'Stop'; $env:WSL_UTF8 = 1
$root = Split-Path $PSScriptRoot
if ((wsl.exe -l -q) -notcontains $Distro) { throw "WSL distro '$Distro' is missing: wsl --install Ubuntu-26.04 --name $Distro --no-launch" }
function ConvertTo-WslPath([string] $p) { $p = [IO.Path]::GetFullPath($p); '/mnt/' + $p.Substring(0, 1).ToLower() + $p.Substring(2).Replace('\', '/') }
wsl.exe -d $Distro -u root -e bash (ConvertTo-WslPath "$PSScriptRoot/Initialize-LinuxTest.sh")
if ($LASTEXITCODE) { throw 'Linux test setup failed' }
$run = "/home/tester/run/$([guid]::NewGuid().ToString('n').Substring(0, 8))"
$src = ConvertTo-WslPath $root
$rel = @($Path -split ';' | ForEach-Object { [IO.Path]::GetRelativePath($root, $_).Replace('\', '/') })
$script = @'
set -e
run=$1 src=$2 stage=$3 tests=$4 perf=$5
mkdir -p "$run/repo" "$run/module"; trap 'rm -rf "$run"' EXIT
cp -r "$stage" "$run/module/Microsoft.PowerShell.Mxc"
cd "$src"; tar cf - --exclude=obj --exclude=bin tools tests src/*/tests | tar xf - -C "$run/repo"
cd "$run/repo"; pwsh=/home/tester/tools/pwsh-7.7.1/pwsh
export POWERSHELL_TELEMETRY_OPTOUT=1 RUN="$run" TESTS="$tests" PERF="$perf"
$pwsh -NoProfile -Command '
  $t = ./tools/Get-Prerequisites.ps1 -ToolsPath /home/tester/tools
  ./tools/Invoke-Tests.ps1 -ModulePath "$env:RUN/module/Microsoft.PowerShell.Mxc/Microsoft.PowerShell.Mxc.psd1" -MxcExec $t.MxcExec -Pester $t.Pester -MinimumPwsh $t.MinimumPwsh -Path $env:TESTS -Perf:($env:PERF -eq "perf")
  exit $LASTEXITCODE'
'@ -replace "`r"
# The script goes through a file: quoting it on a wsl.exe command line is fragile.
$file = Join-Path ([IO.Path]::GetTempPath()) "psmcx-$([guid]::NewGuid().ToString('n')).sh"
[IO.File]::WriteAllText($file, $script)
try { wsl.exe -d $Distro -u tester -e bash (ConvertTo-WslPath $file) $run $src (ConvertTo-WslPath $Stage) ($rel -join ';') ($Perf ? 'perf' : 'normal'); $code = $LASTEXITCODE }
finally { Remove-Item $file }
exit $code
