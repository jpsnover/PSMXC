using System.Collections;
using System.Management.Automation;
using System.Management.Automation.Language;
using System.Management.Automation.Runspaces;
using System.Text.Json.Nodes;
using Microsoft.PowerShell.Mxc.Wire;

namespace Microsoft.PowerShell.Mxc.Container;

// The modules of the session, the commands the host may name, and values that need rebuilding.
internal sealed partial class Server
{
    private sealed class Declared
    {
        internal required string Path;
        internal PSModuleInfo? Module;
        internal ErrorRecord? Failure;
        internal JsonArray Members = new();
        internal string Name => Module?.Name ?? System.IO.Path.GetFileNameWithoutExtension(Path);
    }

    private readonly List<Declared> _modules = new();
    private static readonly StringComparison s_paths = OperatingSystem.IsLinux() ? StringComparison.Ordinal : StringComparison.OrdinalIgnoreCase;

    private void DeclareModules(Message m)
    {
        var paths = m.Items("paths").Select(static p => (string)p!).ToArray();
        foreach (var gone in _modules.Where(d => !paths.Any(p => p.Equals(d.Path, s_paths))).ToArray())
        {
            _modules.Remove(gone);
            if (gone.Module is not null) RunCommand("Remove-Module", ("ModuleInfo", gone.Module), ("Force", true), ("WhatIf", false), ("Confirm", false));
        }
        foreach (var path in paths)
        {
            // Declared again after a failure means try again.
            if (_modules.Find(d => path.Equals(d.Path, s_paths)) is { } known) known.Failure = null;
            else _modules.Add(new Declared { Path = path });
        }
        foreach (var d in _modules) d.Members = new();
        foreach (var item in m.Items("computed").OfType<JsonObject>())
            if (_modules.Find(d => d.Path.Equals((string?)item["m"], s_paths)) is { } owner) owner.Members.Add(item.DeepClone());
        CompileComputedMembers();
    }

    /// <summary>
    /// Imports what was declared since the last command. A module that fails to load fails only the commands that name it.
    /// </summary>
    private void ImportModules(Operation o)
    {
        var found = false;
        foreach (var d in _modules)
        {
            if (d.Module is not null || d.Failure is not null) continue;
            found = true;
            try
            {
                // By command, in the open runspace, so that its LanguageMode holds from the module's first line.
                d.Module = RunCommand("Import-Module", ("Name", d.Path), ("Global", true), ("PassThru", true), ("DisableNameChecking", true), ("ErrorAction", ActionPreference.Stop))
                    .Select(static r => r?.BaseObject).OfType<PSModuleInfo>().LastOrDefault()
                    ?? throw new InvalidOperationException($"The module '{d.Path}' was not loaded in the container: Import-Module reported no error and returned no module. Check that the path names a module, not a script or a folder of several.");
            }
            catch (Exception e) when (e is not PipelineStoppedException)
            {
                d.Failure = (e as IContainsErrorRecord)?.ErrorRecord ?? new ErrorRecord(e, "MxcModuleImportFailed", ErrorCategory.ResourceUnavailable, d.Path);
            }
        }
        if (found) FindPlaces();
    }

    private ICollection<PSObject> RunCommand(string name, params (string Name, object? Value)[] parameters)
    {
        using var ps = System.Management.Automation.PowerShell.Create(RunspaceMode.CurrentRunspace);
        ps.AddCommand(name.Contains('\\') ? name : "Microsoft.PowerShell.Core\\" + name);
        foreach (var (parameter, value) in parameters) ps.AddParameter(parameter, value);
        Forward(ps.Streams);
        return ps.Invoke();
    }

    private Declared FindModule(string nameOrPath)
    {
        var found = _modules.Find(d => d.Path.Equals(nameOrPath, s_paths)) ?? _modules.Find(d => d.Name.Equals(nameOrPath, StringComparison.OrdinalIgnoreCase));
        if (found?.Failure is { } failure) throw new RuntimeException(failure.Exception.Message, failure.Exception, failure);
        return found ?? throw new CommandNotFoundException($"The module '{nameOrPath}' was not found: it is not part of this session, which has {(_modules.Count == 0 ? "none" : string.Join(", ", _modules.Select(static d => $"'{d.Name}'")))}. Import it with Import-MxcModule -MxcSession.");
    }

    /// <summary>
    /// The command a stage names. A module's command must be one that it exports; otherwise only a cmdlet or function
    /// will do, never a script file or a program.
    /// </summary>
    private string Resolve(string? module, string command)
    {
        CommandInfo? found;
        if (module is not null && _modules.Exists(d => d.Name.Equals(module, StringComparison.OrdinalIgnoreCase) || d.Path.Equals(module, s_paths)))
        {
            var owner = FindModule(module).Module!;
            owner.ExportedCommands.TryGetValue(command, out found);
            module = owner.Name;
        }
        else
        {
            found = _loopCommand.InvokeCommand.GetCommand(module is null ? command : $"{module}\\{command}",
                CommandTypes.Cmdlet | CommandTypes.Function | CommandTypes.Filter | CommandTypes.Alias);
            module ??= found?.ModuleName;
        }
        // By name, because a steppable pipeline looks its command up again. The module keeps the name unambiguous.
        return ((found as AliasInfo)?.ResolvedCommand ?? found) is CmdletInfo or FunctionInfo
            ? string.IsNullOrEmpty(module) ? found!.Name : $"{module}\\{found!.Name}"
            : throw new CommandNotFoundException($"The command was not run: the contained session has no cmdlet, function or alias '{command}'{(module is null ? "" : $" in module '{module}'")}. " +
                "Check the name, and that the module exports it. Scripts and programs cannot be called by name here.") { CommandName = command };
    }

    // ---- Script blocks the host sent as text (docs/design.md D14) ----

    private ScriptBlock[] RebuildScriptBlocks(Message m)
    {
        var items = m.Items("blocks").Cast<JsonObject>().ToArray();
        if (items.Length == 0) return Array.Empty<ScriptBlock>();
        if (_endpointMode == PSLanguageMode.NoLanguage) throw new PSNotSupportedException($"The command was not run: it came with {items.Length} script blocks, and this session accepts commands only. Use -EndpointLanguageMode ConstrainedLanguage to allow script.");
        var proxy = _runspace.SessionStateProxy;
        var mode = proxy.LanguageMode;
        // A block takes the mode in force when it is made, and keeps it wherever it runs.
        proxy.LanguageMode = _endpointMode;
        try
        {
            return items.Select(item =>
            {
                // A module of its own holds the variables, so they are visible to the block and to nothing else.
                var scope = new PSModuleInfo(linkToGlobal: true);
                foreach (var v in ((JsonArray)item["v"]!).Cast<JsonObject>())
                    scope.SessionState.PSVariable.Set((string)v["n"]!, m.Payload[(int)v["v"]!]);
                return scope.NewBoundScriptBlock(ScriptBlock.Create((string)item["t"]!));
            }).ToArray();
        }
        finally { proxy.LanguageMode = mode; }
    }

    /// <summary>
    /// Puts script blocks back where the host took them out. The tag is random per message, so an object that only
    /// looks like such a placeholder stays an object.
    /// </summary>
    private static object? Restore(object? value, string? tag, ScriptBlock[] blocks)
    {
        if (blocks.Length == 0) return value;
        if (value is PSObject o && o.TypeNames.Count > 0 && o.TypeNames[0] == tag) return blocks[(int)o.Properties["Block"].Value];
        switch (value is PSObject p ? p.BaseObject : value)
        {
            case IList list and not byte[]:
                for (var i = 0; i < list.Count; i++) if (Restore(list[i], tag, blocks) is ScriptBlock b) list[i] = b;
                break;
            case Hashtable table:
                foreach (var key in table.Keys.Cast<object>().ToArray()) if (Restore(table[key], tag, blocks) is ScriptBlock b) table[key] = b;
                break;
        }
        return value;
    }
}
