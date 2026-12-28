using System.Collections;
using System.Collections.ObjectModel;
using System.Globalization;
using System.Management.Automation;
using System.Management.Automation.Language;
using System.Runtime.CompilerServices;
using System.Text;
using System.Text.Json;
using Microsoft.PowerShell.Mxc.ProxyGeneration;
using ProxyCommand = Microsoft.PowerShell.Mxc.ProxyGeneration.ProxyCommand;

namespace Microsoft.PowerShell.Mxc;

/// <summary>Called by generated proxies: dynamic parameters and clean-up. Not meant to be called directly.</summary>
public static class MxcProxyHost
{
    private sealed class State
    {
        public required string Folder { get; init; }
        public required string FilesHash { get; init; }
        public Dictionary<string, ProxyCommand>? Commands;
        public readonly Dictionary<string, object> Answers = new(StringComparer.Ordinal);
    }

    private const int MaxAnswers = 256;
    private static readonly ConditionalWeakTable<PSModuleInfo, State> s_states = new();

    internal static void Attach(PSModuleInfo module, ProxyCacheEntry entry) => s_states.AddOrUpdate(module, new State { Folder = entry.Path, FilesHash = entry.FilesHash });

    /// <summary>
    /// The parameters a proxy can't declare. With nothing bound yet the answer is already in the metadata; otherwise the
    /// container is asked, once per distinct set of bound values.
    /// </summary>
    public static object? GetDynamicParameters(PSCmdlet cmdlet, IDictionary boundParameters)
    {
        if (cmdlet.MyInvocation.MyCommand is not FunctionInfo function || Find(function) is not var (binding, state, name)) return null;
        ProxyCommand? command;
        lock (state)
        {
            state.Commands ??= (ProxyCache.ReadMetadata(state.Folder, state.FilesHash, null, out var why) is { } json ? ProxyMetadata.Parse(json)
                : throw new MxcException("MxcProxyDamaged", $"The parameters of {name} can't be looked up: the cached proxy of {binding.ModuleName} in {state.Folder} can't be used, because {why}. Import the module again with -Force, which makes the proxy anew.")).Commands
                .ToDictionary(c => c.Name, StringComparer.OrdinalIgnoreCase);
            if (!state.Commands.TryGetValue(name, out command)) return null;
        }
        IEnumerable<ProxyParameter> parameters = command.LateParameters;
        if (command.HasDynamicParameters && boundParameters.Count > 0)
        {
            var bound = ToParameters(boundParameters);
            var live = (List<ProxyParameter>)Ask(state, Signature("d", name, null, null, bound),
                () => ParseLive(binding, name, binding.Session.GetDynamicParametersJson(binding.ModuleManifestPath, name, bound)));
            var known = command.Parameters.Where(p => !p.IsDynamic).SelectMany(p => p.Aliases.Prepend(p.Name)).ToHashSet(StringComparer.OrdinalIgnoreCase);
            parameters = command.LateParameters.Where(p => !p.IsDynamic).Concat(live.Where(p => !p.Aliases.Prepend(p.Name).Any(known.Contains)
                && !Names.IsCommonParameter(p.Name, command.SupportsShouldProcess)));
        }
        var result = new RuntimeDefinedParameterDictionary();
        foreach (var p in parameters) result[p.Name] = Build(p);
        return result;
    }

    private static List<ProxyParameter> ParseLive(MxcProxyBinding binding, string command, string json)
    {
        try { return ProxyMetadata.ParseParameters(json); }
        catch (MxcException e)
        {
            throw new MxcException(e.ErrorId, $"The dynamic parameters of {command} can't be used here. {e.Message} They come from its dynamicparam block or GetDynamicParameters method in {binding.ModuleManifestPath}.", e.Field, e.Policy, e);
        }
    }

    /// <summary>The remove handler: detaches the module and stops the container when nothing else uses it.</summary>
    public static void OnRemoved(PSModuleInfo module)
    {
        if (MxcProxyModules.Find(module) is { } binding) SessionUse.Release(binding.Session, binding.ModuleManifestPath);
        s_states.Remove(module);
    }

    private static (MxcProxyBinding, State, string)? Find(FunctionInfo function)
    {
        if (function.Module is not { } module || MxcProxyModules.Find(module) is not { } binding || !s_states.TryGetValue(module, out var state)) return null;
        return function.ScriptBlock.Attributes.OfType<MxcProxyAttribute>().FirstOrDefault() is { } a ? (binding, state, a.Command) : null;
    }

    private static object Ask(State state, string? signature, Func<object> query)
    {
        if (signature is not null) lock (state) if (state.Answers.TryGetValue(signature, out var known)) return known;
        var answer = query();
        if (signature is not null)
            lock (state)
            {
                if (state.Answers.Count >= MaxAnswers) state.Answers.Clear();
                state.Answers[signature] = answer;
            }
        return answer;
    }

    private static List<MxcParameter> ToParameters(IDictionary bound) => bound.Keys.Cast<object>()
        .Select(k => new MxcParameter(k.ToString(), bound[k] is PSObject { BaseObject: not PSCustomObject } o ? o.BaseObject : bound[k])).ToList();

    /// <summary>A cache key for a question, or null when a bound value is too complex to compare.</summary>
    private static string? Signature(string kind, string command, string? parameter, string? word, List<MxcParameter> bound)
    {
        var sb = new StringBuilder();
        void Add(string? s) => sb.Append(s?.Length ?? -1).Append(':').Append(s).Append(';');
        Add(kind); Add(command); Add(parameter); Add(word);
        foreach (var p in bound.OrderBy(p => p.Name, StringComparer.OrdinalIgnoreCase))
        {
            Add(p.Name);
            var values = p.Value is object?[] array ? array : p.Value is string[] strings ? strings : new[] { p.Value };
            foreach (var v in values)
            {
                if (v is not (null or string or SwitchParameter or Enum) && !v.GetType().IsPrimitive) return null;
                Add(v?.GetType().FullName); Add(Convert.ToString(v, CultureInfo.InvariantCulture));
            }
        }
        return sb.Length > 8192 ? null : sb.ToString();
    }

    private static RuntimeDefinedParameter Build(ProxyParameter p)
    {
        var a = new Collection<Attribute>();
        foreach (var s in p.Sets.Count > 0 ? p.Sets : new() { new(null, null, false, false, false, false) })
        {
            var attribute = new ParameterAttribute
            {
                Mandatory = s.Mandatory, ValueFromPipeline = s.ValueFromPipeline, ValueFromPipelineByPropertyName = s.ValueFromPipelineByPropertyName,
                ValueFromRemainingArguments = s.ValueFromRemainingArguments,
            };
            if (s.Name is not null) attribute.ParameterSetName = s.Name;
            if (s.Position is int position) attribute.Position = position;
            a.Add(attribute);
        }
        if (p.Aliases.Count > 0) a.Add(new AliasAttribute(p.Aliases.ToArray()));
        if (p.IsPath) a.Add(new MxcPathAttribute());
        if (p.AllowNull) a.Add(new AllowNullAttribute());
        if (p.AllowEmptyString) a.Add(new AllowEmptyStringAttribute());
        if (p.AllowEmptyCollection) a.Add(new AllowEmptyCollectionAttribute());
        if (p.ValidateSet.Count > 0) a.Add(new ValidateSetAttribute(p.ValidateSet.ToArray()));
        else if (p.EnumNames.Count > 0) a.Add(new ArgumentCompletionsAttribute(p.EnumNames.ToArray()));
        else if (p.HasCompleter) a.Add(new ArgumentCompleterAttribute(typeof(MxcProxyCompleter)));
        return new RuntimeDefinedParameter(p.Name, p.Type.Type, a);
    }

    internal static IReadOnlyList<CompletionResult> Complete(FunctionInfo function, string parameter, string word, IDictionary bound)
    {
        if (Find(function) is not var (binding, state, name)) return Array.Empty<CompletionResult>();
        var parameters = ToParameters(bound);
        return (IReadOnlyList<CompletionResult>)Ask(state, Signature("c", name, parameter, word, parameters),
            () => ParseCompletions(binding.Session.CompleteArgumentJson(binding.ModuleManifestPath, name, parameter, word, parameters)));
    }

    /// <summary>
    /// Completions land on the user's command line, so each must be a single literal argument: anything that is not
    /// already one is quoted, and text with invisible or control characters is dropped.
    /// </summary>
    internal static IReadOnlyList<CompletionResult> ParseCompletions(string json)
    {
        var results = new List<CompletionResult>();
        try
        {
            using var doc = JsonDocument.Parse(json, new JsonDocumentOptions { MaxDepth = 4 });
            if (doc.RootElement.ValueKind != JsonValueKind.Array) return results;
            foreach (var item in doc.RootElement.EnumerateArray().Take(1000))
            {
                if (item.ValueKind != JsonValueKind.Object) continue;
                string? Get(string n) => item.TryGetProperty(n, out var v) && v.ValueKind == JsonValueKind.String ? v.GetString() : null;
                if (Get("text") is not { Length: > 0 and <= 512 } text || !text.All(Names.IsPlain)) continue;
                var literal = Literal(text);
                string Label(string? s) => s is { Length: > 0 and <= 512 } && s.All(Names.IsPlain) ? s : literal;
                results.Add(new CompletionResult(literal, Label(Get("listItem")), CompletionResultType.ParameterValue, Label(Get("toolTip"))));
            }
        }
        // Not an answer our server gives. As with a container that doesn't answer (design D13), there are no completions then.
        catch (Exception e) when (e is JsonException or InvalidOperationException or ArgumentException) { results.Clear(); }
        return results;
    }

    internal static string Literal(string text)
    {
        if (text.All(c => char.IsAsciiLetterOrDigit(c) || c is '_' or '.' or '/' or '\\' or ':' or '-' or '*') && text[0] != '-') return text;
        // Unwrap a value the module already quoted, then quote it our way.
        if (text.Length >= 2 && text[0] == text[^1] && text[0] is '\'' or '"')
            text = text[0] == '\'' ? text[1..^1].Replace("''", "'") : text[1..^1];
        return ProxyGenerator.Quote(text);
    }
}

/// <summary>Live argument completion for proxies, answered by the container.</summary>
public sealed class MxcProxyCompleter : IArgumentCompleter
{
    public IEnumerable<CompletionResult> CompleteArgument(string commandName, string parameterName, string wordToComplete, CommandAst commandAst, IDictionary fakeBoundParameters)
    {
        try
        {
            using var ps = System.Management.Automation.PowerShell.Create(RunspaceMode.CurrentRunspace);
            var command = ps.AddCommand("Microsoft.PowerShell.Core\\Get-Command").AddParameter("Name", WildcardPattern.Escape(commandName))
                .AddParameter("CommandType", CommandTypes.Function | CommandTypes.Alias).AddParameter("ErrorAction", ActionPreference.Ignore).Invoke<CommandInfo>().FirstOrDefault();
            if (command is AliasInfo alias) command = alias.ResolvedCommand;
            return command is FunctionInfo f ? MxcProxyHost.Complete(f, parameterName, wordToComplete, fakeBoundParameters) : Array.Empty<CompletionResult>();
        }
        // A slow, broken or refused container must not disturb typing (design D13); the next real call reports it.
        catch (Exception e) when (e is MxcException or RuntimeException) { return Array.Empty<CompletionResult>(); }
    }
}

/// <summary>Counts the proxy modules on each session, across runspaces.</summary>
internal static class SessionUse
{
    private sealed class Use { public bool Owned; public readonly List<string> Modules = new(); }
    private static readonly Dictionary<IMxcSession, Use> s_uses = new(ReferenceEqualityComparer.Instance);

    /// <summary>Take a use before removing an earlier proxy, or the session could stop in between.</summary>
    /// <param name="owned">False for a session someone else created: it outlives its modules.</param>
    public static void Add(IMxcSession session, string modulePath, bool owned)
    {
        lock (s_uses)
        {
            if (!s_uses.TryGetValue(session, out var use)) s_uses[session] = use = new() { Owned = owned };
            use.Modules.Add(modulePath);
        }
    }

    public static void Release(IMxcSession session, string modulePath)
    {
        bool gone, stop;
        lock (s_uses)
        {
            if (!s_uses.TryGetValue(session, out var use) || !use.Modules.Remove(modulePath)) return;
            gone = !use.Modules.Contains(modulePath);
            stop = use.Modules.Count == 0;
            if (stop) s_uses.Remove(session);
            stop &= use.Owned;
        }
        if (stop) session.Dispose();
        else if (gone && session.State is not (MxcSessionState.Closed or MxcSessionState.Broken)) session.RemoveModule(modulePath);
    }
}
