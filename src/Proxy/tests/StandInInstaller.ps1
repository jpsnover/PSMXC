# Dot-sourced by the Install-PSResource tests: a module that takes the place of Microsoft.PowerShell.PSResourceGet, because
# the real one installs into the user's own folders, which can't be redirected on Windows. It "installs" by copying from
# $StandInSource to $StandInTarget, and has the parameters that matter here.
param([string] $Folder, [string] $Source, [string] $Target)
$name = 'Microsoft.PowerShell.PSResourceGet'
$d = (New-Item -ItemType Directory (Join-Path $Folder $name) -Force).FullName
if (-not (Test-Path "$d/$name.dll")) {
    Add-Type -OutputAssembly "$d/$name.dll" -IgnoreWarnings -WarningAction Ignore @'
using System; using System.IO; using System.Management.Automation;
namespace StandIn {
    public class Resource { public string Name { get; set; } public Version Version { get; set; } public string Type { get; set; } public string InstalledLocation { get; set; } }
    [Cmdlet("Find", "PSResource")] public class Find : PSCmdlet {
        [Parameter(Position = 0)] public string[] Name { get; set; }
        protected override void ProcessRecord() { foreach (var n in Name) WriteObject(new Resource { Name = n, Type = "Module" }); }
    }
    [Cmdlet("Install", "PSResource", DefaultParameterSetName = "NameParameterSet", SupportsShouldProcess = true)] public class Install : PSCmdlet {
        [Parameter(Mandatory = true, Position = 0, ValueFromPipeline = true, ValueFromPipelineByPropertyName = true, ParameterSetName = "NameParameterSet")] [ValidateNotNullOrEmpty] public string[] Name { get; set; }
        [Parameter(Mandatory = true, Position = 0, ValueFromPipeline = true, ParameterSetName = "InputObjectParameterSet")] [Alias("ParentResource")] public Resource[] InputObject { get; set; }
        [Parameter(ParameterSetName = "NameParameterSet", ValueFromPipelineByPropertyName = true)] public string Version { get; set; }
        [Parameter] public SwitchParameter PassThru { get; set; }
        [Parameter] public SwitchParameter Reinstall { get; set; }
        void One(string name) {
            string source = Path.Combine(Environment.GetEnvironmentVariable("StandInSource"), name), target = Environment.GetEnvironmentVariable("StandInTarget"), to = Path.Combine(target, name, "1.0.0");
            WriteVerbose("the original installs " + name + " " + Version);
            if (!Directory.Exists(source)) { WriteError(new ErrorRecord(new Exception("Package " + name + " was not found"), "InstallPackageFailure", ErrorCategory.InvalidOperation, name)); return; }
            if (Directory.Exists(to) && !Reinstall) { WriteWarning(name + " is already installed"); return; }
            if (!ShouldProcess(name)) return;
            Directory.CreateDirectory(to);
            foreach (var f in Directory.GetFiles(source)) File.Copy(f, Path.Combine(to, Path.GetFileName(f)), true);
            var needs = Path.Combine(source, "needs.txt"); if (File.Exists(needs)) One(File.ReadAllText(needs).Trim());
            if (PassThru) WriteObject(new Resource { Name = name, Version = new Version(1, 0, 0), Type = "Module", InstalledLocation = target });
        }
        protected override void ProcessRecord() { if (Name != null) foreach (var n in Name) One(n); if (InputObject != null) foreach (var o in InputObject) One(o.Name); }
    }
}
'@
    Set-Content "$d/$name.psd1" "@{ RootModule = '$name.dll'; ModuleVersion = '9.9'; CmdletsToExport = 'Install-PSResource', 'Find-PSResource' }"
}
$env:StandInSource = $Source; $env:StandInTarget = $Target
$env:PSModulePath = $Folder, $Target, $env:PSModulePath -join [IO.Path]::PathSeparator
