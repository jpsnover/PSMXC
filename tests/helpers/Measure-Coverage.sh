#!/bin/bash
# Line coverage of one component, measured in WSL with coverlet (Smart App Control blocks dotnet-coverage on Windows).
# Usage: Measure-Coverage.sh <staged module folder> <component> <test paths, ;-separated, relative to the repo> <output name> [lines to show]
# Needs network the first time: it fetches the .NET 8 runtime and coverlet into /home/tester/cov, where results are written too.
set -e
c=/home/tester/cov; mkdir -p $c; cd $c
root=/mnt/c/Users/jsnov/repos/PSMCX; pw=/home/tester/tools/pwsh-7.7.1/pwsh
export DOTNET_CLI_TELEMETRY_OPTOUT=1 POWERSHELL_TELEMETRY_OPTOUT=1 DOTNET_ROOT=$c/dotnet
[ -x dotnet/dotnet ] || { curl -fsSL https://dot.net/v1/dotnet-install.sh -o di.sh; bash di.sh --channel 8.0 --runtime dotnet --install-dir $c/dotnet >/dev/null; }
[ -d coverlet ] || { curl -fsSL https://api.nuget.org/v3-flatcontainer/coverlet.console/6.0.4/coverlet.console.6.0.4.nupkg -o c.zip; mkdir coverlet; (cd coverlet; unzip -q ../c.zip); }
rm -rf run; mkdir -p run/repo run/module; cp -r $1 run/module/Microsoft.PowerShell.Mxc
(cd $root; tar cf - --exclude=obj --exclude=bin tools tests src/*/tests) | tar xf - -C run/repo
cd run/repo; m=$c/run/module/Microsoft.PowerShell.Mxc
dll=$(find $c/coverlet -name coverlet.console.dll | head -1)
$c/dotnet/dotnet $dll $m/Microsoft.PowerShell.Mxc.$2.dll --include-test-assembly --include "[Microsoft.PowerShell.Mxc.$2]*" --exclude-assemblies-without-sources None --target $pw --targetargs "-NoProfile -File tools/Invoke-Tests.ps1 -ModulePath $m/Microsoft.PowerShell.Mxc.psd1 -MxcExec $(ls /home/tester/tools/mxc-1.3.0/bin/*/lxc-exec | grep -E 'arm64|aarch64') -Pester /home/tester/tools/modules/Pester/5.7.1/Pester.psd1 -Path $3" -f json -f cobertura -o $c/$4 2>&1 | tail -${5:-40}
