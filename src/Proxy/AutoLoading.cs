using System.Management.Automation;
using System.Management.Automation.Language;
using System.Management.Automation.Runspaces;
using System.Runtime.CompilerServices;

namespace Microsoft.PowerShell.Mxc.ProxyGeneration;

/// <summary>
/// Contained auto-loading (design D51). PowerShell loads a module when one of its commands is used for the first time.
/// This sees the name before that happens, and imports a module that must be contained as a proxy; the engine then
/// finds the proxy's command. The engine ignores an exception thrown here and goes on to load the module in this process,
/// so a refusal is a replacement command that throws.
/// </summary>
internal sealed class AutoLoading
{
    private static readonly ConditionalWeakTable<Runspace, AutoLoading> s_installed = new();
    private readonly EngineIntrinsics _engine;
    private readonly EventHandler<CommandLookupEventArgs>? _previous;
    private readonly EventHandler<CommandLookupEventArgs> _handler;
    private readonly ModulesAskingForContainment _asking = new();
    private bool _removed, _busy;

    public static void Install()
    {
        if (Runspace.DefaultRunspace is not { } runspace || s_installed.TryGetValue(runspace, out _)) return;
        if ((s_engine.InvokeReturnAsIs() is PSObject o ? o.BaseObject : null) is EngineIntrinsics engine) s_installed.Add(runspace, new AutoLoading(engine));
    }

    public static void Uninstall()
    {
        if (Runspace.DefaultRunspace is not { } runspace || !s_installed.TryGetValue(runspace, out var it)) return;
        s_installed.Remove(runspace);
        // A handler set after ours may call ours. Then ours has to stay, and only passes the call on.
        it._removed = true;
        if (it._engine.InvokeCommand.PreCommandLookupAction == it._handler) it._engine.InvokeCommand.PreCommandLookupAction = it._previous;
    }

    private AutoLoading(EngineIntrinsics engine)
    {
        _engine = engine;
        _previous = engine.InvokeCommand.PreCommandLookupAction;
        engine.InvokeCommand.PreCommandLookupAction = _handler = OnLookup;
    }

    private void OnLookup(object? sender, CommandLookupEventArgs e)
    {
        try { _previous?.Invoke(sender, e); }
        catch (Exception)
        {
            // Someone else's handler. The engine discards whatever a handler throws, so nothing is hidden that would be shown
            // without this module. Rethrown, it would skip the rest, and the engine would load the module uncontained.
        }
        if (_removed || _busy || e.StopSearch || e.CommandScriptBlock is not null || string.IsNullOrEmpty(e.CommandName)) return;
        _busy = true;
        try
        {
            var known = First(e.CommandName, InSession);
            if (known is null) BeforeAutoLoad(e.CommandName);
            // The engine doesn't ask again for the command that an alias stands for.
            if (Target(e.CommandName, known).Equals("Install-PSResource", StringComparison.OrdinalIgnoreCase) && OurInstall() is { } ours)
            {
                e.Command = ours;
                e.StopSearch = true;
            }
        }
        catch (Exception x)
        {
            e.CommandScriptBlock = Refusal(e.CommandName, x);
            e.StopSearch = true;
        }
        finally { _busy = false; }
    }

    /// <summary>
    /// The original's module can be loaded after ours, by its other commands, and the cmdlet loaded last would win. A function or
    /// an alias of that name is the user's own choice and stays.
    /// </summary>
    private CommandInfo? OurInstall() => Exists("Install-PSResource", CommandTypes.Function | CommandTypes.Filter | CommandTypes.Alias) ? null
        : First("Microsoft.PowerShell.Mxc\\Install-PSResource", CommandTypes.Cmdlet);

    private const CommandTypes InSession = CommandTypes.Function | CommandTypes.Filter | CommandTypes.Cmdlet | CommandTypes.Alias | CommandTypes.Configuration;

    private CommandInfo? First(string name, CommandTypes types) => _engine.InvokeCommand.GetCommands(name, types, nameIsPattern: false).FirstOrDefault();
    private bool Exists(string name, CommandTypes types) => First(name, types) is not null;

    /// <summary>The name that an alias leads to, or the name itself. Aliases can form a circle, which the engine reports.</summary>
    private string Target(string name, CommandInfo? known)
    {
        for (var i = 0; i < 20 && known is AliasInfo alias; i++) known = First(name = alias.Definition, CommandTypes.Alias);
        return name;
    }

    private void BeforeAutoLoad(string name)
    {
        var preference = _engine.SessionState.PSVariable.GetValue("PSModuleAutoLoadingPreference")?.ToString();
        if ("None".Equals(preference, StringComparison.OrdinalIgnoreCase)) return;
        var slash = name.IndexOf('\\');
        var qualified = slash > 0 && slash == name.LastIndexOf('\\') && !name.Contains('/') && !name.Contains(':') && !name.StartsWith('.');
        if (!qualified && ("ModuleQualified".Equals(preference, StringComparison.OrdinalIgnoreCase) || name.Contains('\\') || name.Contains('/'))) return;

        var session = _engine.SessionState;
        ImportDecision decision;
        try { decision = new(session, MachineContainment.Load(MachineContainment.ConfigPath), session.PSVariable.GetValue("PSModuleMxcPolicy")); }
        // Settings that can't be used refuse every module, but a program is not one. The next command of a module reports them.
        catch (MxcException) when (!qualified && Exists(name, CommandTypes.Application | CommandTypes.ExternalScript)) { return; }
        if (qualified)
        {
            var plan = decision.ForName(name[..slash]);
            if (plan.Contained) Import(name, plan.Path!, contained: true);
            else if (plan.Path is not null) Import(name, plan.Path, contained: false);
            return;
        }
        // Without rules only a module's own manifest can ask, and hardly any does.
        if (!decision.HasRules && !_asking.Any(Environment.GetEnvironmentVariable("PSModulePath"))) return;
        if (Exists(name, CommandTypes.Application | CommandTypes.ExternalScript)) return;

        // A pattern makes the engine list the command without loading its module.
        var files = new List<string>();
        var pattern = WildcardPattern.Escape(name[..^1]) + "?";
        foreach (var found in session.InvokeCommand.InvokeScript(session, s_listCommand, new object[] { pattern }))
        {
            if (found.BaseObject is not CommandInfo c || !c.Name.Equals(name, StringComparison.OrdinalIgnoreCase)) continue;
            var file = c.Module?.Path is { Length: > 0 } path && File.Exists(path) ? path : ModuleLookup.Find(c.ModuleName, session, Environment.GetEnvironmentVariable("PSModulePath")).FirstOrDefault();
            if (file is null) throw new MxcException("MxcContainmentUndecided", $"the module {Names.Show(c.ModuleName)} that has it can't be found, and a rule may require containment for it. Import that module by its full path first.", "Name");
            if (!files.Contains(file, ModuleSource.PathComparer)) files.Add(file);
        }
        var contained = files.Select(f => decision.ForFile(f).Contained).ToList();
        // When several modules have the command and they differ, the first is loaded here, so that the engine can't pick another.
        if (contained.Contains(true)) Import(name, files[0], contained[0]);
    }

    private void Import(string command, string file, bool contained)
    {
        _engine.SessionState.InvokeCommand.InvokeScript(_engine.SessionState, contained ? s_importContained : s_import, contained ? new object[] { s_importMxcModule, file } : new object[] { WildcardPattern.Escape(file) });
        // Otherwise the engine would go on and load the module itself.
        if (!Exists(command, InSession))
            throw new MxcException("MxcCommandNotProxied", $"{Path.GetFileNameWithoutExtension(file)} was imported from {file}, but it does not provide this command{(contained ? " in its container" : "")}. Get-Command -Module {Path.GetFileNameWithoutExtension(file)} lists what it provides.", "Name");
    }

    /// <summary>A command that does nothing but report why the real one is not available.</summary>
    private static ScriptBlock Refusal(string name, Exception why)
    {
        var inner = (why as IContainsErrorRecord)?.ErrorRecord;
        var cause = inner?.Exception ?? why;
        var id = cause is MxcException m ? m.ErrorId : inner?.FullyQualifiedErrorId.Split(',')[0] ?? "MxcAutoLoadFailed";
        // Our own errors say what to do; the message of another one may not.
        var next = cause is MxcException ? "" : " Import the module by its name with Import-Module to see the whole error.";
        var error = new ErrorRecord(new MxcException(id, $"{Names.Show(name)} was not run, because its module was not loaded: {cause.Message}{next}", (cause as MxcException)?.Field, (cause as MxcException)?.Policy, cause),
            id, ErrorCategory.SecurityError, (object?)(cause as MxcException)?.Policy ?? name);
        var template = (ScriptBlockAst)s_refusal.Ast;
        var at = template.Extent;
        var value = new PipelineAst(at, new CommandExpressionAst(at, new ConstantExpressionAst(at, error), null));
        return new ScriptBlockAst(at, null, new StatementBlockAst(at, new StatementAst[] { new ThrowStatementAst(at, value) }, null), isFilter: false).GetScriptBlock();
    }

    private static readonly CmdletInfo s_importMxcModule = new("Import-MxcModule", typeof(ImportMxcModuleCommand));
    // Fixed text; every value is an argument, and nothing is declared (design D38). The engine auto-loads into the global scope too.
    private static readonly ScriptBlock s_engine = ScriptBlock.Create("$ExecutionContext"),
        s_refusal = ScriptBlock.Create("throw 'refused'"),
        s_listCommand = ScriptBlock.Create("Microsoft.PowerShell.Core\\Get-Command -Name $args[0] -CommandType Function, Filter, Cmdlet, Alias, Configuration -All -ErrorAction Ignore"),
        s_import = ScriptBlock.Create("Microsoft.PowerShell.Core\\Import-Module -Name $args[0] -Global -ErrorAction Stop"),
        s_importContained = ScriptBlock.Create("& $args[0] -Name $args[1] -Global -ErrorAction Stop");
}

/// <summary>Whether any module on PSModulePath asks for containment itself. The answer is kept while the folders are unchanged.</summary>
internal sealed class ModulesAskingForContainment
{
    private readonly Dictionary<string, (DateTime Written, long Length, bool Mentions)> _files = new(ModuleSource.PathComparer);
    private string? _seen;
    private long _checked;
    private bool _any;

    public bool Any(string? modulePath)
    {
        var roots = (modulePath ?? "").Split(Path.PathSeparator, StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries).Where(Path.IsPathFullyQualified).Where(Directory.Exists).ToList();
        var seen = string.Join("|", roots.Select(r => $"{r}*{Directory.GetLastWriteTimeUtc(r).Ticks}"));
        // A new module changes its root folder. A new version of one doesn't, so everything is looked at again after a while.
        if (seen == _seen && Environment.TickCount64 - _checked < 2000) return _any;
        _any = roots.SelectMany(static r => Directory.EnumerateDirectories(r)).SelectMany(static d => Manifests(d, 0)).Any(Mentions);
        (_seen, _checked) = (seen, Environment.TickCount64);
        return _any;
    }

    /// <summary>A module's manifests, one per version. A folder without a module may hold folders of modules.</summary>
    private static IEnumerable<string> Manifests(string folder, int depth)
    {
        var name = Path.GetFileName(folder) + ".psd1";
        var own = Path.Combine(folder, name);
        if (File.Exists(own)) yield return own;
        foreach (var d in Subfolders(folder))
        {
            if (Version.TryParse(Path.GetFileName(d), out _)) { if (File.Exists(Path.Combine(d, name))) yield return Path.Combine(d, name); }
            else if (depth < 2) foreach (var f in Manifests(d, depth + 1)) yield return f;
        }
    }

    private static string[] Subfolders(string folder)
    {
        // The engine passes over what it can't read, so it loads nothing from there either.
        try { return Directory.GetDirectories(folder); } catch (Exception e) when (e is UnauthorizedAccessException or IOException) { return Array.Empty<string>(); }
    }

    private bool Mentions(string file)
    {
        var info = new FileInfo(file);
        if (_files.TryGetValue(file, out var known) && known.Written == info.LastWriteTimeUtc && known.Length == info.Length) return known.Mentions;
        var mentions = ModuleMxcKey.IsMentioned(File.ReadAllText(file));
        _files[file] = (info.LastWriteTimeUtc, info.Length, mentions);
        return mentions;
    }
}
